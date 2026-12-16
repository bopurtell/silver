open! Core
open Silver_protocol
module C = Fpga_catalog

let words line =
  String.split_on_chars line ~on:[ ' '; '\t' ] |> List.filter ~f:(Fn.non String.is_empty)
;;

let decimal value =
  Option.try_with (fun () ->
    if not (String.for_all value ~f:(fun c ->
      Char.is_digit c || String.mem ".+-eE" c))
    then C.fail "Expected decimal number";
    let n = Float.of_string value in
    if not (Float.is_finite n) then C.fail "Expected finite number";
    n)
;;

let dashed text = not (String.is_empty text) && String.for_all text ~f:(Char.equal '-')

let positioned_words line =
  String.split line ~on:' '
  |> List.fold_map ~init:0 ~f:(fun start word ->
    let stop = start + String.length word in
    stop + 1, (start, stop, word))
  |> snd
  |> List.filter ~f:(fun (_, _, word) -> not (String.is_empty word))
;;

let intra_clock_table text =
  let lines = List.map (String.split_lines text) ~f:String.rstrip in
  let header =
    [ "Clock"; "WNS(ns)"; "TNS(ns)"; "TNS Failing Endpoints"; "TNS Total Endpoints"
    ; "WHS(ns)"; "THS(ns)"; "THS Failing Endpoints"; "THS Total Endpoints"
    ; "WPWS(ns)"; "TPWS(ns)"; "TPWS Failing Endpoints"; "TPWS Total Endpoints"
    ]
  in
  let slack = function
    | "" | "N/A" | "-" -> None
    | value ->
      (match decimal value with
       | Some n -> Some n
       | None -> C.fail "Invalid Intra Clock Table slack")
  in
  (* Vivado right-aligns measurements with the column rule. Keep blank cells
     in place: pulse-width-only rows have no setup or hold measurements. *)
  let row ~first_numeric ~numeric_columns line =
    let rec cells columns values =
      match columns, values with
      | [], [] -> []
      | [], _ :: _ -> C.fail "Unexpected Intra Clock Table cell"
      | (left, right, _) :: columns, (start, stop, value) :: values
        when start >= left && stop = right -> value :: cells columns values
      | (_, right, _) :: columns, ((start, _, _) :: _ as values) when start >= right ->
        "" :: cells columns values
      | _ :: columns, [] -> "" :: cells columns []
      | _ -> C.fail "Misaligned Intra Clock Table cell"
    in
    match positioned_words line with
    | (_, stop, name) :: values when stop < first_numeric ->
      (match cells numeric_columns values with
       | [ wns; tns; tf; tt; whs; ths; hf; ht; wpws; tpws; pf; pt ] ->
         List.iter [ tns; ths; wpws; tpws ] ~f:(fun value -> ignore (slack value : float option));
         List.iter [ tf; tt; hf; ht; pf; pt ] ~f:(fun value ->
           if not (String.for_all value ~f:Char.is_digit || List.mem [ "N/A"; "-" ] value ~equal:String.equal)
           then C.fail "Invalid Intra Clock Table endpoint count");
         C.string (`String name), (slack wns, slack whs)
       | _ -> C.fail "Invalid Intra Clock Table row")
    | _ -> C.fail "Missing Intra Clock Table clock name"
  in
  if String.mem text '\000' then C.fail "Binary timing report";
  let title = "| Intra Clock Table" in
  let title_line = String.equal title in
  if List.count lines ~f:title_line <> 1 then C.fail "Expected one Intra Clock Table";
  match List.drop_while lines ~f:(Fn.non title_line) with
  | _ :: "| -----------------" :: rule :: "" :: columns :: separator :: tail
    when dashed rule ->
    (match positioned_words separator with
     | _ :: ((first_numeric, _, _) :: _ as numeric_columns) as spans
       when String.equal (String.concat ~sep:" " (words columns))
              (String.concat ~sep:" " header)
            && List.length spans = List.length header
            && List.for_all2_exn spans header ~f:(fun (start, stop, hyphens) title ->
              dashed hyphens && String.equal (String.slice columns start stop) title) ->
       let data, after = List.split_while tail ~f:(fun line -> not (String.is_empty line || dashed line)) in
       (match List.drop_while after ~f:String.is_empty with
        | rule :: "| Inter Clock Table" :: _ when dashed rule ->
          C.unique "Intra Clock Table clock" (List.map data ~f:(row ~first_numeric ~numeric_columns)) fst
        | _ -> C.fail "Incomplete Intra Clock Table")
     | _ -> C.fail "Unrecognized Intra Clock Table columns")
  | _ -> C.fail "Unrecognized Intra Clock Table header"
;;

let literal_name value =
  not (String.is_empty value)
  && not (Char.equal value.[0] '-')
  && String.for_all value ~f:(fun c -> Char.is_alphanum c || String.mem "_-." c)
;;

let unbrace value =
  if String.is_prefix value ~prefix:"{" && String.is_suffix value ~suffix:"}"
  then String.sub value ~pos:1 ~len:(String.length value - 2)
  else value
;;

(* Accept a small, literal subset of XDC. Unknown or compound commands
   make the file unsuitable for inferring clock provenance. *)
let simple_xdc_line line =
  let rec scan pos stack =
    if pos = String.length line then List.is_empty stack
    else (
      let next stack = scan (pos + 1) stack in
      match line.[pos], stack with
      | '{', '}' :: _ -> next ('}' :: stack)
      | '{', _ when pos = 0 || Char.is_whitespace line.[pos - 1] -> next ('}' :: stack)
      | '}', '}' :: ('}' :: _ as rest) -> next rest
      | '}', '}' :: rest ->
        (pos + 1 = String.length line || Char.is_whitespace line.[pos + 1]
         || Char.equal line.[pos + 1] ']')
        && next rest
      | _, '}' :: _ -> next stack
      | ']', ']' :: rest -> next rest
      | '[', [] ->
        List.exists [ "get_ports"; "get_clocks"; "get_pins"; "current_design" ] ~f:(fun command ->
          let stop = pos + 1 + String.length command in
          stop < String.length line
          && String.is_substring_at line ~pos:(pos + 1) ~substring:command
          && (Char.is_whitespace line.[stop] || Char.equal line.[stop] ']'))
        && next [ ']' ]
      | ('[' | ']' | '{' | '}'), _ -> false
      | _ -> next stack)
  in
  not (String.exists line ~f:(fun c -> String.mem "\\$;\"#\000" c)) && scan 0 []
;;

let xdc_clocks text =
  let primary arguments =
    let rec parse name period waveform = function
      | "-name" :: value :: rest when Option.is_none name ->
        parse (Some value) period waveform rest
      | "-period" :: value :: rest when Option.is_none period ->
        (match decimal value with
         | Some _ as period -> parse name period waveform rest
         | None -> C.fail "Nonliteral XDC clock period")
      | "-waveform" :: rise :: fall :: rest
        when not waveform && String.is_prefix rise ~prefix:"{" && String.is_suffix fall ~suffix:"}"
             && Option.is_some (decimal (String.drop_prefix rise 1))
             && Option.is_some (decimal (String.drop_suffix fall 1)) ->
        parse name period true rest
      | [ "[get_ports"; port ] when String.is_suffix port ~suffix:"]" ->
        let port = String.drop_suffix port 1 |> unbrace in
        let name = Option.value_map name ~default:port ~f:unbrace in
        (match period with
         | Some period when Float.(period > 0.) && literal_name name && literal_name port ->
           name, (port, period)
         | _ -> C.fail "Nonliteral XDC clock name, period or port")
      | _ -> C.fail "Unsupported XDC clock declaration"
    in
    parse None None false arguments
  in
  String.substr_replace_all text ~pattern:"\r\n" ~with_:"\n"
  |> String.substr_replace_all ~pattern:"\\\n" ~with_:" "
  |> String.split_lines
  |> List.filter_map ~f:(fun line ->
    let line = String.strip line in
    if String.is_empty line || String.is_prefix line ~prefix:"#"
    then None
    else if not (simple_xdc_line line)
    then C.fail "Unsupported XDC syntax"
    else (
      match words line with
      | "create_clock" :: arguments -> Some (primary arguments)
      | ("set_property" | "set_input_delay" | "set_output_delay"
        | "set_false_path" | "set_clock_groups") :: _ -> None
      | _ -> C.fail "Unsupported XDC command"))
;;

let enrich ~root ~output ~artifacts ~(stage : V1.Fpga_action.Stage.t) (clocks : V1.Fpga_run.clock list) =
  let read ~limit name =
    let text, _ = C.read_regular ~limit ~root (Filename.concat output name) in
    text
  in
  let slacks =
    let report =
      match stage with
      | Rtl -> None
      | Synth -> Some "post_synth_timing.rpt"
      | Implement | Bitstream -> Some "post_route_timing.rpt"
    in
    Option.bind report ~f:(fun name ->
      if List.mem artifacts name ~equal:String.equal
      then C.checked (fun () -> read ~limit:(2 * 1024 * 1024) name |> intra_clock_table) |> Result.ok
      else None)
    |> Option.value ~default:[]
  in
  let sources =
    let constraints = List.filter artifacts ~f:(String.is_suffix ~suffix:".xdc") in
    C.checked (fun () ->
      if List.length constraints > 16 then C.fail "Too many published XDC files";
      let declarations =
        List.concat_map constraints ~f:(fun name -> read ~limit:(64 * 1024) name |> xdc_clocks)
      in
      C.unique "XDC clock source" declarations (fun (_, (port, _)) -> port)
      |> fun declarations -> C.unique "XDC clock" declarations fst)
    |> Result.ok
    |> Option.value ~default:[]
  in
  List.map clocks ~f:(fun clock ->
    let wns_ns, whs_ns =
      List.Assoc.find slacks clock.name ~equal:String.equal |> Option.value ~default:(None, None)
    in
    let kind, source =
      match List.Assoc.find sources clock.name ~equal:String.equal with
      | Some (port, period) when Float.equal clock.period_ns period -> Some "primary", Some port
      | _ -> None, None
    in
    { clock with kind; source; wns_ns; whs_ns })
;;

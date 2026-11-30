open! Core
open Silver_protocol

type point =
  { name : string
  ; kind : string
  ; delay : string
  ; arrival : string
  ; has_fanout : bool
  ; net_before : string option
  }

let field (row : Asic_inspection.Row.t) key =
  List.Assoc.find row.fields key ~equal:String.equal
;;

let words text =
  String.split_on_chars text ~on:[ ' '; '\t' ]
  |> List.filter ~f:(Fn.non String.is_empty)
;;

let identity header = List.hd (words header)

let matches header point =
  Option.exists (identity header) ~f:(fun name ->
    String.equal name point.name
    || Option.exists (String.rsplit2 point.name ~on:'/') ~f:(fun (instance, _) ->
      String.equal instance name))
;;

let finite text =
  Option.try_with (fun () -> Float.of_string text)
  |> Option.exists ~f:Float.is_finite
;;

(* The numbered excerpt preserves the original column alignment after ": ". *)
let unnumber line =
  match String.lsplit2 line ~on:':' with
  | Some (number, rest)
    when not (String.is_empty number)
         && String.for_all number ~f:Char.is_digit
         && String.is_prefix rest ~prefix:" " ->
    String.drop_prefix rest 1
  | _ -> line
;;

let table_header = "Fanout         Cap        Slew       Delay        Time   Description"

let parse_point line =
  if String.length line < 57 || not (List.mem [ '^'; 'v' ] line.[55] ~equal:Char.equal)
  then None
  else (
    let slice pos len = String.sub line ~pos ~len |> String.strip in
    let delay = slice 30 12
    and arrival = slice 42 12 in
    match words (String.drop_prefix line 57) with
    | [ name; kind ]
      when Char.equal line.[54] ' '
           && Char.equal line.[56] ' '
           && String.is_prefix kind ~prefix:"("
           && String.is_suffix kind ~suffix:")"
           && String.length kind > 2
           && finite delay
           && finite arrival
           && finite (slice 18 12) ->
      Some
        { name
        ; kind = String.sub kind ~pos:1 ~len:(String.length kind - 2)
        ; delay
        ; arrival
         ; has_fanout = not (String.is_empty (slice 0 6))
         ; net_before = None
        }
    | _ -> None)
;;

let parse_net line =
  if String.length line > 57 && String.for_all (String.prefix line 57) ~f:(Char.equal ' ')
  then (
    match words (String.drop_prefix line 57) with
    | [ name; "(net)" ] -> Some name
    | _ -> None)
  else None
;;

(* Never infer stages from the capture-clock block or the subtraction summary.
   The launch point must match the reported startpoint and have driven fanout
   (or be an explicitly identified input port). Both ends must be witnessed. *)
let path_points ~startpoint ~endpoint text =
  let lines = String.split_lines text |> List.map ~f:unnumber in
  let rec seek = function
    | [] -> None
    | line :: rest ->
      let line = String.strip line in
      if String.is_prefix line ~prefix:"Startpoint:"
         && Option.equal
              String.equal
              (identity (String.drop_prefix line 11))
              (identity startpoint)
      then header rest false
      else seek rest
  and header lines endpoint_seen =
    match lines with
    | [] -> None
    | line :: rest ->
      let trimmed = String.strip line in
      if String.equal line table_header && endpoint_seen
      then collect rest [] None
      else if String.is_prefix trimmed ~prefix:"Endpoint:"
      then (
        if Option.equal String.equal (identity (String.drop_prefix trimmed 9)) (identity endpoint)
        then header rest true
        else None)
      else if String.is_prefix trimmed ~prefix:"Startpoint:"
      then None
      else header rest endpoint_seen
  and collect lines acc net_before =
    match lines with
    | [] -> None
    | line :: rest ->
      let trimmed = String.strip line in
      if String.is_suffix trimmed ~suffix:"data arrival time"
      then (
        match acc with
        | last :: _
          when matches endpoint last
               && List.exists (List.take (words trimmed) 1) ~f:(fun arrival ->
                 finite arrival
                 && Float.equal (Float.of_string last.arrival) (Float.of_string arrival)) ->
          Some (List.rev acc)
        | _ -> None)
      else if String.is_prefix trimmed ~prefix:"Startpoint:"
              || String.is_suffix trimmed ~suffix:"data required time"
      then None
      else (
        match parse_point line with
        | Some point
          when not (List.is_empty acc)
               || (matches startpoint point
                   && (point.has_fanout || String.equal point.kind "in")) ->
           let net_before = if List.is_empty acc then None else net_before in
           collect rest ({ point with net_before } :: acc) None
        | _ when String.length line > 56
                 && List.mem [ '^'; 'v' ] line.[55] ~equal:Char.equal
                 && not (String.equal
                           (String.strip (String.drop_prefix line 57))
                           "input external delay")
                 && Option.is_none (parse_point line) ->
          None
         | _ ->
           let net_before = if List.is_empty acc then None else parse_net line in
           collect rest acc net_before)
  in
  seek lines
;;

let cell_width line = Notty.I.width (Notty.I.string Notty.A.empty line)

let wrapped ~width text =
  Artifact_view.safe text
  |> Artifact_view.wrap ~width
  |> List.map ~f:(fun line -> if cell_width line > width then "…" else line)
;;

let repeat glyph count = String.concat (List.init count ~f:(fun _ -> glyph))

let marked_box ~width lines =
  let inner = width - 4 in
  let lines =
    List.concat_map lines ~f:(fun (line, marked) ->
      List.mapi (wrapped ~width:inner line) ~f:(fun i line -> line, marked && i = 0))
  in
  let inner = List.fold lines ~init:1 ~f:(fun n (line, _) -> Int.max n (cell_width line)) in
  let border left right = left ^ repeat "─" (inner + 2) ^ right in
  [ border "┌" "┐", false ]
  @ List.map lines ~f:(fun (line, marked) ->
    "│ " ^ line ^ String.make (inner - cell_width line) ' ' ^ " │", marked)
  @ [ border "└" "┘", false ]
;;

let box ~width lines =
  marked_box ~width (List.map lines ~f:(fun line -> line, false)) |> List.map ~f:fst
;;

let instance point =
  match String.rsplit2 point.name ~on:'/' with
  | Some (instance, _) when not (List.mem [ "in"; "out"; "inout" ] point.kind ~equal:String.equal) ->
    instance
  | _ -> point.name
;;

let stages points =
  List.group points ~break:(fun a b ->
    Option.is_some b.net_before
    || not (String.equal (instance a) (instance b) && String.equal a.kind b.kind))
;;

let vertical ~width nodes =
  let render lines =
    let text = String.concat lines ~sep:": " in
    if width >= 8
    then List.map (wrapped ~width:(width - 2) text) ~f:(fun line -> "⟦" ^ line ^ "⟧")
    else wrapped ~width text
  in
  List.map nodes ~f:render
  |> List.intersperse ~sep:[ "▼" ]
  |> List.concat
;;

let overview ~width ~startpoint ~endpoint ~groups =
  let name = function
    | None -> "Unknown"
    | Some header -> Option.value (identity header) ~default:"Unknown"
  in
  let launch = [ "Launch"; name startpoint ]
  and capture = [ "Capture"; name endpoint ] in
  let logic =
    [ "Logic"
    ; (match groups with
       | None -> "count unknown"
       | Some groups ->
         let count = Int.max 0 (List.length groups - 2) in
         sprintf "%d stage%s" count (if count = 1 then "" else "s"))
    ]
  in
  let natural_width lines =
    4 + List.fold lines ~init:1 ~f:(fun n line ->
      Int.max n (cell_width (Artifact_view.safe line)))
  in
  let logic_width = natural_width logic in
  let remaining = width - logic_width - 6 in
  if remaining < 21
  then vertical ~width [ launch; logic; capture ]
  else (
    let launch_width =
      Int.clamp_exn
        (Int.max (remaining / 2) (remaining - natural_width capture)
         |> Int.min (natural_width launch))
        ~min:10
        ~max:(remaining - 11)
    in
    let boxes =
      [ box ~width:launch_width launch
      ; box ~width:logic_width logic
      ; box ~width:(remaining - launch_width) capture
      ]
    in
    let height = List.fold boxes ~init:0 ~f:(fun n rows -> Int.max n (List.length rows)) in
    let boxes =
      List.map boxes ~f:(fun rows ->
        let box_width = cell_width (List.hd_exn rows) in
        let fill = "│" ^ String.make (box_width - 2) ' ' ^ "│" in
        List.take rows (List.length rows - 1)
        @ List.init (height - List.length rows) ~f:(fun _ -> fill)
        @ [ List.last_exn rows ]
        |> Array.of_list)
    in
    List.init height ~f:(fun i ->
      List.map boxes ~f:(fun box -> box.(i))
      |> String.concat ~sep:(if i = 2 then "──→" else "   ")))
;;

let largest_increment points =
  List.fold points ~init:None ~f:(fun best point ->
    if not (finite point.delay)
    then best
    else (
      let value = Float.of_string point.delay in
      match best with
      | Some previous when Float.(value <= of_string previous.delay) -> best
      | _ -> Some point))
;;

let detailed_stages ~width ~unit_ ~largest groups =
  let is_largest point = Option.exists largest ~f:(phys_equal point) in
  let marked_wrap ~width lines =
    List.concat_map lines ~f:(fun (line, marked) ->
      List.mapi (wrapped ~width line) ~f:(fun i line -> line, marked && i = 0))
  in
  let largest_label point =
    "Largest increment: " ^ point.delay ^ unit_ ^ " to " ^ point.name
  in
  let point_rows point =
    [ point.name, false ]
    @ (if is_largest point && Option.is_none point.net_before
       then [ largest_label point, true ]
       else [])
    @ [ "Incr: " ^ point.delay ^ unit_, false; "Arrival: " ^ point.arrival ^ unit_, false ]
  in
  let stage group =
    let first = List.hd_exn group in
    let lines = ("(" ^ first.kind ^ ")", false) :: List.concat_map group ~f:point_rows in
    if width >= 8 then marked_box ~width lines else marked_wrap ~width lines
  in
  (* An explicit net row followed by a pin gives the reported increment to that
     pin. Without that evidence the connector carries no invented net delay. *)
  let wire group =
    let first = List.hd_exn group in
    let labels =
      match first.net_before with
      | None -> []
      | Some net ->
        [ "Net: " ^ net, false ]
        @ (if is_largest first then [ largest_label first, true ] else [])
        @ [ "Incr to " ^ first.name ^ ": " ^ first.delay ^ unit_, false ]
    in
    let indent = if width >= 8 then "  " else "" in
    let prefix = indent ^ "│ " in
    if width >= 8
    then
      marked_wrap ~width:(width - 4) labels
      |> List.map ~f:(fun (line, marked) -> prefix ^ line, marked)
      |> fun lines -> lines @ [ indent ^ "▼", false ]
    else marked_wrap ~width labels @ [ "▼", false ]
  in
  match groups with
  | [] -> []
  | first :: rest ->
    stage first @ List.concat_map rest ~f:(fun group -> wire group @ stage group)
;;

let render ~width ~(row : Asic_inspection.Row.t) ~(detail : Asic_inspection.Detail.t option) =
  if width <= 0 || not (Inspection_view.is_timing_path row)
  then [], None
  else (
    let startpoint = field row "startpoint"
    and endpoint = field row "endpoint" in
    let points =
      match startpoint, endpoint, detail with
      | Some startpoint, Some endpoint, Some detail
        when String.equal detail.row_id row.id
             && String.equal detail.domain "timing"
             && Option.is_none detail.error ->
        path_points ~startpoint ~endpoint detail.text
      | _ -> None
    in
    let unit_ =
      match row.unit_ with
      | Some unit_ when not (String.is_empty unit_) -> " " ^ unit_
      | _ -> " (unit unknown)"
    in
    let groups = Option.map points ~f:stages in
    let slack =
      match field row "slack" with
      | Some value when finite value ->
        wrapped ~width ("Slack: " ^ value ^ unit_ ^ " · " ^ row.status)
      | _ -> []
    in
    let prefix = slack @ overview ~width ~startpoint ~endpoint ~groups @ [ "" ] in
    match groups with
    | None -> prefix @ wrapped ~width "Path stages unavailable", None
    | Some groups ->
      let prefix = prefix @ wrapped ~width "Reported path stages" in
      let largest = Option.bind points ~f:largest_increment in
      let detail = detailed_stages ~width ~unit_ ~largest groups in
      let destination =
        List.findi detail ~f:(fun _ (_, marked) -> marked)
        |> Option.map ~f:(fun (i, _) -> List.length prefix + i)
      in
      prefix @ List.map detail ~f:fst, destination
  )
;;

let rows ~width ~row ~detail = fst (render ~width ~row ~detail)

let test_row : Asic_inspection.Row.t =
  { id = "path1"
  ; category = "timing_path"
  ; producer = "OpenSTA"
  ; corner = None
  ; group = None
  ; name = "launch -> capture"
  ; value = Some (-0.1)
  ; unit_ = Some "ns"
  ; status = "violated"
  ; source = ""
  ; fields = [ "startpoint", "launch (flip-flop)"; "endpoint", "capture (flip-flop)" ]
  }
;;

let test_point fanout delay arrival name kind =
  sprintf "%6s%12s%12s%12s%12s ^ %s (%s)" fanout "" "0.100" delay arrival name kind
;;

let test_text =
  [ "Startpoint: launch (flip-flop)"
  ; "Endpoint: capture (flip-flop)"
  ; table_header
  ; test_point "2" "0.10" "0.10" "clockbuf/X" "BUF"
  ; test_point "" "0.02" "0.12" "launch/CLK" "DFF"
  ; test_point "1" "0.25" "0.37" "launch/Q" "DFF"
  ; "                                                         data_net (net)"
  ; test_point "" "-0.01" "0.36" "logic/A" "INV"
  ; test_point "1" "0.31" "0.67" "logic/Y" "INV"
  ; test_point "" "0.04" "0.71" "capture/D" "DFF"
  ; "                                              0.71   data arrival time"
  ; test_point "2" "0.13" "0.13" "capture_clock/X" "BUF"
  ; "                                              -0.71   data arrival time"
  ]
  |> List.mapi ~f:(fun i line -> sprintf "%d: %s" (i + 1) line)
  |> String.concat ~sep:"\n"
;;

let%test_unit "numbered native path excludes launch and capture clock points" =
  let points = path_points ~startpoint:"launch" ~endpoint:"capture" test_text |> Option.value_exn in
  [%test_eq: string list]
    (List.map points ~f:(fun point -> point.name))
    [ "launch/Q"; "logic/A"; "logic/Y"; "capture/D" ];
  [%test_eq: string list]
    (List.map points ~f:(fun point -> point.delay))
    [ "0.25"; "-0.01"; "0.31"; "0.04" ];
  [%test_eq: string option list]
    (List.map points ~f:(fun point -> point.net_before))
    [ None; Some "data_net"; None; None ];
  assert (Option.is_none (path_points ~startpoint:"launch" ~endpoint:"other" test_text));
  assert (Option.is_none (path_points ~startpoint:"other" ~endpoint:"capture" test_text))
;;

let%test_unit "input port, external delay and net rows retain only data points" =
  let excerpt =
    String.concat ~sep:"\n"
      [ "Startpoint: rst_n (input port clocked by clk)"
      ; "Endpoint: _0874_ (rising edge-triggered flip-flop clocked by clk)"
      ; table_header
      ; "---------------------------------------------------------------------------------------------"
      ; "                                  0.000000    0.000000   clock clk (rise edge)"
      ; "                                  1.000000    1.000000 ^ input external delay"
      ; "     1    0.002014    0.031368    0.002792    1.002792 ^ rst_n (in)"
      ; "                                                         rst_n (net)"
      ; "                      0.055801    0.000183    9.186471 ^ _0874_/D (sg13cmos5l_dfrbpq_1)"
      ; "                                              9.186471   data arrival time"
      ]
  in
  let parse = path_points ~startpoint:"rst_n" ~endpoint:"_0874_" in
  let points = parse excerpt |> Option.value_exn in
  [%test_eq: string list] (List.map points ~f:(fun p -> p.name)) [ "rst_n"; "_0874_/D" ];
  assert (Option.is_none (parse (String.substr_replace_all excerpt ~pattern:"9.186471   data" ~with_:"8.186471   data")));
  assert (Option.is_none (parse (String.substr_replace_all excerpt ~pattern:"0.000183" ~with_:"     NaN")));
  assert (Option.is_none (parse (String.substr_replace_all excerpt ~pattern:"data arrival time" ~with_:"data required time")))
;;

let%test_unit "endpoint fallback preserves path identity and is width bounded" =
  let row = { test_row with fields = [ "startpoint", "広い名\027"; "endpoint", "capture" ] } in
  for width = 0 to 100 do
    let lines = rows ~width ~row ~detail:None in
    assert (List.for_all lines ~f:(fun line -> cell_width line <= width));
    assert (List.for_all lines ~f:(fun line -> not (String.contains line '\027')))
  done;
  let lines = rows ~width:80 ~row ~detail:None |> String.concat ~sep:"\n" in
  assert (String.is_substring lines ~substring:"Path stages unavailable");
  assert (String.is_substring lines ~substring:"capture");
  assert (not (String.is_substring lines ~substring:"Incr:"));
  assert (List.is_empty (rows ~width:80 ~row:{ row with category = "clock" } ~detail:None))
;;

let%test_unit "delay annotations use raw increments, arrival and recorded units" =
  let detail : Asic_inspection.Detail.t =
    { run = Asic_snapshot_fixture.run_a
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "digest"
    ; row_id = test_row.id
    ; text = test_text
    ; error = None
    }
  in
  let render row detail = rows ~width:80 ~row ~detail:(Some detail) |> String.concat ~sep:"\n" in
  let screen = render test_row detail in
  let violated = { test_row with fields = ("slack", "-0.000182") :: test_row.fields } in
  assert (String.is_prefix (render violated detail) ~prefix:"Slack: -0.000182 ns · violated");
  List.iter [ "launch/Q"; "logic/A"; "logic/Y"; "capture/D"; "Incr: -0.01 ns"; "Arrival: 0.67 ns"
            ; "│ Net: data_net"; "│ Incr to logic/A: -0.01 ns" ]
    ~f:(fun substring -> assert (String.is_substring screen ~substring));
  List.iter [ "clockbuf"; "launch/CLK"; "capture_clock"; "Arrival: -0.71" ]
    ~f:(fun substring -> assert (not (String.is_substring screen ~substring)));
  assert (String.is_substring (render { test_row with unit_ = None } detail)
            ~substring:"Incr: -0.01 (unit unknown)");
  assert (not (String.is_substring screen ~substring:"Incr to capture/D"));
  let lines = rows ~width:80 ~row:test_row ~detail:(Some detail) in
  let overview = List.take lines 4 in
  assert (List.exists overview ~f:(fun line ->
    List.for_all [ "launch"; "1 stage"; "capture"; "──→" ]
      ~f:(fun substring -> String.is_substring line ~substring)));
  let narrow = rows ~width:18 ~row:test_row ~detail:(Some detail) in
  assert (List.exists narrow ~f:(fun line -> String.is_substring line ~substring:"▼"));
  assert (not (List.exists narrow ~f:(fun line -> String.is_substring line ~substring:"──→")));
  let no_detail = List.take (rows ~width:80 ~row:test_row ~detail:None) 4 in
  assert (List.exists no_detail ~f:(fun line ->
    List.for_all [ "launch"; "count unknown"; "capture" ]
      ~f:(fun substring -> String.is_substring line ~substring)));
  List.iter
    [ { detail with row_id = "stale" }
    ; { detail with error = Some "failed" }
    ; { detail with text = "unsupported report" }
    ; { detail with domain = "clocks" }
    ]
    ~f:(fun detail ->
      let screen = render test_row detail in
      assert (String.is_substring screen ~substring:"Path stages unavailable");
      assert (not (String.is_substring screen ~substring:"Incr:")));
  for width = 1 to 100 do
    assert (List.for_all (rows ~width ~row:test_row ~detail:(Some detail))
              ~f:(fun line -> cell_width line <= width))
  done
;;

let%test_unit "long paths show both endpoints and the logic count before the detailed stages" =
  let stage_count = 24 in
  let logic =
    List.concat_map (List.range 0 stage_count) ~f:(fun i ->
      let name = sprintf "logic_%d" i in
      [ test_point "" "0.01" "1.00" (name ^ "/A") "BUF"
      ; test_point "1" "0.05" "1.00" (name ^ "/X") "BUF"
      ])
  in
  let text =
    [ "Startpoint: launch (flip-flop)"
    ; "Endpoint: capture (flip-flop)"
    ; table_header
    ; test_point "1" "0.25" "0.37" "launch/Q" "DFF"
    ]
    @ logic
    @ [ test_point "" "0.04" "1.04" "capture/D" "DFF"
      ; "                                              1.04   data arrival time"
      ]
    |> String.concat ~sep:"\n"
  in
  let detail : Asic_inspection.Detail.t =
    { run = Asic_snapshot_fixture.run_a
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "digest"
    ; row_id = test_row.id
    ; text
    ; error = None
    }
  in
  let lines = rows ~width:70 ~row:test_row ~detail:(Some detail) in
  let first_viewport = List.take lines 4 |> String.concat ~sep:"\n" in
  List.iter [ "launch"; "24 stages"; "capture" ] ~f:(fun substring ->
    assert (String.is_substring first_viewport ~substring));
  assert (not (String.is_substring first_viewport ~substring:"logic_0"));
  assert (List.exists lines ~f:(fun line -> String.is_substring line ~substring:"logic_23/X"));
  let narrow = rows ~width:20 ~row:test_row ~detail:(Some detail) in
  let first_viewport = List.take narrow 5 |> String.concat ~sep:"\n" in
  List.iter [ "launch"; "24 stages"; "capture" ] ~f:(fun substring ->
    assert (String.is_substring first_viewport ~substring));
  assert (List.for_all narrow ~f:(fun line -> cell_width line <= 20))
;;

let%test_unit "largest increment destination is numeric signed first tie and width exact" =
  let detail : Asic_inspection.Detail.t =
    { run = Asic_snapshot_fixture.run_a
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "digest"
    ; row_id = test_row.id
    ; text = test_text
    ; error = None
    }
  in
  let replace text old_point new_point =
    String.substr_replace_all text ~pattern:old_point ~with_:new_point
  in
  let text =
    replace test_text
      (test_point "2" "0.10" "0.10" "clockbuf/X" "BUF")
      (test_point "2" "99.0" "0.10" "clockbuf/X" "BUF")
    |> fun text ->
    replace text
      (test_point "2" "0.13" "0.13" "capture_clock/X" "BUF")
      (test_point "2" "100.0" "0.13" "capture_clock/X" "BUF")
  in
  let detail = { detail with text } in
  let check detail expected =
    let lines, index = render ~width:80 ~row:test_row ~detail:(Some detail) in
    let index = Option.value_exn index in
    assert (String.is_substring (List.nth_exn lines index) ~substring:expected);
    assert (List.count lines ~f:(fun line ->
      String.is_substring line ~substring:"Largest increment:") = 1);
    for width = 1 to 100 do
      let lines, index = render ~width ~row:test_row ~detail:(Some detail) in
      let index = Option.value_exn index in
      assert (index >= 0 && index < List.length lines);
      assert (String.is_substring (List.nth_exn lines index) ~substring:"L");
      assert (List.for_all lines ~f:(fun line -> cell_width line <= width));
      [%test_eq: string list] lines (rows ~width ~row:test_row ~detail:(Some detail))
    done;
    lines, index
  in
  ignore (check detail "Largest increment: 0.31 ns to logic/Y" : string list * int);
  let text =
    [ "1", "0.25", "0.37", "launch/Q", "DFF", "-2.0"
    ; "", "-0.01", "0.36", "logic/A", "INV", "-0.5"
    ; "1", "0.31", "0.67", "logic/Y", "INV", "-0.50"
    ; "", "0.04", "0.71", "capture/D", "DFF", "-10.0"
    ]
    |> List.fold ~init:text ~f:(fun text (fanout, old, arrival, name, kind, next) ->
      replace text (test_point fanout old arrival name kind)
        (test_point fanout next arrival name kind))
  in
  let lines, index = check { detail with text } "Largest increment: -0.5 ns to logic/A" in
  assert (String.is_substring (List.nth_exn lines (index - 1)) ~substring:"Net: data_net");
  assert (String.is_substring (List.nth_exn lines (index + 1)) ~substring:"Incr to logic/A");
  List.iter [ None; Some { detail with error = Some "failed" }; Some { detail with text = "unknown" } ]
    ~f:(fun detail -> assert (Option.is_none (snd (render ~width:80 ~row:test_row ~detail))));
  assert (Option.is_none (snd (render ~width:0 ~row:test_row ~detail:(Some detail))));
  assert (Option.is_none (snd (render ~width:80 ~row:{ test_row with category = "clock" }
                                ~detail:(Some detail))))
;;

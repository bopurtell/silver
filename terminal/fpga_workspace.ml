open! Core
open Silver_protocol

module Action = V1.Fpga_action
module Run = V1.Fpga_run
module Catalog = Silver_backend.Fpga_catalog
module E = Evidence_style

type target = Action.Kind.t * string [@@deriving sexp, equal]

type pane =
  | Target
  | Runs
  | Stages
  | Clocks
  | Timing
  | Resources
  | Artifacts
  | Log
[@@deriving equal]

let pane = function
  | "fpga-target" -> Some Target
  | "fpga-runs" -> Some Runs
  | "fpga-stages" -> Some Stages
  | "fpga-clocks" -> Some Clocks
  | "fpga-timing" -> Some Timing
  | "fpga-resources" -> Some Resources
  | "fpga-artifacts" -> Some Artifacts
  | "fpga-log" -> Some Log
  | _ -> None
;;

let title = function
  | Target -> "FPGA target"
  | Runs -> "FPGA runs"
  | Stages -> "FPGA stages"
  | Clocks -> "FPGA clocks"
  | Timing -> "FPGA timing"
  | Resources -> "FPGA resources"
  | Artifacts -> "FPGA artifacts"
  | Log -> "FPGA console"
;;

let is_pane kind = Option.is_some (pane kind)

type input =
  | Move of int
  | Scroll of int
  | Open
  | Pick_target
  | Pick_profile
  | Pick_through
  | Review_launch
  | Pin
  | Follow
  | Set_baseline
  | Compare
  | Continue
  | Details

type selection =
  { profile : string
  ; through : Action.Stage.t
  ; pinned : string option
  ; stage : string option
  ; artifact : string option
  ; baseline : string option
  }
[@@deriving sexp, equal]

type saved = { target : target option; selections : (target * selection) list }
[@@deriving sexp, equal]

let empty = { target = None; selections = [] }

let default =
  { profile = "default"; through = Rtl; pinned = None; stage = None
  ; artifact = None; baseline = None }
;;

let selection saved key =
  List.Assoc.find saved.selections key ~equal:equal_target |> Option.value ~default
;;

let update saved key f =
  { saved with
    selections =
      List.take ((key, f (selection saved key))
                 :: List.Assoc.remove saved.selections key ~equal:equal_target) 128
  }
;;

let key (target : Catalog.target) = target.kind, target.id

let kind_title = function
  | Action.Kind.Image -> "Image"
  | Synthesis -> "IP / OOC"
;;

let target_title (kind, id) = kind_title kind ^ " · " ^ id
let targets (catalog : Catalog.t) = catalog.images @ catalog.synthesis

let selected_target saved catalog =
  let targets = targets catalog in
  match saved.target with
  | None -> List.hd targets
  | Some wanted -> List.find targets ~f:(fun target -> equal_target wanted (key target))
;;

let profile (catalog : Catalog.t) selected =
  List.find catalog.profiles ~f:(fun profile -> String.equal profile.id selected.profile)
;;

let endpoints catalog kind =
  Catalog.stages catalog kind
  |> List.map ~f:(fun (stage : Run.stage) -> stage.through)
  |> List.stable_dedup ~compare:(fun a b ->
    String.compare (Action.Stage.name a) (Action.Stage.name b))
;;

let endpoint_title = function
  | Action.Stage.Rtl -> "RTL"
  | Synth -> "Synthesis"
  | Implement -> "Implementation"
  | Bitstream -> "Bitstream"
;;

let inspected runs selected =
  match selected.pinned with
  | None -> List.hd runs
  | Some directory -> List.find runs ~f:(fun (run : Run.snapshot) ->
      String.equal run.directory directory)
;;

let lifecycle = function
  | Run.Active -> "Active"
  | Interrupted -> "Interrupted"
  | Finished state -> Job.State.sexp_of_t state |> Sexp.to_string
;;

let progress = function
  | Run.Pending -> "Pending"
  | Running -> "Running"
  | Complete -> "Complete"
  | Failed -> "Failed"
  | Reused -> "Reused"
;;

let assessment = function
  | Run.Unknown -> "unknown"
  | Passed -> "passed"
  | Violated -> "violated"
;;

let stage_key (row : Run.stage_progress) = Run.Step.name row.stage.id

let selected_stage selected (run : Run.snapshot) =
  let find id = List.find run.stages ~f:(fun row -> String.equal id (stage_key row)) in
  match Option.bind selected.stage ~f:find with
  | Some _ as stage -> stage
  | None ->
    (match List.find run.stages ~f:(fun row ->
       match row.status with Running | Failed -> true | _ -> false) with
     | Some _ as stage -> stage
     | None -> List.find (List.rev run.stages) ~f:(fun row -> row.requested))
;;

let selected_artifact selected (run : Run.snapshot) =
  match selected.artifact with
  | Some name when List.mem run.artifacts name ~equal:String.equal -> Some name
  | _ -> List.hd run.artifacts
;;

let move choices ~key ~current delta =
  let index =
    Option.bind current ~f:(fun current ->
      List.findi choices ~f:(fun _ choice -> String.equal (key choice) current))
    |> Option.map ~f:fst
    |> Option.value ~default:(if delta < 0 then List.length choices else -1)
  in
  List.nth choices (Int.max 0 (Int.min (List.length choices - 1) (index + delta)))
;;

let checkpoint_endpoints (run : Run.snapshot) =
  if not (run.validated && Option.is_some run.tool_version && Option.is_some run.input_digest)
  then []
  else
    match run.action.kind, run.lifecycle, run.action.stage with
    | Image, Finished Complete, Synth -> [ Action.Stage.Implement; Bitstream ]
    | Image, Finished Complete, Implement -> [ Bitstream ]
    | _ -> []
;;

let number value = Option.value_map value ~default:"—" ~f:(sprintf "%.5g")

let metrics_rows (metrics : Run.metrics) =
  [ "LUT", metrics.lut; "FF", metrics.ff; "BRAM", metrics.bram; "DSP", metrics.dsp
  ; "WNS (ns)", metrics.wns_ns; "TNS (ns)", metrics.tns_ns
  ; "WHS (ns)", metrics.whs_ns; "THS (ns)", metrics.ths_ns
  ; "DRC errors", metrics.drc_errors; "DRC warnings", metrics.drc_warnings
  ]
;;

let run_label (run : Run.snapshot) =
  sprintf "%s · %s · %s · %s" (Filename.basename run.directory)
    (Action.Stage.name run.action.stage) run.profile (lifecycle run.lifecycle)
;;

let details (run : Run.snapshot) =
  [ "Run: " ^ run_label run
  ; "Target: " ^ target_title (run.action.kind, run.action.id)
  ; "Part: " ^ run.part ^ " · Top: " ^ run.top
  ; "Environment: " ^
    (match run.environment with Inherit_daemon -> "daemon process" | Opam_switch s -> "opam:" ^ s)
  ; "Directory: " ^ run.directory
  ; "Timing evidence: " ^ assessment run.timing ^ " · DRC evidence: " ^ assessment run.drc
  ; (if run.validated then "Result: validated" else "Result: no validated result")
  ; "Acceptance has not been recorded by Silver."
  ]
  @ List.filter_map
      [ "Parent", run.parent; "Tool", run.tool_version; "Input digest", run.input_digest
      ; "Failure", run.failure ]
      ~f:(fun (label, value) -> Option.map value ~f:(fun value -> label ^ ": " ^ value))
  @ run.diagnostics
;;

let comparison (compared : Run.comparison) =
  [ "Same-target run comparison (candidate − baseline)"
  ; "Baseline: " ^ run_label compared.baseline
  ; "Candidate: " ^ run_label compared.candidate
  ; "Metric: baseline → candidate (delta)"
  ]
  @ List.map3_exn
      (metrics_rows compared.baseline.metrics)
      (metrics_rows compared.candidate.metrics)
      (metrics_rows compared.delta)
      ~f:(fun (label, baseline) (_, candidate) (_, delta) ->
        sprintf "%s: %s → %s (%s)" label (number baseline) (number candidate)
          (Option.value_map delta ~default:"—" ~f:(sprintf "%+.5g")))
;;

let span role text : E.span = { text; role }
let cell_width text = Bonsai_term.View.width (Bonsai_term.View.text text)

let observed_width ~min ~max rows ~f =
  (* Measure the full table before slicing the viewport; scroll and selection
     should not move columns. Limit the effect of exceptionally long labels. *)
  List.fold rows ~init:min ~f:(fun widest row ->
    Int.max widest (Int.min max (cell_width (Artifact_view.safe (f row)))))
;;

let clip ~width text =
  let text = Artifact_view.safe text in
  if width <= 0 then ""
  else if cell_width text <= width then text
  else E.text (E.clip ~width:(width - 1) (E.plain text)) ^ "…"
;;

let cell ?(right = false) width role text =
  let text = clip ~width text in
  let pad = String.make (Int.max 0 (width - cell_width text)) ' ' in
  if right then [ span Plain pad; span role text ] else [ span role text; span Plain pad ]
;;

let columns ?(gap = 1) cells =
  List.concat (List.intersperse cells ~sep:(E.plain (String.make gap ' ')))
;;
let heading text = [ span Muted text ]
let plain_rows = List.map ~f:E.plain
let hint_row show text = if show then [ heading text ] else []

let selection_gutter selected = E.plain (if selected then "› " else "  ")

let list_rows ~height ~hint ?header ~selected ~key ~label choices =
  let index =
    Option.bind selected ~f:(fun id ->
      List.findi choices ~f:(fun _ row -> String.equal id (key row)))
    |> Option.map ~f:fst
  in
  let hints = List.map (Option.to_list hint) ~f:heading in
  let chrome = hints @ (if height >= 3 + List.length hints then Option.to_list header else []) in
  let length = Int.max 0 (height - List.length chrome) in
  let start = Int.max 0 (Option.value index ~default:0 - length + 1) in
  chrome
  @ (List.drop choices start
     |> Fn.flip List.take length
     |> List.map ~f:(fun row ->
       let current = Option.equal String.equal selected (Some (key row)) in
       selection_gutter current @ label row))
;;

let lifecycle_role : Run.lifecycle -> E.Role.t = function
  | Active | Finished (Starting | Running) -> Running
  | Finished Complete -> Passed
  | Finished Failed -> Failed
  | Interrupted | Finished (Queued | Cancelled) -> Pending
;;

let progress_role : Run.status -> E.Role.t = function
  | Running -> Running
  | Complete -> Passed
  | Reused -> Validated
  | Failed -> Failed
  | Pending -> Pending
;;

let run_table ~width ~height ~hint ~selected ~baseline runs =
  let status_width = Int.clamp_exn (width - 9) ~min:0 ~max:11 in
  let endpoint_limit =
    if width >= 52 then 14 else if width >= 40 then 7 else if width >= 29 then 5 else 0
  in
  let endpoint stage =
    if endpoint_limit = 14
    then endpoint_title stage
    else (
      match stage with
      | Action.Stage.Rtl -> "RTL"
      | Synth -> "Synth"
      | Implement -> "Impl"
      | Bitstream -> if endpoint_limit >= 7 then "Bitstrm" else "Bit")
  in
  let endpoint_header = if endpoint_limit < 7 then "End" else "Through" in
  let endpoint_width =
    if endpoint_limit = 0 then 0
    else observed_width ~min:(cell_width endpoint_header) ~max:endpoint_limit runs
      ~f:(fun (r : Run.snapshot) -> endpoint r.action.stage)
  in
  let profile_limit =
    if width >= 36 then Int.clamp_exn ((width - 30) / 2) ~min:4 ~max:16 else 0
  in
  let profile_width =
    if profile_limit = 0 then 0
    else observed_width ~min:(Int.min 7 profile_limit) ~max:profile_limit runs
      ~f:(fun (r : Run.snapshot) -> r.profile)
  in
  let ids = List.map runs ~f:(fun (r : Run.snapshot) -> Filename.basename r.directory) in
  let occupied width = if width = 0 then 0 else width + 1 in
  let id_room =
    Int.max 0 (width - 4 - occupied status_width - occupied endpoint_width - occupied profile_width)
  in
  let id_width = Int.min id_room (observed_width ~min:6 ~max:36 ids ~f:Fn.id) in
  let display_id =
    if id_width = 0 then Fn.const ""
    else Presentation.identifiers ~width:id_width ~compress:(id_width < 14) ids
  in
  let render ~baseline ~id ~endpoint ~profile ~status ~label_role ~status_role =
    (if baseline then [ span Validated "B " ] else E.plain "  ")
    @ columns
        ([ cell id_width label_role id ]
         @ (if endpoint_width = 0 then [] else [ cell endpoint_width label_role endpoint ])
         @ (if profile_width = 0 then [] else [ cell profile_width label_role profile ])
         @ (if status_width = 0 then [] else [ cell status_width status_role status ]))
  in
  list_rows ~height ~hint
    ~header:(selection_gutter false
             @ render ~baseline:false ~id:"Run ID"
                 ~endpoint:endpoint_header ~profile:"Profile"
                 ~status:"Status" ~label_role:Muted ~status_role:Muted)
    ~selected ~key:(fun (r : Run.snapshot) -> r.directory)
    ~label:(fun r ->
      render ~baseline:(Option.equal String.equal baseline (Some r.directory))
        ~id:(display_id (Filename.basename r.directory)) ~endpoint:(endpoint r.action.stage)
        ~profile:r.profile ~status:(lifecycle r.lifecycle) ~label_role:Plain
        ~status_role:(lifecycle_role r.lifecycle))
    runs
  |> fun rows -> if width < 10 then List.map rows ~f:(E.clip ~width) else rows
;;

let missing = "—"

let stages_table ~width ~height ~hint ~selected (stages : Run.stage_progress list) ~planning =
  let duration ms = sprintf "%.3fs" (ms /. 1000.) in
  let duration_width =
    if width < 25 then 0 else Int.clamp_exn (width / 4) ~min:8 ~max:12
  in
  let status_width =
    if duration_width = 0 then Int.min 13 (Int.max 1 (width - 8))
    else Int.clamp_exn (width - duration_width - 9) ~min:8 ~max:13
  in
  let name_width =
    Int.min
      (width - 3 - status_width - (if duration_width = 0 then 0 else duration_width + 1))
      (observed_width ~min:5 ~max:28 stages ~f:(fun row -> row.stage.label))
  in
  let render ~name ~name_role ~status ~status_role ~duration ~duration_role =
    columns
      ([ cell name_width name_role name; cell status_width status_role status ]
       @ if duration_width = 0 then []
         else [ cell ~right:true duration_width duration_role duration ])
  in
  list_rows ~height ~hint
    ~header:(selection_gutter false
             @ render ~name:"Stage" ~name_role:Muted ~status:"Status" ~status_role:Muted
                 ~duration:"Duration" ~duration_role:Muted)
    ~selected ~key:stage_key
    ~label:(fun row ->
      let status, status_role =
        if not row.requested then (if status_width < 13 then "Excluded" else "Not requested"), E.Role.Muted
        else if planning then "Planned", Pending
        else progress row.status, progress_role row.status
      in
      let duration, duration_role =
        match row.duration_ms with
        | Some ms when row.requested && not planning -> duration ms, E.Role.Plain
        | _ -> missing, Muted
      in
      render ~name:row.stage.label ~name_role:Plain ~status ~status_role ~duration ~duration_role)
    stages
;;

let measured format = function
  | Some value when Float.is_finite value -> format value, E.Role.Plain
  | _ -> missing, Muted
;;

let count_value value =
  if Float.equal value 0. then "0"
  else if Float.is_integer value then sprintf "%.0f" value
  else Float.to_string value
;;

let hierarchy_tree (hierarchy : Run.utilization list) =
  let names = Hash_set.create (module String) in
  let hierarchy =
    List.filter hierarchy ~f:(fun row ->
      if String.is_empty row.name then false
      else
        match Hash_set.strict_add names row.name with
        | Ok -> true
        | Duplicate -> false)
  in
  let children = Hashtbl.create (module String) in
  (* A retained hierarchy can be partial. Attach a row to the nearest
     reported ancestor instead of inventing utilization for missing levels. *)
  let rec parent name =
    match String.rsplit2 name ~on:'/' with
    | None | Some ("", _) -> ""
    | Some (prefix, _) -> if Hash_set.mem names prefix then prefix else parent prefix
  in
  List.iter (List.rev hierarchy) ~f:(fun row ->
    Hashtbl.add_multi children ~key:(parent row.name) ~data:row);
  let rec render prefix name =
    let siblings = Hashtbl.find_multi children name in
    let last = List.length siblings - 1 in
    List.concat_mapi siblings ~f:(fun i row ->
      let branch, continuation = if i = last then "└─ ", "   " else "├─ ", "│  " in
      let leaf =
        match String.rsplit2 row.name ~on:'/' with
        | Some (_, leaf) when not (String.is_empty leaf) -> leaf
        | _ -> row.name
      in
      (prefix, branch, leaf, row) :: render (prefix ^ continuation) row.name)
  in
  render "" ""
;;

let tree_label ~width (prefix, branch, leaf) =
  if String.is_empty prefix || cell_width prefix + 7 <= width then prefix ^ branch ^ leaf
  else if width >= 9 then "… " ^ branch ^ leaf
  else if width >= 5 then branch ^ leaf
  else leaf
;;

let resources_rows ~width ~metrics:(m : Run.metrics) (hierarchy : Run.utilization list) =
  let labels = [ "LUT"; "FF"; "BRAM"; "DSP" ] in
  let values ~lut ~ff ~bram ~dsp = List.map [ lut; ff; bram; dsp ] ~f:(measured count_value) in
  let totals =
    ("", "", "Total"), values ~lut:m.lut ~ff:m.ff ~bram:m.bram ~dsp:m.dsp
  in
  let entries =
    totals :: List.map (hierarchy_tree hierarchy) ~f:(fun (prefix, branch, leaf, r) ->
      (prefix, branch, leaf), values ~lut:r.lut ~ff:r.ff ~bram:r.bram ~dsp:r.dsp)
  in
  let metric_widths =
    List.fold entries ~init:(List.map labels ~f:cell_width) ~f:(fun widths (_, values) ->
      List.map2_exn widths values ~f:(fun width (value, _) -> Int.max width (cell_width value)))
  in
  let preferred_name =
    observed_width ~min:9 ~max:48 entries ~f:(fun ((prefix, branch, leaf), _) ->
      prefix ^ branch ^ leaf)
  in
  let room = width - List.sum (module Int) metric_widths ~f:Fn.id in
  let gap = if room >= preferred_name + (2 * List.length labels) then 2 else 1 in
  let name_width = Int.min preferred_name (room - (gap * List.length labels)) in
  if name_width >= 9 then (
    let render name role values =
      columns ~gap
        (cell name_width role name
         :: List.map2_exn metric_widths values ~f:(fun width (value, role) ->
           cell ~right:true width role value))
    in
    render "Hierarchy" Muted (List.map labels ~f:(fun name -> name, E.Role.Muted))
    :: List.map entries ~f:(fun (name, values) -> render (tree_label ~width:name_width name) Plain values))
  else
    (* Each metric retains its label and full value when the four columns don't fit. *)
    let value_width =
      Int.min (Int.max 0 (width - 5)) (List.fold metric_widths ~init:0 ~f:Int.max)
    in
    List.concat_map entries ~f:(fun (name, values) ->
      E.plain (clip ~width (tree_label ~width name))
      :: List.map2_exn labels values ~f:(fun label (value, role) ->
        columns [ cell 4 Muted label; cell ~right:true value_width role value ]))
;;

let slack = function
  | Some value when Float.is_finite value ->
    if Float.(value > 0.) then sprintf "%+.5g" value, E.Role.Passed
    else if Float.(value < 0.) then sprintf "%.5g" value, Failed
    else "0", Plain
  | _ -> missing, Muted
;;

let clocks_rows ~width (clocks : Run.clock list) =
  let valid_period value =
    if Float.is_finite value && Float.(value > 0.) then Some value else None
  in
  let columns_of_values headers ~right values =
    List.fold values ~init:(List.map headers ~f:cell_width) ~f:(fun widths row ->
      List.map2_exn widths row ~f:(fun width (value, _) -> Int.max width (cell_width value)))
    |> List.map ~f:(fun width (value, role) -> cell ~right width role value)
  in
  let headers = [ "Period ns"; "MHz"; "WNS ns"; "WHS ns" ] in
  let metrics =
    List.map clocks ~f:(fun clock ->
      let period = valid_period clock.period_ns in
      (* Convert the constrained period from ns to MHz. *)
      let frequency = Option.map period ~f:(fun period -> 1000. /. period) in
      [ measured (sprintf "%.5g") period; measured (sprintf "%.5g") frequency
      ; slack clock.wns_ns; slack clock.whs_ns ])
  in
  let identity =
    [ "Kind", (fun (clock : Run.clock) -> Option.map clock.kind ~f:String.capitalize)
    ; "Source", (fun clock -> clock.source)
    ; "Master", (fun clock -> clock.master) ]
    |> List.filter ~f:(fun (_, get) -> List.exists clocks ~f:(fun clock -> Option.is_some (get clock)))
  in
  let labeled (label, (value, role)) =
    let prefix = label ^ " " in
    heading (clip ~width prefix) @ [ span role (clip ~width:(width - cell_width prefix) value) ]
  in
  let detail_rows clock =
    List.filter_map identity ~f:(fun (label, get) ->
      Option.map (get clock) ~f:(fun value -> labeled (label, (value, E.Role.Plain))))
  in
  let header_cells headers cells =
    List.map2_exn cells headers ~f:(fun render text -> render (text, E.Role.Muted))
  in
  let metric_table headers =
    let cells = columns_of_values headers ~right:true metrics in
    headers, cells, cell_width (E.text (columns (header_cells headers cells)))
  in
  let headers, metric_cells, metrics_width =
    let _, _, full_width as full = metric_table headers in
    if width - full_width >= 9 then full else metric_table [ "ns"; "MHz"; "WNS ns"; "WHS ns" ]
  in
  if List.is_empty clocks then [ heading (clip ~width "No clock evidence available.") ]
  else if width - metrics_width < 9 then
    List.concat_map (List.zip_exn clocks metrics) ~f:(fun (clock, values) ->
      let labels = [ "Period"; "Freq"; "WNS"; "WHS" ] in
      let units = [ "ns"; "MHz"; "ns"; "ns" ] in
      let values =
        List.map2_exn units values ~f:(fun unit (value, role) ->
          (if String.equal value missing then value else value ^ " " ^ unit), role)
      in
      E.plain (clip ~width clock.name)
      :: (List.map (List.zip_exn labels values) ~f:labeled @ detail_rows clock))
  else (
    let metadata =
      List.map clocks ~f:(fun clock ->
        List.map identity ~f:(fun (_, get) ->
          match get clock with
          | None -> missing, E.Role.Muted
          | Some value -> Artifact_view.safe value, Plain))
    in
    let metadata_headers = List.map identity ~f:fst in
    let metadata_cells = columns_of_values metadata_headers ~right:false metadata in
    let metadata_width =
      cell_width (E.text (columns (header_cells metadata_headers metadata_cells)))
    in
    let preferred_name =
      observed_width ~min:8 ~max:36 clocks ~f:(fun clock -> clock.name)
    in
    let room = width - metrics_width - 1 in
    let inline = not (List.is_empty metadata_headers) && room >= preferred_name + metadata_width + 1 in
    let name_room = room - (if inline then metadata_width + 1 else 0) in
    let name_width = Int.min preferred_name name_room in
    let separators = List.length headers + (if inline then List.length metadata_headers else 0) in
    let gap = if name_room - name_width >= separators then 2 else 1 in
    let render name role values info =
      columns ~gap
        (cell name_width role name
         :: (List.map2_exn metric_cells values ~f:(fun cell value -> cell value)
             @ if inline then List.map2_exn metadata_cells info ~f:(fun cell value -> cell value)
               else []))
    in
    render "Clock" Muted (List.map headers ~f:(fun label -> label, E.Role.Muted))
      (List.map metadata_headers ~f:(fun label -> label, E.Role.Muted))
    :: (List.map3_exn clocks metrics metadata ~f:(fun clock values info ->
          render clock.name Plain values info)
        (* Keep the numeric rows together when source/master need separate lines. *)
        @ if inline then []
          else List.concat_map clocks ~f:(fun clock ->
            match detail_rows clock with
            | [] -> []
            | rows -> E.plain (clip ~width clock.name) :: rows)))
;;

let verdict_role : Run.assessment -> E.Role.t = function
  | Passed -> Passed
  | Violated -> Failed
  | Unknown -> Muted
;;

let drc_count ~nonzero value =
  match value with
  | Some value when Float.is_finite value && Float.(value > 0.) -> count_value value, nonzero
  | _ -> measured count_value value
;;

let timing_rows ~width ~timing ~drc ~(metrics : Run.metrics)
    ~(evidence : Run.evidence) =
  let verdict label value =
    let word = assessment value in
    let room = width - cell_width word in
    let label =
      if room >= cell_width label + 2 then label ^ ": "
      else if room > 0 then clip ~width:(room - 1) label ^ " "
      else ""
    in
    E.plain label @ [ span (verdict_role value) word ]
  in
  let timing = verdict "Timing" timing and drc = verdict "DRC" drc in
  let verdicts =
    if width >= 33 then [ timing @ E.plain " · " @ drc ] else [ timing; drc ]
  in
  let facts =
    [ ("WNS", "ns", slack metrics.wns_ns), ("TNS", "ns", slack metrics.tns_ns)
    ; ("WHS", "ns", slack metrics.whs_ns), ("THS", "ns", slack metrics.ths_ns)
    ; ("Errors", "", drc_count ~nonzero:Failed metrics.drc_errors),
      ("Warn", "", drc_count ~nonzero:Pending metrics.drc_warnings)
    ]
  in
  let value_width =
    List.fold facts ~init:1 ~f:(fun width ((_, _, (a, _)), (_, _, (b, _))) ->
      Int.max width (Int.max (cell_width a) (cell_width b)))
  in
  let paired_width = 18 + (2 * value_width) in
  let paired = width >= paired_width in
  let label_width =
    if paired
    then Int.min 6 (3 + ((width - paired_width) / 2))
    else Int.clamp_exn (width - value_width - 4) ~min:1 ~max:6
  in
  let fact (label, unit, (value, role)) =
    let label =
      match label with
      | "Errors" when label_width < 6 -> "Err"
      | "Warn" when label_width < 4 -> "Wrn"
      | label -> label
    in
    columns [ cell label_width Muted label; cell ~right:true value_width role value ]
    @ [ span Muted (if String.is_empty unit then "   " else " " ^ unit) ]
  in
  let summary =
    List.concat_map facts ~f:(fun (first, second) ->
      if not paired then [ fact first; fact second ]
      else [ columns [ fact first; E.plain "  "; fact second ] ])
  in
  let paths =
    let check (path : Run.timing_path) =
      match path.delay_type with
      | Some Setup -> "Setup"
      | Some Hold -> "Hold"
      | None -> missing
    in
    let clock_pair ?width (path : Run.timing_path) =
      match path.from_clock, path.to_clock with
      | None, None -> missing
      | Some clock, Some other when String.equal clock other -> clock
      | from, to_ ->
        let from = Option.value from ~default:missing in
        let to_ = Option.value to_ ~default:missing in
        let from, to_ =
          match width with
          | Some width when width >= 5 ->
            let room = width - 3 in
            let from_width = Int.min (cell_width from) (Int.max (room / 2) (room - cell_width to_)) in
            clip ~width:from_width from, clip ~width:(room - from_width) to_
          | _ -> from, to_
        in
        from ^ " → " ^ to_
    in
    let values =
      List.map evidence.paths ~f:(fun path -> path, slack (Some path.slack_ns))
    in
    let slack_width =
      List.fold values ~init:5 ~f:(fun width (_, (value, _)) ->
        Int.max width (cell_width value + 3))
    in
    let check_width =
      if List.exists evidence.paths ~f:(fun path -> Option.is_some path.delay_type)
      then observed_width ~min:5 ~max:8 evidence.paths ~f:check
      else 0
    in
    let room = width - slack_width - 4 - (if check_width = 0 then 0 else check_width + 1) in
    let clock_width =
      if List.exists evidence.paths ~f:(fun path ->
        Option.is_some path.from_clock || Option.is_some path.to_clock)
      then (
        let preferred = observed_width ~min:5 ~max:32 evidence.paths ~f:(fun path -> clock_pair path) in
        let available = room - 19 in
        if available >= Int.min 12 preferred then Int.min available preferred else 0)
      else 0
    in
    let endpoint_room = room - (if clock_width = 0 then 0 else clock_width + 1) in
    if endpoint_room >= 8 then (
      let preferred_source =
        observed_width ~min:4 ~max:36 values ~f:(fun (path, _) -> path.from)
      in
      let preferred_dest =
        observed_width ~min:4 ~max:48 values ~f:(fun (path, _) -> path.to_)
      in
      let source_width =
        Int.min preferred_source (Int.max (endpoint_room / 2) (endpoint_room - preferred_dest))
      in
      let dest_width = Int.min preferred_dest (endpoint_room - source_width) in
      let render ~slack ~role ~source ~dest ~sep ~endpoint_role ~check ~clock =
        columns
          ([ cell ~right:true slack_width role slack ]
           @ (if check_width = 0 then [] else [ cell check_width endpoint_role check ])
           @ [ cell source_width endpoint_role source; heading sep
             ; cell dest_width endpoint_role dest ]
           @ if clock_width = 0 then [] else [ cell clock_width endpoint_role clock ])
      in
      if List.is_empty values then []
      else
        render ~slack:"Slack" ~role:Muted ~source:"From" ~dest:"To" ~sep:" " ~endpoint_role:Muted
          ~check:"Check" ~clock:"Clock"
        :: List.map values ~f:(fun (path, (value, role)) ->
          render ~slack:(value ^ " ns") ~role ~source:path.from ~dest:path.to_ ~sep:"→"
            ~endpoint_role:Plain ~check:(check path) ~clock:(clock_pair ~width:clock_width path)))
    else
      List.concat_map values ~f:(fun (path, (value, role)) ->
        let check = if Option.is_none path.delay_type then [] else heading (" " ^ check path) in
        [ [ span role (value ^ " ns") ] @ check
        ; heading "From " @ E.plain (clip ~width:(width - 5) path.from)
        ; heading "To   " @ E.plain (clip ~width:(width - 5) path.to_)
        ])
  in
  verdicts @ summary @ paths
;;

let scroll_rows scroll rows =
  List.drop rows (Int.clamp_exn scroll ~min:0 ~max:(Int.max 0 (List.length rows - 1)))
;;

let rows ~pane ~width ~height ~hints ~scroll ~saved ~catalog ~runs ~log =
  let hint text = Option.some_if hints text in
  match catalog with
  | Error reason -> [ E.plain reason ]
  | Ok None -> [ heading "No FPGA target catalog for this project." ]
  | Ok (Some catalog) ->
    (match selected_target saved catalog with
     | None ->
       [ heading "No selected FPGA target is available."
       ; heading "Press t in FPGA target to choose a declaration."
       ]
     | Some target ->
       let selected = selection saved (key target) in
        let runs, error = match runs with Ok rows -> rows, [] | Error reason -> [], [ reason ] in
        let run = inspected runs selected in
        let absent =
          match error, selected.pinned with
          | _ :: _, _ -> plain_rows error
          | [], Some _ -> [ heading "Pinned run unavailable · f to follow latest" ]
          | [], None -> [ heading "No retained runs for this target." ]
       in
       let with_run f = Option.value_map run ~default:absent ~f in
       match pane with
       | Target ->
           [ E.plain (target_title (key target))
           ; E.plain (target.part ^ " · " ^ target.top)
           ; E.plain ("Profile: " ^ selected.profile ^ " · Through: " ^ endpoint_title selected.through)
           ]
           @ hint_row hints "t Target · p Profile · s Through · r Review"
        | Runs ->
          if List.is_empty runs then absent
          else
            let status, controls =
              if Option.is_none selected.pinned then "FOLLOW LATEST", " · p pin; j/k browse; b baseline"
              else "PINNED", " · f follow; b baseline; c compare; x continue"
            in
            run_table ~width ~height ~hint:(Some (status ^ (if hints then controls else "")))
              ~selected:(Option.map run ~f:(fun r -> r.directory))
              ~baseline:selected.baseline runs
       | Stages ->
         (match run with
          | None when List.is_empty error && Option.is_none selected.pinned ->
             let plan =
               List.map (Catalog.stages catalog target.kind) ~f:(fun stage ->
                 { Run.stage
                 ; requested = Action.Stage.compare stage.through selected.through <= 0
                 ; status = Pending
                 ; duration_ms = None
                 })
             in
              stages_table ~width ~height ~hint:(hint "Launch plan · s choose through-stage")
               ~selected:None plan ~planning:true
           | _ ->
             with_run (fun run ->
                 stages_table ~width ~height ~hint:(hint "Inspected run · j/k select · Enter details")
                  ~selected:(Option.map (selected_stage selected run) ~f:stage_key)
                   run.stages ~planning:false))
        | Clocks ->
          with_run (fun run -> clocks_rows ~width run.evidence.clocks |> scroll_rows scroll)
       | Timing ->
         with_run (fun run ->
            timing_rows ~width ~timing:run.timing ~drc:run.drc ~metrics:run.metrics
              ~evidence:run.evidence
            |> scroll_rows scroll)
       | Resources ->
         with_run (fun run ->
            resources_rows ~width ~metrics:run.metrics run.evidence.hierarchy
            |> scroll_rows scroll)
       | Artifacts ->
         with_run (fun run ->
            if List.is_empty run.artifacts then [ heading "No artifacts available." ]
             else list_rows ~height ~hint:(hint "j/k select · Enter preview")
              ~selected:(selected_artifact selected run) ~key:Fn.id ~label:E.plain run.artifacts)
       | Log ->
         with_run (fun run ->
           let log = log run in
            let status, controls =
              if scroll = 0 then "FOLLOW LOG", " · [ / ] scroll · Enter full preview"
              else "SCROLLED LOG", " · f follow · Enter full preview"
            in
            let chrome =
              if height = 1 then [] else [ heading (status ^ (if hints then controls else "")) ]
            in
            let count = Int.max 0 (height - List.length chrome) in
            let tail = Int.max 0 (List.length log - count) in
            chrome @ plain_rows (List.take (List.drop log (Int.max 0 (tail - scroll))) count)))
;;

let render ~attrs ~width ~height rows =
  List.take rows (Int.max 0 height)
  |> List.map ~f:(fun row ->
    List.map row ~f:(fun (part : E.span) -> { part with text = Artifact_view.safe part.text })
    |> E.clip ~width)
  |> E.render ~attrs
;;

module%test _ = struct
    let empty_metrics : Run.metrics =
      { lut = None; ff = None; bram = None; dsp = None
      ; wns_ns = None; tns_ns = None; whs_ns = None; ths_ns = None
      ; drc_errors = None; drc_warnings = None
      }
    ;;

    let snapshot directory stage profile lifecycle : Run.snapshot =
      { directory; action = { kind = Image; id = "fixture"; stage; catalog_digest = "fixture"
                            ; profile = None; resume = None }
      ; job = Job_id.of_string "fixture"
      ; environment = Inherit_daemon; part = "part"; top = "top"; profile; parent = None
      ; lifecycle; failure = None; stages = []; metrics = empty_metrics
      ; evidence = { clocks = []; paths = []; hierarchy = [] }; artifacts = []
      ; tool_version = None; input_digest = None; timing = Unknown; drc = Unknown
      ; validated = false; diagnostics = []
      }
    ;;

    let column row text =
      let row = E.text row in
      String.substr_index_exn row ~pattern:text |> String.prefix row |> cell_width
    ;;

    let has_span row role text =
      List.exists row ~f:(fun (part : E.span) ->
        E.Role.equal part.role role && String.equal part.text text)
    ;;

    let%test_unit "run columns stay put when selection and baseline move" =
      let a = snapshot "/r/runabc123" Implement "fast" Active in
      let b = snapshot "/r/rundef456" Rtl "profile-with-a-long-界-suffix" (Finished Complete) in
      let rows width height selected baseline =
         run_table ~width ~height ~hint:(Some "Run list") ~selected:(Some selected.Run.directory)
          ~baseline:(Some baseline.Run.directory) [ a; b ]
      in
      List.iter [ 24; 36; 56; 100 ] ~f:(fun width ->
        let _, _, first, second =
          match rows width 4 a b with
          | [ hint; header; first; second ] -> hint, header, first, second
          | _ -> assert false
        in
        let moved = rows width 4 b a in
        assert (String.is_prefix (E.text first) ~prefix:"›   ");
        assert (String.is_prefix (E.text second) ~prefix:"  B ");
        assert (has_span first Running "Active");
        assert (has_span second Passed "Complete");
        assert (column first "Active" = column second "Complete");
        assert (column second "Complete" = column (List.nth_exn moved 3) "Complete");
        assert (List.for_all moved ~f:(fun row -> cell_width (E.text row) <= width));
        if width >= 36 then (
          assert (column first "runabc123" = 4);
          assert (column second "rundef456" = 4);
          assert (String.is_substring (E.text second) ~substring:"…");
          assert (column first "fast" = column second "pro"));
        let scrolled = List.nth_exn (rows width 2 b a) 1 in
        assert (String.is_prefix (E.text scrolled) ~prefix:"›   ");
        assert (column second "Complete" = column scrolled "Complete"));
      assert (column (List.nth_exn (rows 100 4 b a) 2) "Active" <= 50);
      for width = 0 to 9 do
        let tiny = rows width 4 b a in
        assert (List.for_all tiny ~f:(fun row -> cell_width (E.text row) <= width));
        if width >= 1 then assert (String.is_prefix (E.text (List.last_exn tiny)) ~prefix:"›");
        if width >= 3 then assert (String.is_prefix (E.text (List.nth_exn tiny 2)) ~prefix:"  B")
      done
    ;;

    let%test_unit "plan and inspected stages align durations and omit unreported durations" =
      let stages : Run.stage_progress list =
        [ { stage = { id = Rtl; label = "RTL 界 RTL"; through = Rtl }
          ; status = Reused; duration_ms = Some 1250.; requested = true }
        ; { stage = { id = Synth; label = "Long name \027with controls"; through = Synth }
          ; status = Pending; duration_ms = None; requested = false }
        ]
      in
      let rows width height ~planning =
         stages_table ~width ~height ~hint:(Some "Stages")
          ~selected:(if planning then None else Some "synth") stages ~planning
      in
      let first = List.nth_exn (rows 34 4 ~planning:false) 2 in
      let second = List.nth_exn (rows 34 4 ~planning:false) 3 in
      assert (column first "Reused" = column second "Not requested");
      assert (column first "1.250s" + 6 = column second missing + 1);
      assert (has_span first Validated "Reused");
      assert (has_span second Muted missing);
      assert (String.is_prefix (E.text second) ~prefix:"› ");
      assert (not (String.contains (E.text second) '\027'));
      let plan = rows 34 4 ~planning:true in
      assert (has_span (List.nth_exn plan 2) Pending "Planned");
      assert (has_span (List.nth_exn plan 2) Muted missing);
      assert (column (List.nth_exn plan 2) "Planned" = column first "Reused");
       let narrow = rows 22 2 ~planning:false in
       assert (List.length narrow = 2);
       assert (has_span (List.nth_exn narrow 1) Muted "Not requested");
       let without_hints = stages_table ~width:34 ~height:2 ~hint:None
           ~selected:(Some "synth") stages ~planning:false in
       assert (List.length without_hints = 2);
       assert (has_span (List.hd_exn without_hints) Validated "Reused");
       assert (has_span (List.last_exn without_hints) Muted "Not requested");
      let compact = rows 25 4 ~planning:false in
      assert (has_span (List.nth_exn compact 2) Plain "1.250s");
      assert (has_span (List.nth_exn compact 3) Muted "Excluded");
      let wide = rows 100 4 ~planning:false in
      let status_col = column (List.nth_exn wide 2) "Reused" in
      assert (status_col <= 28 + 3);
      assert (column (List.nth_exn wide 3) "Not requested" = status_col);
      assert (column (List.nth_exn (rows 100 2 ~planning:false) 1) "Not requested" = status_col);
      let long = { (List.hd_exn stages) with duration_ms = Some 123456000. } in
       let rows = stages_table ~width:44 ~height:4 ~hint:(Some "Stages") ~selected:None
          [ long ] ~planning:false in
      assert (has_span (List.last_exn rows) Plain "123456.000s");
      assert (List.for_all rows ~f:(fun row -> cell_width (E.text row) <= 44))
    ;;

    let%test_unit "resource counts have aligned right edges and a labeled narrow fallback" =
      let metrics = { empty_metrics with lut = Some 1234567.; ff = Some 89012.; bram = Some 1.5 } in
      let hierarchy : Run.utilization list =
         [ { name = "unreported-parent/very-long-hierarchy-name"; lut = Some 3.; ff = None
           ; bram = Some 0.; dsp = Some 2. } ]
      in
      let wide = resources_rows ~width:37 ~metrics hierarchy in
       let totals = List.nth_exn wide 1 and child = List.nth_exn wide 2 in
       assert (List.length wide = 3);
       assert (String.is_prefix (E.text child) ~prefix:"└─ very-long");
      assert (column totals "1234567" + 7 = column child "3" + 1);
      assert (column totals "89012" + 5 = column child missing + 1);
      assert (has_span totals Plain "1.5");
      assert (String.is_substring (E.text child) ~substring:"…");
      assert (List.for_all wide ~f:(fun row -> cell_width (E.text row) <= 37));
      let mac_metrics =
        { empty_metrics with lut = Some 702.; ff = Some 1255.; bram = Some 0.; dsp = Some 0. }
      in
      let mac_hierarchy : Run.utilization list =
        [ { name = "mac_validation_harness/mac_top/tx_path/tx_payload_fifo"
          ; lut = Some 459.; ff = Some 959.; bram = Some 0.; dsp = Some 0. }
        ]
      in
      let mac = resources_rows ~width:148 ~metrics:mac_metrics mac_hierarchy in
      let totals = List.nth_exn mac 1 in
      assert (column totals "702" <= 50);
      assert (String.is_suffix (E.text totals) ~suffix:"702  1255     0    0");
      let scrolled = List.hd_exn (scroll_rows 2 mac) in
      assert (column totals "1255" + 4 = column scrolled "959" + 3);
      let narrow = resources_rows ~width:19 ~metrics hierarchy in
      assert (List.length narrow = 10);
      assert (String.equal (E.text (List.nth_exn narrow 1)) "LUT  1234567");
      assert (has_span (List.nth_exn narrow 7) Muted missing);
       assert (List.length (scroll_rows Int.max_value narrow) = 1)
     ;;

     let%test_unit "resource tree connects reported ancestors and self rows in sibling order" =
       let row name : Run.utilization = { name; lut = None; ff = None; bram = None; dsp = None } in
       let hierarchy =
         List.map
           [ "top/中block/fifo"; "top/(top)"; "other/missing/orphan"; "top"; "top/中block"
           ; "top/missing/control" ]
           ~f:row
       in
       let rows = resources_rows ~width:64 ~metrics:empty_metrics hierarchy in
       let labels = [ "└─ top"; "   ├─ (top)"; "   ├─ 中block"; "   │  └─ fifo"; "   └─ control" ] in
       let tree = List.drop rows 2 in
       assert (String.is_prefix (E.text (List.hd_exn tree)) ~prefix:"├─ orphan");
       List.iter2_exn labels (List.tl_exn tree) ~f:(fun prefix row ->
         assert (String.is_prefix (E.text row) ~prefix);
         let edge = column row missing in
         assert (edge = column (List.hd_exn tree) missing))
     ;;

     let%test_unit "clock values preserve roles, timing units, and incomplete evidence" =
       let clocks : Run.clock list =
         [ { name = "input"; period_ns = 8.; kind = Some "primary"; source = Some "clk_in"
           ; master = None; wns_ns = Some 1.5; whs_ns = Some 0.16 }
         ; { name = "derived"; period_ns = 4.; kind = Some "generated"; source = Some "pll/CLKOUT"
           ; master = Some "input"; wns_ns = Some (-0.25); whs_ns = Some 0. }
         ; { name = "old"; period_ns = 20.; kind = None; source = None; master = None
           ; wns_ns = None; whs_ns = None }
         ]
       in
       let wide = clocks_rows ~width:90 clocks in
       let first = List.nth_exn wide 1 and second = List.nth_exn wide 2 in
       assert (has_span first Passed "+1.5" && has_span first Passed "+0.16");
       assert (has_span second Failed "-0.25" && has_span second Plain "0");
       assert (has_span second Plain "Generated" && has_span second Plain "input");
       assert (column first "+1.5" + 4 = column second "-0.25" + 5);
       let compact = clocks_rows ~width:45 clocks in
       assert (has_span (List.nth_exn compact 3) Muted missing);
       assert (List.exists compact ~f:(fun row -> String.equal (E.text row) "Source pll/CLKOUT"));
       let narrow = clocks_rows ~width:16 clocks in
       assert (List.exists narrow ~f:(fun row -> String.equal (E.text row) "Freq 250 MHz"));
       assert (List.exists narrow ~f:(fun row -> has_span row Failed "-0.25 ns"));
       List.iter [ 0; 7; 16; 32; 45; 90 ] ~f:(fun width ->
         assert (List.for_all (clocks_rows ~width clocks) ~f:(fun row -> cell_width (E.text row) <= width)))
     ;;

    let%test_unit "timing roles, signs, path columns, and narrow endpoints" =
      let metrics =
        { empty_metrics with wns_ns = Some 6.059; tns_ns = Some (-13.25); whs_ns = Some (-0.) }
      in
       let path from to_ slack_ns : Run.timing_path =
         { from; to_; slack_ns; delay_type = None; from_clock = None; to_clock = None }
       in
      let evidence : Run.evidence =
        { clocks = []
        ; paths = [ path "top/long-source界/much-longer/q" "dst/d" 0.075
                  ; path "src/q" "top/long-destination界/much-longer/d" (-10.)
                  ; path "src/q" "dst/d" 0.
                  ]
        ; hierarchy = []
        }
      in
      let rows width = timing_rows ~width ~timing:Violated ~drc:Unknown ~metrics ~evidence in
      let wide = rows 44 in
      let role row role text = assert (has_span (List.nth_exn wide row) role text) in
      role 0 Failed "violated";
      role 0 Muted "unknown";
      role 1 Passed "+6.059";
      role 1 Failed "-13.25";
      role 2 Plain "0";
      role 2 Muted missing;
      role 5 Passed "+0.075 ns";
      role 6 Failed "-10 ns";
      role 7 Plain "0 ns";
      assert (column (List.nth_exn wide 5) "→" = column (List.nth_exn wide 6) "→");
      assert (List.for_all wide ~f:(fun row -> cell_width (E.text row) <= 44));
      let narrow = rows 15 in
      assert (List.exists narrow ~f:(fun row -> String.equal (E.text row) "To   dst/d"));
      assert (List.for_all narrow ~f:(fun row -> cell_width (E.text row) <= 15));
      let evidence =
        { evidence with paths =
            [ path "sys_rst_reg/C" "cnt_1_reg[24]/R" 6.059
            ; path "sys_rst_reg/C" "cnt_1_reg[25]/R" 6.083
            ]
        }
      in
      let mac =
        timing_rows ~width:148 ~timing:Passed ~drc:Passed ~metrics ~evidence
        |> scroll_rows 5
      in
      let first = List.hd_exn mac and second = List.last_exn mac in
       assert (String.is_substring (E.text first) ~substring:"sys_rst_reg/C → cnt_1_reg[24]/R");
       assert (column first "→" = column second "→");
       let evidence =
         { evidence with paths =
             [ { (path "src/q" "dst/d" 1.25) with
                 delay_type = Some Setup; from_clock = Some "primary"; to_clock = Some "primary" }
             ; { (path "dst/q" "src/d" (-0.25)) with
                 delay_type = Some Hold; from_clock = Some "derived"; to_clock = Some "primary" }
             ]
         }
       in
       let paths width = timing_rows ~width ~timing:Passed ~drc:Passed ~metrics ~evidence in
       let wide = paths 85 in
       let setup = List.nth_exn wide 5 and hold = List.last_exn wide in
       assert (has_span setup Plain "primary" && has_span setup Plain "Setup");
       assert (has_span hold Plain "derived → primary" && has_span hold Plain "Hold");
       assert (has_span hold Failed "-0.25 ns");
       let narrow = paths 24 in
       assert (List.exists narrow ~f:(fun row -> String.is_substring (E.text row) ~substring:"-0.25 ns Hold"));
       assert (List.exists narrow ~f:(fun row -> String.equal (E.text row) "To   src/d"))
     ;;
end

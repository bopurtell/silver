open! Core
open Silver_protocol

type pane =
  | Paths
  | Detail
  | Context
[@@deriving equal]

type t = Inspection_view.t

type selection =
  { run : Run_ref.t
  ; domain : string
  ; stage : string
  ; source_digest : string
  ; row_id : string
  }

type path_item =
  { row : Asic_inspection.Row.t
  ; selected : bool
  ; label : string
  }

let is_path = Inspection_view.is_timing_path

let path_items ?(presentation = Tile_presentation.defaults) (t : t) =
  Inspection_view.visible t
  |> List.map ~f:(fun row ->
    let selected =
      Option.equal String.equal t.selected (Some row.Asic_inspection.Row.id)
    in
    let endpoint key = List.Assoc.find row.fields key ~equal:String.equal in
    let endpoints =
      match endpoint "startpoint", endpoint "endpoint" with
      | Some a, Some b -> " · " ^ a ^ " → " ^ b
      | _, Some b -> " · endpoint=" ^ b
      | Some a, _ -> " · startpoint=" ^ a
      | _ -> ""
    in
    { row
    ; selected
    ; label =
        Artifact_view.safe
          (sprintf
             "%s %s %s · %s%s · %s"
             (if selected then ">" else " ")
             (Option.value_map
                row.value
                ~default:"—"
                ~f:(Presentation.decimal ~places:presentation.decimal_places))
             (Option.value row.unit_ ~default:"")
             row.status
             endpoints
             row.name)
    })
;;

let pane = function
  | "timing-paths" -> Some Paths
  | "timing-detail" -> Some Detail
  | "timing-context" -> Some Context
  | _ -> None
;;

let create ~generation ~run ~stage =
  Inspection_view.create ~scope:run ~generation ~paths_first:true ~run ~domain:"timing" ~stage ()
;;

let with_analysis t analysis =
  let stage =
    Option.value_map analysis ~default:t.Inspection_view.stage ~f:(fun a ->
      a.Asic_inspection.Analysis_target.stage)
  in
  let t = { t with Inspection_view.analysis; stage } in
  { t with operation_key = Some (Inspection_view.index_key t) }
;;

let published_detail (t : t) (snapshot : Asic.Snapshot.t) ~row_id =
  Option.bind t.index ~f:(fun index ->
    List.find snapshot.inspection_details ~f:(fun detail ->
      Run_ref.equal detail.Asic_inspection.Detail.run t.run
      && String.equal detail.domain t.domain
      && String.equal detail.stage t.stage
      && String.equal detail.source_digest index.source_digest
      && String.equal detail.row_id row_id))
;;

let top_path_ids (t : t) ~count =
  let seen = Hash_set.create (module String) in
  let rec loop remaining acc = function
    | _ when remaining <= 0 -> List.rev acc
    | [] -> List.rev acc
    | row :: rest when is_path row && not (Hash_set.mem seen row.id) ->
      Hash_set.add seen row.id;
      loop (remaining - 1) (row.id :: acc) rest
    | _ :: rest -> loop remaining acc rest
  in
  loop count [] (Inspection_view.visible t)
;;

let preload_path_ids (t : t) ~count =
  match t.selected with
  | Some id when count > 0
                 && List.exists (Inspection_view.visible t) ~f:(fun row ->
                   is_path row && String.equal row.id id) ->
    id :: (List.filter (top_path_ids t ~count) ~f:(Fn.non (String.equal id))
           |> Fn.flip List.take (count - 1))
  | _ -> top_path_ids t ~count
;;

let want_selected_detail (t : t) =
  match t.index, t.selected with
  | Some index, Some row_id when Option.is_none t.requested ->
    { t with
      requested = Some (index.source_digest, row_id)
    ; operation_key = None
    ; error = None
    ; pending_error = None
    }
  | _ -> t
;;

let detail_lines text = String.split_lines text |> List.map ~f:Artifact_view.safe |> Array.of_list

let prepare_detail (t : t) =
  let timing_detail_lines =
    Option.bind t.detail ~f:(fun detail ->
      if Option.is_some detail.error || String.is_empty detail.text
      then None
      else
        match t.timing_detail_lines with
        | Some (previous, lines)
          when phys_equal previous detail || Asic_inspection.Detail.equal previous detail ->
          Some (detail, lines)
        | _ -> Some (detail, detail_lines detail.text))
  in
  { t with timing_detail_lines }
;;

(** Attach only published evidence. No Inspect operation or demand is created here. *)
let attach_selected (t : t) snapshot =
  if Option.is_none t.requested
     && Option.exists t.selected ~f:(fun row_id ->
       Option.is_some (published_detail t snapshot ~row_id))
  then
    Inspection_view.reconcile
      { (want_selected_detail t) with operation_key = t.operation_key }
      snapshot
    |> prepare_detail
  else prepare_detail t
;;

let attach_retained (t : t) snapshot =
  let selected = t.selected in
  let t = Inspection_view.reconcile t snapshot in
  let t = if Option.is_none t.index then { t with selected } else t in
  attach_selected t snapshot
;;

let selection (t : t) =
  Option.bind t.index ~f:(fun index ->
    Option.map t.selected ~f:(fun row_id ->
      { run = t.run
      ; domain = t.domain
      ; stage = t.stage
      ; source_digest = index.source_digest
      ; row_id
      }))
;;

type line_role =
  | Selected
  | Metric
  | Metadata
  | Pending
  | Failure
  | Success
  | Source
  | Payload

let selected_row (t : t) =
  List.find (Inspection_view.visible t) ~f:(fun row ->
    Option.equal String.equal t.selected (Some row.Asic_inspection.Row.id))
;;

let row_status_role (row : Asic_inspection.Row.t) =
  if Option.exists row.value ~f:(fun value -> Float.is_finite value && Float.(value < 0.))
  then Failure
  else (
    match String.lowercase row.status with
    | "violated" | "fail" | "failed" -> Failure
    | "met" | "pass" | "passed" -> Success
    | "pending" | "unavailable" -> Pending
    | _ -> Metadata)
;;

(* Clip a single display row without expanding the hidden suffix into continuations. *)
let clip_line ?(ellipsis = false) ?(sanitize = true) ~width line =
  if width <= 0
  then ""
  else (
    let line = if sanitize then Artifact_view.safe line else line in
    let rec end_offset limit offset cells =
      if offset = String.length line
      then offset
      else (
        let decoded = Stdlib.String.get_utf_8_uchar line offset in
        let size =
          Bonsai_term.View.uchar_tty_width (Stdlib.Uchar.utf_decode_uchar decoded)
          |> Int.max 0
        in
        if size > limit - cells
        then offset
        else
          end_offset limit (offset + Stdlib.Uchar.utf_decode_length decoded) (cells + size))
    in
    let offset = end_offset width 0 0 in
    if offset = String.length line
    then line
    else if ellipsis
    then String.prefix line (end_offset (width - 1) 0 0) ^ "…"
    else String.prefix line offset)
;;

(** The compact prefix is width-bounded; complete values live in Context. Provider payload
    is deliberately outside this prefix and is never semantically styled. *)
let semantic_prefix
  ?(presentation = Tile_presentation.defaults)
  ?(now = Time_ns.now ())
  ~pane
  ~width
  (t : t)
  =
  let compress = presentation.string_compression in
  match pane with
  | Paths -> []
  | Detail ->
    (match selected_row t with
     | None -> [ Pending, "No selected path · select a loaded path in Paths" ]
     | Some row ->
       let endpoint key =
         List.Assoc.find row.fields key ~equal:String.equal |> Option.value ~default:"—"
       in
       [ Selected, "Path: " ^ row.name
       ; ( Metric
         , "Slack: "
           ^ Option.value_map
               row.value
               ~default:"unreported"
               ~f:(Presentation.decimal ~places:presentation.decimal_places)
           ^ " "
           ^ Option.value row.unit_ ~default:"(unit unreported)"
           ^ " · "
           ^ row.status
           ^ " (reported)" )
       ; ( Metadata
         , "Corner: "
           ^ Option.value row.corner ~default:"—"
           ^ " · Group: "
           ^ Option.value row.group ~default:"—" )
       ; Metadata, "Endpoints: " ^ endpoint "startpoint" ^ " → " ^ endpoint "endpoint"
       ])
    |> List.map ~f:(fun (role, line) -> role, clip_line ~ellipsis:true ~width line)
  | Context ->
    let population =
      [ t.run.id ]
      @ Option.value_map t.index ~default:[] ~f:(fun i ->
        [ i.source_digest; i.execution_sha256 ] @ List.map i.rows ~f:(fun row -> row.id))
      @ Option.value_map t.analysis ~default:[] ~f:(fun a ->
        [ a.analysis_id; a.attempt_id; a.occurrence_id; a.source_digest ])
    in
    let identity = Presentation.identifiers ~compress population in
    let path = Presentation.source_path ~compress in
    let field label value = Source, label ^ ": " ^ value in
    let observation =
      match t.index with
      | None ->
        [ ( Pending
          , if t.index_loading
            then "Loading timing index…"
             else "No loaded Timing observation" )
        ]
      | Some i ->
        [ (if i.cached_unverified
           then Pending, "CACHED UNVERIFIED"
           else Success, "Verified cached observation")
        ; (if i.truncated then Pending, "TRUNCATED index" else Success, "Complete index")
        ; field "Source digest" (identity i.source_digest)
        ; field "Execution" (path i.execution_file)
        ; field "Execution SHA256" (identity i.execution_sha256)
        ]
        @ List.map (Evidence_time_view.lines ~now i) ~f:(fun line -> Metadata, line)
         @ List.filter_map i.diagnostics ~f:(fun diagnostic ->
           if Asic_inspection.Reinspection.is_metadata diagnostic then None
           else Some (field "Diagnostic" diagnostic))
    in
    [ field "Run" (identity t.run.id)
    ; field "Domain" (t.domain ^ " · Stage: " ^ t.stage)
    ]
    @ Option.value_map t.analysis ~default:[] ~f:(fun a ->
      [ field "Captured analysis" (identity a.analysis_id)
      ; field
          "Attempt / occurrence"
          (identity a.attempt_id ^ " / " ^ identity a.occurrence_id)
      ; field "Analysis digest" (identity a.source_digest)
      ; field "Captured stage" a.stage
      ; Metadata, "Captured STA report, not a stage or signoff verdict"
      ])
    @ observation
    @
      (match selected_row t with
      | None -> [ Pending, "No selected path provenance" ]
      | Some row ->
        [ field "Row" (identity row.id)
        ; field "Path" row.name
        ; field "Producer" row.producer
        ]
        @ Option.value_map t.index ~default:[] ~f:(fun i ->
          [ Metadata, Evidence_time_view.row_line ~now i row ])
        @ [ row_status_role row, "Category / status: " ^ row.category ^ " / " ^ row.status
          ; field
              "Value"
              (Option.value_map
                 row.value
                 ~default:"unreported"
                 ~f:(Presentation.decimal ~places:presentation.decimal_places)
               ^ " "
               ^ Option.value row.unit_ ~default:"(unit unreported)")
          ; field "Corner" (Option.value row.corner ~default:"(none)")
          ; field "Group" (Option.value row.group ~default:"(none)")
          ; field "Source" (Presentation.source_metadata ~compress row.source)
          ]
        @ List.map row.fields ~f:(fun (key, value) -> field key value))
;;

let detail_body (t : t) =
  match selected_row t with
  | None -> [||]
  | Some _ ->
    (match Option.first_some t.error t.pending_error with
     | Some error -> [| "ERROR: " ^ Artifact_view.safe error |]
     | None ->
       (match t.requested, t.detail with
        | None, _ -> [| "Enter to load selected path detail (read-only)" |]
        | Some _, None ->
          [| "Pending: waiting for exact selected path detail · Enter retries" |]
        | Some _, Some detail ->
          (match detail.error with
           | Some error -> [| "ERROR: " ^ Artifact_view.safe error |]
           | None ->
             if String.is_empty detail.text
             then [| "Provider returned no detail text" |]
             else
               match t.timing_detail_lines with
               | Some (prepared, lines) when phys_equal detail prepared -> lines
               | _ -> detail_lines detail.text)))
;;

let diagram_body ~width ~row (t : t) =
  let equal_detail a b = phys_equal a b || Asic_inspection.Detail.equal a b in
  match !(t.timing_diagram_cache) with
  | Some cached
    when cached.width = width
         && (phys_equal cached.row row || Asic_inspection.Row.equal cached.row row)
         && Option.equal equal_detail cached.detail t.detail ->
    (* Reconciliation can publish equal records with new physical identities. Keep
       the latest references so the next frame does not compare the report text. *)
    if not (phys_equal cached.row row && Option.equal phys_equal cached.detail t.detail)
    then t.timing_diagram_cache := Some { cached with row; detail = t.detail };
    cached.lines, cached.largest_increment_row
  | _ ->
    let lines, largest_increment_row =
      Timing_path_diagram.render ~width ~row ~detail:t.detail
    in
    let lines = Array.of_list lines in
    t.timing_diagram_cache
    := Some { row; detail = t.detail; width; lines; largest_increment_row };
    lines, largest_increment_row
;;

let diagram_sections ~width (t : t) =
  let title = "Selected path diagram · D/Esc return" in
  match selected_row t with
  | None -> [| title; "No selected timing path" |], [||], None
  | Some row ->
    let prefix =
      match t.detail with
      | Some detail when Option.is_none detail.error -> [| title |]
      | _ -> Array.append [| title |] (detail_body t)
    in
    let body, largest_increment_row = diagram_body ~width ~row t in
    prefix, body, largest_increment_row
;;

let diagram_page ~scroll ~width ~height t =
  let prefix, body, _ = diagram_sections ~width t in
  let header = Array.length prefix in
  let length = header + Array.length body in
  let height = Int.max 0 height in
  let start = Int.clamp_exn scroll ~min:0 ~max:(Int.max 0 (length - height)) in
  List.init (Int.min height (length - start)) ~f:(fun i ->
    let offset = start + i in
    (* The renderer already sanitizes and bounds its glyph rows to [width]. *)
    if offset < header
    then Payload, clip_line ~width prefix.(offset)
    else Payload, body.(offset - header))
;;

let detail_page ?(presentation = Tile_presentation.defaults) ~scroll ~width ~height t =
  if t.Inspection_view.timing_diagram
  then diagram_page ~scroll ~width ~height t
  else (
    let prefix = semantic_prefix ~presentation ~pane:Detail ~width t |> Array.of_list in
    let body = detail_body t in
    let header = Array.length prefix in
    let length = header + Array.length body in
    let height = Int.max 0 height in
    let start = Int.clamp_exn scroll ~min:0 ~max:(Int.max 0 (length - height)) in
    let compress = presentation.string_compression in
    List.init (Int.min height (length - start)) ~f:(fun i ->
      let offset = start + i in
      if offset < header
      then prefix.(offset)
      else (
        let index = offset - header in
        let line = body.(index) in
        let line =
          if index = 0 && String.is_prefix line ~prefix:"/"
          then Presentation.source_path ~compress line
          else Presentation.report_source_header ~compress line
        in
        Payload, clip_line ~sanitize:false ~width line)))
;;

let context_page ?presentation ?now ~scroll ~width ~height t =
  let lines =
    semantic_prefix ?presentation ?now ~pane:Context ~width t
    |> List.concat_map ~f:(fun (role, line) ->
      List.map (Artifact_view.wrap ~width (Artifact_view.safe line)) ~f:(fun line ->
        role, line))
  in
  let height = Int.max 0 height in
  let start = Int.clamp_exn scroll ~min:0 ~max:(Int.max 0 (List.length lines - height)) in
  List.take (List.drop lines start) height
;;

let empty_paths_message (t : t) =
  match Option.first_some t.error t.pending_error with
  | Some error -> "ERROR: " ^ error
  | None ->
    (match t.index with
      | None when t.index_loading -> "Loading timing index…"
      | None -> "No loaded index for this run and stage"
     | Some index when List.is_empty index.rows ->
       "No timing paths reported for stage "
       ^ t.stage
       ^ Option.value_map (List.hd index.diagnostics) ~default:"" ~f:(fun reason ->
         " · " ^ reason)
     | Some index ->
       sprintf "No paths match the current filters (%d loaded)" (List.length index.rows))
;;

let rows
  ?(presentation = Tile_presentation.defaults)
  ?now
  ~pane
  ~scroll
  ~width
  ~height
  (t : t)
  =
  match pane with
  | Paths ->
    let items = path_items ~presentation t in
    let status =
      match t.index with
      | None ->
        if t.index_loading
        then "Loading timing index…"
         else "No loaded index"
      | Some index ->
        sprintf
          "%d paths · %s%s%s"
          (List.count items ~f:(fun item -> is_path item.row))
          t.stage
          (if index.cached_unverified then " · CACHED UNVERIFIED" else " · observed cache")
          (if index.truncated then " · TRUNCATED" else "")
     in
     let status =
       Option.value_map t.index ~default:status ~f:(fun index ->
         Option.value_map (Asic_inspection.Reinspection.of_diagnostics index.diagnostics)
           ~default:status ~f:(fun r -> r.label ^ " · " ^ status))
     in
     let status =
      Option.value_map
        (Option.first_some t.error t.pending_error)
        ~default:status
        ~f:(fun error -> "ERROR: " ^ error ^ " · " ^ status)
    in
    let query =
      if t.editing || t.pasting
      then
        (if t.pasting then "PASTE " else "FILTER ")
        ^ t.filter
        ^ "▏ · "
        ^ Option.value
            t.filter_notice
            ~default:"Enter/Esc finish · Ctrl-BS/Ctrl-W word · Ctrl-U clear"
      else
        sprintf
          "filter=%s · %s · corner=%s group=%s producer=%s near=%b"
          t.filter
          (match t.sort with
           | Numeric_ascending -> "value ↑"
           | Numeric_descending -> "value ↓"
           | Name -> "name")
          (Option.value t.corner ~default:"ALL")
          (Option.value t.group ~default:"ALL")
          (Option.value t.producer ~default:"ALL")
          t.near
    in
    (* The styled host path table reserves four header rows; on tiny panes both
       representations retain one actual path row. Keep keyboard paging identical. *)
    let header_height = Int.min 4 (Int.max 0 (height - 1)) in
    let viewport = Int.max 1 (height - header_height) in
    let position =
      List.findi items ~f:(fun _ item -> item.selected)
      |> Option.value_map ~default:0 ~f:fst
    in
    List.take
      (List.map
         (List.take
            [ status
            ; query
            ; "Enter detail · D diagram · / filter · s sort · c/g/p axes · v near · t \
               stage · r refresh"
            ; "Value / unit · reported status · reported endpoints / path"
            ]
            header_height)
         ~f:Artifact_view.safe
       @
       if List.is_empty items
       then [ Artifact_view.safe (empty_paths_message t) ]
       else
         List.drop items (position / viewport * viewport)
         |> Fn.flip List.take viewport
         |> List.map ~f:(fun item -> item.label))
      (Int.max 0 height)
  | Detail ->
    detail_page ~presentation ~scroll ~width ~height t |> List.map ~f:snd
  | Context ->
    context_page ~presentation ?now ~scroll ~width ~height t |> List.map ~f:snd
;;

let input
  ?(presentation = Tile_presentation.defaults)
  ~pane
  ~scroll
  ~width
  ~height
  (t : t)
  action
  =
  match pane, action with
  | _, Inspection_view.Diagram when not t.editing ->
    if t.timing_diagram
    then { t with timing_diagram = false }, 0, None
    else (
      match selected_row t with
      | Some row when is_path row ->
        if Option.exists t.detail ~f:(fun detail -> Option.is_none detail.error)
        then { t with timing_diagram = true }, 0, None
        else
          let next, operation = Inspection_view.input ~width ~height t Open in
          { (Option.value next ~default:t) with timing_diagram = true }, 0, operation
      | _ -> t, scroll, None)
  | _, Back when t.timing_diagram && not t.editing ->
    { t with timing_diagram = false }, 0, None
  | Detail, Open when t.timing_diagram && not t.editing ->
    let next, operation = Inspection_view.input ~width ~height t Open in
    { (Option.value next ~default:t) with timing_diagram = true }, 0, operation
  | Detail, Diagram_largest_increment when t.timing_diagram && not t.editing ->
    let prefix, body, largest_increment_row = diagram_sections ~width t in
    let scroll =
      match largest_increment_row with
      | Some target when height > 0 && target >= 0 && target < Array.length body ->
        let header = Array.length prefix in
        let context = Int.min 2 (height / 2) in
        let last = Int.max 0 (header + Array.length body - height) in
        Int.clamp_exn (header + target - context) ~min:0 ~max:last
      | _ -> scroll
    in
    t, scroll, None
  | _, Diagram_largest_increment -> t, scroll, None
  | _, Inspection_view.Back ->
    ( { t with
        requested = None
      ; detail = None
      ; timing_detail_lines = None
      ; timing_diagram_cache = ref None
      ; info = false
      ; generation = t.generation + 1
      ; operation_key = None
      ; error = None
      ; pending_error = None
      }
    , scroll
    , None )
  | (Detail | Context), (Inspection_view.Up | Down | Page_up | Page_down) ->
    let delta =
      match action with
      | Up -> -1
      | Down -> 1
      | Page_up -> -Int.max 1 height
      | _ -> Int.max 1 height
    in
    let length =
      if equal_pane pane Detail && t.timing_diagram
      then (
        let prefix, body, _ = diagram_sections ~width t in
        Array.length prefix + Array.length body)
      else if equal_pane pane Detail
      then
        List.length (semantic_prefix ~presentation ~pane ~width t)
        + Array.length (detail_body t)
      else List.length (rows ~presentation ~pane ~scroll:0 ~width ~height:Int.max_value t)
    in
    let last = Int.max 0 (length - height) in
    t, Int.clamp_exn (Int.min scroll last + delta) ~min:0 ~max:last, None
  | _ ->
    (* A selected detail never steals the list's navigation mode. *)
    let browsing = { t with requested = None; detail = None; info = false; scroll = 0 } in
    let next, operation = Inspection_view.input ~width ~height browsing action in
    let next = Option.value next ~default:browsing in
    let changed = not (Option.equal String.equal next.selected t.selected) in
    let next =
      if changed && Option.is_none operation
      then { next with operation_key = None; error = None; pending_error = None }
      else if Option.is_some operation
      then next
      else
        { next with
          requested = t.requested
        ; detail = t.detail
        ; operation_key = t.operation_key
        }
    in
    let next =
      if changed || Option.is_some operation
      then { next with timing_diagram = false; timing_diagram_cache = ref None }
      else next
    in
    next, scroll, operation
;;

let%test_unit "diagram row cache invalidates on exact report, row and width changes" =
  let run = Asic_snapshot_fixture.run_a in
  let row = Timing_path_diagram.test_row in
  let t = create ~generation:1 ~run ~stage:"signoff" in
  let detail : Asic_inspection.Detail.t =
    { run
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "source-digest"
    ; row_id = row.id
    ; text = Timing_path_diagram.test_text
    ; error = None
    }
  in
  let t = { t with detail = Some detail } in
  let first, marker = diagram_body ~width:80 ~row t in
  let contains lines text =
    Array.exists lines ~f:(fun line -> String.is_substring line ~substring:text)
  in
  assert (contains first "logic/Y");
  assert (Option.is_some marker);
  assert (phys_equal first (fst (diagram_body ~width:80 ~row t)));
  let equal_detail = { detail with text = String.concat [ detail.text; "" ] } in
  let republished = { t with detail = Some equal_detail } in
  let reused, reused_marker = diagram_body ~width:80 ~row republished in
  assert (phys_equal first reused && Option.equal Int.equal marker reused_marker);
  assert (
    Option.equal phys_equal
      (Option.value_exn !(t.timing_diagram_cache)).detail
      (Some equal_detail));
  (* A revised provider payload can retain the same row id and source digest. *)
  let changed_detail = { detail with text = "Retained legacy path summary" } in
  let changed = { t with detail = Some changed_detail } in
  let fallback, marker = diagram_body ~width:80 ~row changed in
  assert (Option.is_none marker);
  assert (not (phys_equal first fallback));
  assert (contains fallback "Path stages unavailable");
  let narrow, marker = diagram_body ~width:16 ~row changed in
  assert (Option.is_none marker);
  assert (not (phys_equal fallback narrow));
  assert (
    Array.for_all narrow ~f:(fun line ->
      Bonsai_term.View.width (Bonsai_term.View.text line) <= 16));
  let row = { row with fields = [ "startpoint", "other"; "endpoint", "capture" ] } in
  let updated, marker = diagram_body ~width:16 ~row changed in
  assert (Option.is_none marker);
  assert (not (phys_equal narrow updated));
  assert (contains updated "other");
  assert (phys_equal updated (fst (diagram_body ~width:16 ~row changed)))
;;

let%test_unit "jump to largest increment retains selected path and handles viewport bounds" =
  let run = Asic_snapshot_fixture.run_a in
  let row = Timing_path_diagram.test_row in
  let index : Asic_inspection.Index.t =
    { run
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "source-digest"
    ; execution_file = "/execution.json"
    ; execution_sha256 = "execution-sha"
    ; rows = [ row ]
    ; diagnostics = []
    ; truncated = false
    ; cached_unverified = false
    ; analysis = None
    ; times = Evidence_time.Index.empty
    }
  in
  let detail : Asic_inspection.Detail.t =
    { run
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = index.source_digest
    ; row_id = row.id
    ; text = Timing_path_diagram.test_text
    ; error = None
    }
  in
  let t = create ~generation:1 ~run ~stage:"signoff" in
  let t =
    { t with
      index = Some index
    ; selected = Some row.id
    ; requested = Some (index.source_digest, row.id)
    ; detail = Some detail
    ; timing_diagram = true
    }
  in
  List.iter [ 16; 80 ] ~f:(fun width ->
    let prefix, body, marker = diagram_sections ~width t in
    let target = Array.length prefix + Option.value_exn marker in
    List.iter [ 1; 4; 8; 200 ] ~f:(fun height ->
      let next, scroll, operation =
        input ~pane:Detail ~scroll:0 ~width ~height t Diagram_largest_increment
      in
      assert (phys_equal next t && Option.is_none operation);
      let last = Int.max 0 (Array.length prefix + Array.length body - height) in
      assert (scroll = Int.clamp_exn (target - Int.min 2 (height / 2)) ~min:0 ~max:last);
      assert (scroll <= target && target < scroll + height);
      let visible = rows ~pane:Detail ~scroll ~width ~height next in
      assert (
        String.equal (List.nth_exn visible (target - scroll)) body.(Option.value_exn marker))));
  let no_marker = { t with detail = Some { detail with text = "Legacy summary" } } in
  let _, scroll, operation =
    input ~pane:Detail ~scroll:2 ~width:80 ~height:3 no_marker Diagram_largest_increment
  in
  assert (scroll = 2 && Option.is_none operation);
  let _, scroll, _ =
    input ~pane:Paths ~scroll:0 ~width:80 ~height:3 t Diagram_largest_increment
  in
  assert (scroll = 0);
  let _, scroll, _ =
    input ~pane:Detail ~scroll:2 ~width:80 ~height:3 { t with timing_diagram = false }
      Diagram_largest_increment
  in
  assert (scroll = 2)
;;

let%test_unit "ten-row selected detail leads with provider text and retains full \
               provenance in Context"
  =
  let run = Asic_snapshot_fixture.run_a in
  let source =
    "{\"path\":\"/report/" ^ String.make 2048 's' ^ "\",\"row_id\":\"selected\"}"
  in
  let payload = String.make 3000 'x' in
  let row : Asic_inspection.Row.t =
    { id = "selected"
    ; name = "setup path " ^ String.make 200 'n'
    ; category = "path"
    ; producer = "sta"
    ; corner = Some "slow"
    ; group = Some "clk"
    ; value = Some (-0.125)
    ; unit_ = Some "ns"
    ; status = "violated"
    ; source
    ; fields = [ "startpoint", "in/Q"; "endpoint", "out/D"; "raw_payload", payload ]
    }
  in
  let index : Asic_inspection.Index.t =
    { run
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "source-digest"
    ; execution_file = "/execution.json"
    ; execution_sha256 = "execution-sha"
    ; rows = [ row ]
    ; diagnostics = [ "provider diagnostic" ]
    ; truncated = false
    ; cached_unverified = false
    ; analysis = None
    ; times = Evidence_time.Index.empty
    }
  in
  let snapshot = { Asic_snapshot_fixture.snapshot with inspections = [ index ] } in
  let t =
    Inspection_view.reconcile (create ~generation:1 ~run ~stage:"signoff") snapshot
  in
  let filtered = { t with filter = "nonexistent-path-filter"; cache = None } in
  let filtered_lines = rows ~pane:Paths ~scroll:0 ~width:120 ~height:10 filtered in
  assert (
    List.mem
      filtered_lines
      "No paths match the current filters (1 loaded)"
      ~equal:String.equal);
  let empty =
    { t with
      index = Some { index with rows = []; diagnostics = [ "report missing" ] }
    ; cache = None
    }
  in
  assert (
    String.equal
      (empty_paths_message empty)
      "No timing paths reported for stage signoff · report missing");
  assert (
    String.equal
      (empty_paths_message { empty with error = Some "captured source changed" })
      "ERROR: captured source changed");
  assert (
    String.is_prefix
      (empty_paths_message { empty with index = None })
      ~prefix:"No loaded index");
  let t, _, _ = input ~pane:Paths ~scroll:0 ~width:68 ~height:10 t Open in
  let pending = rows ~pane:Detail ~scroll:0 ~width:68 ~height:10 t in
  assert (List.exists pending ~f:(fun line -> String.is_prefix line ~prefix:"Pending:"));
  let detail : Asic_inspection.Detail.t =
    { run
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "source-digest"
    ; row_id = "selected"
    ; text = "ACTUAL PROVIDER DETAIL\ncell/A 0.1 ns\ncell/B 0.2 ns"
    ; error = None
    }
  in
  let t = Inspection_view.reconcile t { snapshot with inspection_details = [ detail ] } in
  let diagram, scroll, operation = input ~pane:Paths ~scroll:4 ~width:68 ~height:6 t Diagram in
  assert (diagram.timing_diagram && scroll = 0 && Option.is_none operation);
  assert (Option.equal String.equal diagram.selected t.selected);
  let diagram_rows = rows ~pane:Detail ~scroll:0 ~width:68 ~height:100 diagram in
  assert (List.exists diagram_rows ~f:(fun line -> String.is_substring line ~substring:"in/Q"));
  assert (List.exists diagram_rows ~f:(fun line -> String.is_substring line ~substring:"Path stages unavailable"));
  let cached_lines = (Option.value_exn !(diagram.timing_diagram_cache)).lines in
  let page_height = 3 in
  let diagram, scroll, operation =
    input ~pane:Detail ~scroll:0 ~width:68 ~height:page_height diagram Page_down
  in
  let last = Int.max 0 (List.length diagram_rows - page_height) in
  let expected_scroll = Int.min page_height last in
  assert (scroll = expected_scroll && scroll > 0 && Option.is_none operation);
  ignore (rows ~pane:Detail ~scroll ~width:68 ~height:page_height diagram : string list);
  assert (phys_equal cached_lines (Option.value_exn !(diagram.timing_diagram_cache)).lines);
  let _, end_scroll, _ =
    input ~pane:Detail ~scroll:last ~width:68 ~height:page_height diagram Page_down
  in
  assert (end_scroll = last);
  let returned, scroll, operation =
    input ~pane:Detail ~scroll ~width:68 ~height:6 diagram Back
  in
  assert (not returned.timing_diagram && scroll = 0 && Option.is_none operation);
  assert (Option.equal String.equal returned.selected t.selected);
  assert (Option.equal Asic_inspection.Detail.equal returned.detail t.detail);
  let visible = rows ~pane:Detail ~scroll:0 ~width:68 ~height:10 t in
  let numbered_line = "42: ab界é" ^ String.make 120 'r' ^ " tail" in
  let report = numbered_line ^ "\n43: next cell\n\n45: last cell" in
  let loaded = { t with detail = Some { detail with text = report } } in
  let detail_rows ~width = rows ~pane:Detail ~scroll:0 ~width ~height:20 loaded in
  let narrow = detail_rows ~width:7 in
  let wide = detail_rows ~width:240 in
  assert (List.length narrow = 8 && List.length wide = 8);
  assert (
    List.equal String.equal (List.drop narrow 4) [ "42: ab"; "43: nex"; ""; "45: las" ]);
  assert (
    List.equal
      String.equal
      (List.drop wide 4)
      [ numbered_line; "43: next cell"; ""; "45: last cell" ]);
  assert (String.equal (List.hd_exn wide) ("Path: " ^ row.name));
  List.iter [ 0; 1; 7; 8; 9; 240 ] ~f:(fun width ->
    List.iter (detail_rows ~width) ~f:(fun line ->
      assert (Bonsai_term.View.width (Bonsai_term.View.text line) <= width)));
  List.iter [ 7; 240 ] ~f:(fun width ->
    let step scroll action = input ~pane:Detail ~scroll ~width ~height:2 loaded action in
    let unchanged, scroll, operation = step 3 Page_down in
    assert (phys_equal loaded unchanged && scroll = 5 && Option.is_none operation);
    let _, scroll, _ = step scroll Down in
    assert (scroll = 6);
    let _, scroll, _ = step scroll Down in
    assert (scroll = 6);
    let _, scroll, _ = step scroll Up in
    assert (scroll = 5));
  assert (String.equal (Option.value_exn loaded.detail).text report);
  let report_path =
    "/retained/timing-817177-2eeaceb51e3413c008ecd50516122412/reports/sta/max.rpt"
  in
  let report_text = report_path ^ "\n42: technical/cell/path 0.125029 ns" in
  let with_report = { t with detail = Some { detail with text = report_text } } in
  let compact_report =
    rows ~pane:Detail ~scroll:0 ~width:120 ~height:20 with_report
    |> String.concat ~sep:"\n"
  in
  assert (String.is_substring compact_report ~substring:"timi…2412/max.rpt");
  assert (not (String.is_substring compact_report ~substring:report_path));
  assert (
    String.is_substring compact_report ~substring:"42: technical/cell/path 0.125029 ns");
  let full_report =
    rows
      ~presentation:{ Tile_presentation.defaults with string_compression = false }
      ~pane:Detail
      ~scroll:0
      ~width:120
      ~height:20
      with_report
    |> String.concat ~sep:"\n"
  in
  assert (String.is_substring full_report ~substring:report_path);
  assert (String.equal (Option.value_exn with_report.detail).text report_text);
  assert (String.equal (List.nth_exn visible 4) "ACTUAL PROVIDER DETAIL");
  assert (
    List.exists visible ~f:(fun line -> String.is_substring line ~substring:"-0.125 ns"));
  assert (
    List.exists visible ~f:(fun line ->
      String.is_substring line ~substring:"in/Q → out/D"));
  assert (
    not
      (List.exists visible ~f:(fun line ->
         String.is_substring line ~substring:"Source:"
         || String.is_substring line ~substring:"raw_payload")));
  let context =
    rows
      ~presentation:{ Tile_presentation.defaults with string_compression = false }
      ~pane:Context
      ~scroll:0
      ~width:68
      ~height:Int.max_value
      t
    |> String.concat ~sep:""
  in
  List.iter
    [ source; payload; "source-digest"; "execution-sha"; row.name; "provider diagnostic" ]
    ~f:(fun value -> assert (String.is_substring context ~substring:value));
  let failed =
    Inspection_view.reconcile
      t
      { snapshot with
        inspection_details = [ { detail with error = Some "detail unavailable" } ]
      }
  in
  assert (
    List.mem
      (rows ~pane:Detail ~scroll:0 ~width:68 ~height:10 failed)
      "ERROR: detail unavailable"
      ~equal:String.equal)
;;

let%test_unit "retained attachment preserves intent until index and attaches only exact \
               detail"
  =
  let run = Asic_snapshot_fixture.run_a in
  let row : Asic_inspection.Row.t =
    { id = "saved-row"
    ; name = "endpoint/Q"
    ; category = "path"
    ; producer = "sta"
    ; corner = None
    ; group = None
    ; value = Some (-1.)
    ; unit_ = Some "ns"
    ; status = "violated"
    ; source = "source"
    ; fields = []
    }
  in
  let index : Asic_inspection.Index.t =
    { run
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "digest"
    ; execution_file = "/execution"
    ; execution_sha256 = "sha"
    ; rows = [ row ]
    ; diagnostics = []
    ; truncated = false
    ; cached_unverified = true
    ; analysis = None
    ; times = Evidence_time.Index.empty
    }
  in
  let detail : Asic_inspection.Detail.t =
    { run
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "digest"
    ; row_id = row.id
    ; text = "retained detail"
    ; error = None
    }
  in
  let view =
    { (create ~generation:0 ~run ~stage:"signoff") with selected = Some row.id }
  in
  let pending = attach_retained view Asic_snapshot_fixture.snapshot in
  assert (Option.equal String.equal pending.selected (Some row.id));
  let snapshot =
    { Asic_snapshot_fixture.snapshot with
      inspections = [ index ]
    ; inspection_details = [ { detail with run = Asic_snapshot_fixture.run_b } ]
    }
  in
  let attached = attach_retained pending snapshot in
  assert (Option.is_some attached.index && Option.is_none attached.detail);
  let attached =
    attach_retained attached { snapshot with inspection_details = [ detail ] }
  in
  assert (String.equal (Option.value_exn attached.detail).text "retained detail");
  assert (Option.value_exn attached.index).cached_unverified;
  assert (Option.equal String.equal attached.operation_key view.operation_key);
  let replaced =
    attach_retained
      attached
      { snapshot with
        inspections = [ { index with source_digest = "replacement" } ]
      ; inspection_details = [ detail ]
      }
  in
  assert (Option.is_none replaced.detail)
;;

let%test_unit "Timing investigation layout fits 120x40 without a default vertical \
               checklist"
  =
  let module P = Silver_workspaces in
  let definition = P.Timing.definition in
  let kinds = List.map definition.tiles ~f:(fun tile -> tile.P.Common.kind) in
  assert (not (List.mem kinds "stage-checklist" ~equal:String.equal));
  match P.Layout.compute definition ~width:120 ~height:38 ~kinds with
  | Compact -> assert false
  | Grid cells ->
    let geometry kind =
      List.nth_exn
        cells
        (List.findi_exn kinds ~f:(fun _ value -> String.equal value kind) |> fst)
    in
    let nav = geometry "workspace-tabs"
    and session = geometry "live-status"
    and selector = geometry "run-selector"
    and paths = geometry "timing-paths"
    and detail = geometry "timing-detail"
    and context = geometry "timing-context" in
    assert (nav.height = 1);
    assert (session.y = selector.y && session.width = 40 && selector.width = 80);
    assert (paths.y >= session.y + session.height);
    assert (paths.width = 60 && detail.width = 60);
    assert (
      detail.x = context.x && detail.y = paths.y && context.y >= detail.y + detail.height);
    assert (detail.height >= 10 && context.height >= 8);
    List.iter cells ~f:(fun cell ->
      assert (cell.x + cell.width <= 120 && cell.y + cell.height <= 38))
;;

let%test_unit "Timing weighted layout remains bounded at narrow and roomy sizes" =
  let module P = Silver_workspaces in
  let definition = P.Timing.definition in
  let kinds = List.map definition.tiles ~f:(fun tile -> tile.P.Common.kind) in
  List.iter [ 30; 60; 79; 80; 96; 120; 180 ] ~f:(fun width ->
    match P.Layout.compute definition ~width ~height:38 ~kinds with
    | Compact -> ()
    | Grid cells ->
      List.iter cells ~f:(fun cell ->
        assert (cell.x >= 0 && cell.y >= 0 && cell.width > 0 && cell.height > 0);
        assert (cell.x + cell.width <= width && cell.y + cell.height <= 38));
      List.iteri cells ~f:(fun i a ->
        List.iter
          (List.drop cells (i + 1))
          ~f:(fun b ->
            assert (
              a.x + a.width <= b.x
              || b.x + b.width <= a.x
              || a.y + a.height <= b.y
              || b.y + b.height <= a.y))))
;;

let%test_unit "cooperating panes select actual paths; browsing is local and details exact"
  =
  let run = Asic_snapshot_fixture.run_a in
  let row id value : Asic_inspection.Row.t =
    { id
    ; category = "path"
    ; producer = "sta"
    ; corner = Some "slow"
    ; group = Some "clk"
    ; name = id
    ; value = Some value
    ; unit_ = Some "ns"
    ; status = "violated"
    ; source = "/report"
    ; fields = [ "endpoint", id ^ "/Q" ]
    }
  in
  let index : Asic_inspection.Index.t =
    { run
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "digest"
    ; execution_file = "/execution"
    ; execution_sha256 = "sha"
    ; rows = [ row "a" (-1.); row "b" 0. ]
    ; diagnostics = []
    ; truncated = false
    ; cached_unverified = false
    ; analysis = None
    ; times = Evidence_time.Index.empty
    }
  in
  let snapshot = { Asic_snapshot_fixture.snapshot with inspections = [ index ] } in
  let original =
    Inspection_view.reconcile (create ~generation:1 ~run ~stage:"signoff") snapshot
  in
  let precise_index =
    { index with
      rows =
        [ row "higher" 0.125029
        ; row "lower" 0.125021
        ; row "tiny-negative" (-0.000029)
        ; row "zero" 0.
        ]
    }
  in
  let precise =
    Inspection_view.reconcile
      (create ~generation:1 ~run ~stage:"signoff")
      { snapshot with inspections = [ precise_index ] }
  in
  let items = path_items precise in
  [%test_result: string list]
    (List.map items ~f:(fun item -> item.row.id))
    ~expect:[ "tiny-negative"; "zero"; "lower"; "higher" ];
  assert (String.is_substring (List.hd_exn items).label ~substring:"-0.000");
  List.iter (List.drop items 2) ~f:(fun item ->
    assert (String.is_substring item.label ~substring:"0.125"));
  assert (Option.equal Float.equal (List.last_exn items).row.value (Some 0.125029));
  let full_precision =
    path_items
      ~presentation:{ Tile_presentation.defaults with decimal_places = 9 }
      precise
  in
  assert (
    String.is_substring (List.last_exn full_precision).label ~substring:"0.125029000");
  assert (Asic_inspection.Index.equal (Option.value_exn precise.index) precise_index);
  let moved, _, op = input ~pane:Paths ~scroll:0 ~width:60 ~height:12 original Down in
  assert (Option.is_none op);
  assert (String.equal (Option.value_exn (selection moved)).row_id "b");
  assert (String.equal (Option.value_exn (selection original)).row_id "a");
  assert (
    List.exists (rows ~pane:Detail ~scroll:0 ~width:80 ~height:30 moved) ~f:(fun line ->
      String.is_substring line ~substring:"b/Q"));
  let opened, _, operation =
    input ~pane:Paths ~scroll:0 ~width:60 ~height:12 moved Open
  in
  let opened = { opened with workspace_epoch = Some "workspace-A:selection-epoch" } in
  let ticket = Inspection_view.capture opened (Option.value_exn operation) in
  (match operation with
   | Some (Inspect_detail { row_id; source_digest; _ }) ->
     assert (String.equal row_id "b" && String.equal source_digest "digest")
   | _ -> assert false);
  let moved, _, op = input ~pane:Paths ~scroll:0 ~width:60 ~height:12 opened Up in
  assert (Option.is_none op && Option.is_none moved.requested);
  assert (Option.is_none moved.operation_key && Option.is_none moved.pending_error);
  assert (
    Option.is_none (Inspection_view.apply_response moved ticket (Error "late")).error);
  let independent, scroll, op =
    input ~pane:Detail ~scroll:0 ~width:60 ~height:3 opened Down
  in
  assert (scroll = 1 && Option.is_none op);
  assert (Option.equal String.equal independent.selected opened.selected);
  assert (
    Option.is_none
      (Inspection_view.apply_response
         { opened with workspace_epoch = Some "workspace-B:selection-epoch" }
         ticket
         (Error "moved tile receipt"))
        .error);
  let closed, _, operation =
    input ~pane:Detail ~scroll:4 ~width:60 ~height:3 opened Back
  in
  assert (Option.is_none operation && Option.is_none closed.requested);
  assert (Option.is_some closed.index);
  let detail : Asic_inspection.Detail.t =
    { run
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = "digest"
    ; row_id = "b"
    ; text = "cached selected detail"
    ; error = None
    }
  in
  let late =
    Inspection_view.reconcile closed { snapshot with inspection_details = [ detail ] }
  in
  assert (Option.is_none late.detail);
  assert (
    Option.is_none
      (Inspection_view.apply_response late ticket (Error "closed reader receipt")).error);
  let changed_row = { (List.last_exn index.rows) with source = "/replacement-report" } in
  let replaced =
    Inspection_view.reconcile
      opened
      { snapshot with
        inspections = [ { index with rows = [ List.hd_exn index.rows; changed_row ] } ]
      ; inspection_details = [ detail ]
      }
  in
  assert (Option.is_none replaced.requested && Option.is_none replaced.detail);
  assert (
    Option.is_none
      (Inspection_view.apply_response replaced ticket (Error "old same-id row receipt"))
        .error);
  let loaded =
    Inspection_view.reconcile
      opened
      { snapshot with
        inspection_details =
          [ { detail with
              text = String.concat ~sep:"\n" (List.init 100 ~f:(fun i -> Int.to_string i))
            }
          ]
      }
  in
  let bottom, scroll =
    List.fold (List.init 1000 ~f:Fn.id) ~init:(loaded, 0) ~f:(fun (t, scroll) _ ->
      let t, scroll, operation = input ~pane:Detail ~scroll ~width:60 ~height:3 t Down in
      assert (Option.is_none operation);
      t, scroll)
  in
  let _, up, _ = input ~pane:Detail ~scroll ~width:60 ~height:3 bottom Up in
  assert (up = scroll - 1);
  assert (Option.equal String.equal bottom.selected opened.selected);
  let refreshing, _, operation =
    input ~pane:Paths ~scroll:0 ~width:60 ~height:12 opened Refresh
  in
  let refresh_ticket = Inspection_view.capture refreshing (Option.value_exn operation) in
  let stale =
    Inspection_view.reconcile
      opened
      { snapshot with inspections = [ { index with source_digest = "new" } ] }
  in
  assert (Option.is_none stale.detail && Option.is_none stale.requested);
  assert (
    Option.is_none
      (Inspection_view.apply_response stale ticket (Error "old digest")).error);
  let refreshed =
    Inspection_view.reconcile
      refreshing
      { snapshot with inspections = [ { index with source_digest = "new" } ] }
  in
  assert (
    Option.is_none
      (Inspection_view.apply_response
         refreshed
         refresh_ticket
         (Error "old index receipt"))
        .error)
;;

let%test_unit "evidence times keep their meanings through refresh, cache and \
               carry-forward"
  =
  let now = Time_ns.of_string_with_utc_offset "2026-10-19 15:30:00Z" in
  let ago minutes =
    Timestamp.of_time_ns (Time_ns.sub now (Time_ns.Span.of_min minutes))
  in
  let row id producer : Asic_inspection.Row.t =
    { id
    ; category = "path"
    ; producer
    ; corner = Some "slow"
    ; group = Some "clk"
    ; name = id
    ; value = Some 0.25
    ; unit_ = Some "ns"
    ; status = "met"
    ; source = "{}"
    ; fields = []
    }
  in
  let routed = "OpenROAD.DetailedRouting@9-route"
  and sta = "OpenROAD.STAPostPNR@11-sta" in
  let index : Asic_inspection.Index.t =
    { run = Asic_snapshot_fixture.run_a
    ; execution_file = "/exact/execution.json"
    ; execution_sha256 = String.make 64 'a'
    ; domain = "timing"
    ; stage = "signoff"
    ; source_digest = String.make 64 'b'
    ; rows = [ row "carried" routed; row "fresh" sta ]
    ; diagnostics = []
    ; truncated = false
    ; cached_unverified = false
    ; analysis = None
    ; times =
        Evidence_time.Index.with_validated
          { production = [ routed, Supplied { at = ago (60. *. 50.) } ]
          ; observations = []
          }
          ~at:(ago 90.)
    }
  in
  let snapshot index = { Asic_snapshot_fixture.snapshot with inspections = [ index ] } in
  let view =
    Inspection_view.reconcile
      (create ~generation:1 ~run:Asic_snapshot_fixture.run_a ~stage:"signoff")
      (snapshot index)
  in
  let has lines substring = List.exists lines ~f:(String.is_substring ~substring) in
  let header view = Inspection_view.rows ~now ~width:200 ~height:10 view in
  assert (has (header view) "produced 1/2 producers known · validated 1h 30m ago");
  (* #1: refreshing unchanged bytes moves only the labelled validation time. *)
  let refreshed =
    { index with times = Evidence_time.Index.with_validated index.times ~at:(ago 1.) }
  in
  let after = Inspection_view.reconcile view (snapshot refreshed) in
  assert (after.generation = view.generation);
  assert (has (header after) "validated 1m ago");
  let context view = rows ~now ~pane:Context ~scroll:0 ~width:400 ~height:100 view in
  let production lines = List.filter lines ~f:(String.is_prefix ~prefix:"Produced (") in
  assert (List.equal String.equal (production (context view)) (production (context after)));
  assert (has (context after) "Validated by Workbench: 2026-10-19 15:29 UTC (1m ago)");
  assert (has (context view) "Validated by Workbench: 2026-10-19 14:00 UTC (1h 30m ago)");
  (* #2: the producer without a supplied time stays unknown, whatever else is known. *)
  let selected id view = { view with Inspection_view.selected = Some id } in
  assert (has (context (selected "fresh" after)) ("Produced: unknown · by " ^ sta));
  (* #3: the carried-forward row keeps its own producer's time and age. *)
  assert (
    has
      (context (selected "carried" after))
      ("Produced: 2026-10-17 13:30 UTC (2d ago) · by " ^ routed));
  (* #4: a future value is flagged, with its zone, never as a negative age. *)
  let future =
    { refreshed with
      times =
        { refreshed.times with production = [ routed, Supplied { at = ago (-15.) } ] }
    }
  in
  let future_view = Inspection_view.reconcile after (snapshot future) in
  assert (
    has
      (context (selected "carried" future_view))
      "Produced: 2026-10-19 15:45 UTC (FUTURE +15m: clock skew?)");
  assert (not (has (context (selected "carried" future_view)) "-15"));
  (* #5: cached-unverified status is shown independently of a recent timestamp. *)
  let cached =
    Inspection_view.reconcile after (snapshot { refreshed with cached_unverified = true })
  in
  assert (has (header cached) "CACHED UNVERIFIED");
  assert (has (header cached) "validated 1m ago");
  assert (has (context cached) "CACHED UNVERIFIED");
  (* The memoized detail page is rebuilt when only the times change. *)
  let detail view =
    let view =
      Inspection_view.clamp ~now { view with info = true } ~width:200 ~height:40
    in
    Array.to_list (Option.value_exn view.detail_cache).lines
  in
  let before =
    Inspection_view.clamp ~now { view with info = true } ~width:200 ~height:40
  in
  let rebased = Inspection_view.reconcile before (snapshot refreshed) in
  assert (has (detail rebased) "(1m ago)");
  assert (has (detail view) "(1h 30m ago)");
  (* The clock alone must invalidate memoized ages, even with identical metadata. *)
  let memoized =
    Inspection_view.clamp ~now { after with info = true } ~width:200 ~height:40
  in
  let later = Time_ns.add now (Time_ns.Span.of_min 1.) in
  let advanced = Inspection_view.clamp ~now:later memoized ~width:200 ~height:40 in
  assert (has (Array.to_list (Option.value_exn advanced.detail_cache).lines) "(2m ago)");
  assert (phys_equal advanced.index memoized.index);
  assert (
    has
      (rows ~now:later ~pane:Context ~scroll:0 ~width:400 ~height:100 after)
       "2026-10-19 15:29 UTC (2m ago)")
;;

let%test_unit "explicit reinspection hydrates original-target Timing view and visibly preserves historical unknown" =
  let module W = Asic_inspection in
  let run = Asic_snapshot_fixture.run_a in
  let original : W.Analysis_target.t =
    {attempt_id=run.id;occurrence_id=run.id^"/implementation.timing";
     analysis_id=run.id^"/post-pnr-sta";source_digest=String.make 64 'a';
     execution_sha256=String.make 64 'b';stage="timing";execution_file=Some "/run/execution.json.timing-source"} in
  let recomputed = {original with source_digest=String.make 64 'c'} in
  let label = "Reinspection recomputed completed/fail; original unavailable/unknown unchanged" in
  let metadata : W.Reinspection.t =
    {original;recomputed;observation_path="/run/execution.json.timing-source.timing-analysis.json";
     observation_sha256=String.make 64 'd';lineage_digest=String.make 64 'e';label} in
  let index : W.Index.t =
    {run;execution_file="/run/execution.json";execution_sha256=String.make 64 'f';
     domain="timing";stage="timing";source_digest=String.make 64 '1';
     rows=List.init 193 ~f:(fun i : W.Row.t ->
       {id=Int.to_string i;category="timing_path";producer="STA";
        corner=Some "nom_slow_1p08V_125C";group=Some "clk";name="actual retained path";
        value=Some (-3.099803);unit_=Some "ns";status="violated";source="{}";fields=[]});
     diagnostics=[label;W.Reinspection.encode metadata];truncated=true;cached_unverified=false;
     analysis=Some recomputed;times=Evidence_time.Index.empty} in
  let initial = Inspection_view.create ~analysis:original ~run ~domain:"timing" ~stage:"timing" () in
  let view = Inspection_view.reconcile initial {Asic_snapshot_fixture.snapshot with inspections=[index]} in
  assert (List.length (path_items view)=193);
  assert (Option.equal W.Analysis_target.equal view.analysis (Some recomputed));
  let lines = rows ~pane:Paths ~scroll:0 ~width:200 ~height:20 view in
  assert (List.exists lines ~f:(fun s -> String.is_substring s ~substring:"completed/fail"));
  assert (List.exists lines ~f:(fun s -> String.is_substring s ~substring:"unavailable/unknown unchanged"));
  assert (not (List.exists lines ~f:W.Reinspection.is_metadata));
  match Inspection_view.detail_operation view ~source_digest:index.source_digest ~row_id:"0" with
  | Inspect_analysis_detail {target;source_digest;_} ->
    assert (W.Analysis_target.equal target recomputed);
    assert (String.equal source_digest index.source_digest)
  | _ -> assert false
;;

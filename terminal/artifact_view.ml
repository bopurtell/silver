open! Core
open Silver_protocol

(** Bounded, tile-local presentation. Only typed daemon pages are accepted; paths are
    metadata, never terminal-host filenames. *)
let limit = 4096

let catalog_limit = 32

type reading =
  { artifact : Asic_artifact.Reference.t
  ; offset : int
  ; previous : int list
  ; page : Asic_artifact.Page.t option
  }

type t =
  { run : Run_ref.t
  ; scope : Run_ref.t option
  ; catalog : Asic_artifact.Reference.t list
  ; selected : int
  ; reading : reading option
  ; error : string option
  ; scroll : int
  ; generation : int
  ; acknowledged : bool
  ; transport_error : string option
  ; viewer_configured : bool
  ; binary_viewer_configured : bool
  ; external_notice : string option
  }

let create
  ?scope
  ?(generation = 0)
  ?(viewer_configured = false)
  ?(binary_viewer_configured = false)
  run
  =
  { run
  ; scope
  ; catalog = []
  ; selected = 0
  ; reading = None
  ; error = None
  ; scroll = 0
  ; generation
  ; acknowledged = false
  ; transport_error = None
  ; viewer_configured
  ; binary_viewer_configured
  ; external_notice = None
  }
;;

let reconcile_scope t ~scope =
  if Option.equal Run_ref.equal t.scope scope then Some t else None
;;

let same_reference (a : Asic_artifact.Reference.t) (b : Asic_artifact.Reference.t) =
  Run_ref.equal a.run b.run
  && String.equal a.id b.id
  && String.equal a.terminal_attempt b.terminal_attempt
  && String.equal a.sha256 b.sha256
;;

let matches (r : reading) (p : Asic_artifact.Page.t) =
  Run_ref.equal r.artifact.run p.run
  && String.equal r.artifact.id p.artifact_id
  && String.equal r.artifact.terminal_attempt p.terminal_attempt
  && String.equal r.artifact.sha256 p.sha256
  && r.offset = p.offset
  && p.limit = limit
;;

type request_identity =
  | Catalog of Run_ref.t
  | Page of Asic_artifact.Reference.t * int * int

type ticket =
  { instance_id : V1.Daemon_instance_id.t
  ; project : Project_id.t
  ; generation : int
  ; identity : request_identity
  }

let capture t ~instance_id ~project (operation : Asic.Operation.t) =
  let identity =
    match operation, t.reading with
    | List_artifacts run, None when Run_ref.equal run t.run -> Some (Catalog run)
    | Read_artifact { run; artifact_id; offset; limit = requested_limit }, Some r
      when Run_ref.equal run t.run
           && String.equal artifact_id r.artifact.id
           && offset = r.offset
           && requested_limit = limit -> Some (Page (r.artifact, offset, requested_limit))
    | _ -> None
  in
  Option.map identity ~f:(fun identity ->
    { instance_id; project; generation = t.generation; identity })
;;

let apply_response (t : t) (ticket : ticket) ~instance_id ~project response =
  let exact =
    V1.Daemon_instance_id.equal ticket.instance_id instance_id
    && Project_id.equal ticket.project project
    && t.generation = ticket.generation
    &&
    match ticket.identity, t.reading with
    | Catalog run, None -> Run_ref.equal run t.run
    | Page (artifact, offset, requested_limit), Some r ->
      Run_ref.equal artifact.run t.run
      && same_reference artifact r.artifact
      && offset = r.offset
      && requested_limit = limit
    | _ -> false
  in
  if not exact
  then t
  else (
    match response with
    | Ok () -> { t with acknowledged = true }
    | Error error ->
      { t with acknowledged = true; transport_error = Some error; error = Some error })
;;

let reconcile t (snapshot : Asic.Snapshot.t) =
  let catalog =
    List.filter snapshot.artifacts ~f:(fun a -> Run_ref.equal t.run a.run)
    |> Fn.flip List.take catalog_limit
  in
  let t =
    { t with
      catalog
    ; selected = Int.min t.selected (Int.max 0 (List.length catalog - 1))
    }
  in
  let operation =
    match t.reading with
    | None -> Asic.Operation.List_artifacts t.run
    | Some r ->
      Read_artifact { run = t.run; artifact_id = r.artifact.id; offset = r.offset; limit }
  in
  let watched = Plain_rpc.keys operation snapshot in
  let error =
    if not t.acknowledged
    then t.transport_error
    else
      Option.first_some
        t.transport_error
        (watched
         |> List.find_map ~f:(fun key ->
           List.find snapshot.operations ~f:(fun op -> String.equal op.key key)
           |> Option.bind ~f:(fun op ->
             Option.first_some
               op.error
               (if List.mem [ "failed"; "detached" ] op.state ~equal:String.equal
                then Some (key ^ ": " ^ op.state)
                else None))))
  in
  match error with
  | Some error -> { t with error = Some error }
  | None ->
    (match t.reading with
     | None -> t
     | Some r ->
       if not (List.exists catalog ~f:(same_reference r.artifact))
       then
         { t with
           error = Some "Artifact missing or attempt/hash changed; return to catalog"
         }
       else (
         match List.find snapshot.artifact_pages ~f:(matches r) with
         | None ->
           if Option.is_none r.page
              && t.acknowledged
              && List.exists snapshot.operations ~f:(fun op ->
                List.mem watched op.key ~equal:String.equal
                && String.equal op.state "completed")
           then { t with error = Some "Page expired; read again (Enter)" }
           else t
         | Some page when Option.is_some page.error && not t.acknowledged -> t
         | Some page ->
           if String.length page.text > limit
              || page.next_offset < page.offset
              || ((not page.eof)
                  && page.next_offset = page.offset
                  && Option.is_none page.error)
           then { t with error = Some "Invalid or oversized artifact page" }
           else { t with reading = Some { r with page = Some page }; error = page.error }))
;;

let request r =
  Asic.Operation.Read_artifact
    { run = r.artifact.run; artifact_id = r.artifact.id; offset = r.offset; limit }
;;

let issue (t : t) reading =
  { t with
    reading = Some reading
  ; generation = t.generation + 1
  ; acknowledged = false
  ; transport_error = None
  ; error = None
  ; scroll = 0
  }
;;

(* Escape/control bytes from untrusted report text must never become terminal controls. *)
let safe text =
  let buffer = Buffer.create (String.length text) in
  let rec loop offset =
    if offset < String.length text
    then (
      let decoded = Stdlib.String.get_utf_8_uchar text offset in
      let length = Stdlib.Uchar.utf_decode_length decoded in
      let scalar = Stdlib.Uchar.to_int (Stdlib.Uchar.utf_decode_uchar decoded) in
      if (not (Stdlib.Uchar.utf_decode_is_valid decoded))
         || (scalar < 32 && scalar <> 9)
         || (scalar >= 127 && scalar < 160)
      then Buffer.add_char buffer '?'
      else if scalar = 9
      then Buffer.add_string buffer "    "
      else Buffer.add_substring buffer text ~pos:offset ~len:length;
      loop (offset + length))
  in
  loop 0;
  Buffer.contents buffer
;;

let wrap ~width text =
  let width = Int.max 1 width in
  let rec loop start offset cells output =
    if offset >= String.length text
    then List.rev (String.sub text ~pos:start ~len:(offset - start) :: output)
    else (
      let decoded = Stdlib.String.get_utf_8_uchar text offset in
      let length = Stdlib.Uchar.utf_decode_length decoded in
      let cell_width =
        Bonsai_term.View.uchar_tty_width (Stdlib.Uchar.utf_decode_uchar decoded)
        |> Int.max 0
      in
      if cells + cell_width > width && offset > start
      then
        loop offset offset 0 (String.sub text ~pos:start ~len:(offset - start) :: output)
      else loop start (offset + length) (cells + cell_width) output)
  in
  loop 0 0 0 []
;;

(* A framed pane of a full-area artifact inspector. Framing follows the workspace tile
   rule ([Panel.framed]); without a border the pane title takes the first content row. *)
module Pane = struct
  type t =
    { x : int
    ; y : int
    ; width : int
    ; height : int
    ; geometry : Panel.geometry
    }

  let create ~framed ~x ~y ~width ~height ~horizontal_padding =
    let width = Int.max 0 width
    and height = Int.max 0 height in
    { x
    ; y
    ; width
    ; height
    ; geometry =
        Panel.geometry ~framed ~width ~height ~horizontal_padding ~vertical_padding:0
    }
  ;;

  let title_rows t = if t.geometry.border > 0 then 0 else 1
  let rows t = Int.max 0 (t.geometry.content_height - title_rows t)

  (* A text pane spends one row on its status line. *)
  let text_width t = Int.max 1 t.geometry.content_width
  let text_rows t = Int.max 0 (rows t - 1)
end

module Path_text = struct
  (* Wrapped rows for one width, with each row's logical line and byte offset in it so
     per-line syntax spans can be mapped onto rows. *)
  type wrapped =
    { width : int
    ; lines : string array
    ; rows : string array
    ; row_line : int array
    ; row_offset : int array
    }

  (* A compact JSON file is shown re-indented ([Json_format]) unless toggled to raw;
     either way rows, search, scrolling and highlighting use the displayed lines. *)
  type format_state =
    | Formatted of Json_format.outcome
    | Raw (* a formatted layout exists but the raw text is shown *)
  [@@deriving sexp_of, equal]

  type t =
    { raw : string array Lazy.t
    ; formatted : string array option Lazy.t
    ; outcome : Json_format.outcome option Lazy.t
    ; mutable show_formatted : bool
    ; mutable wrapped : wrapped option
    ; mutable scroll : int
    ; mutable highlight : (string array * Syntax_highlight.Document.t) option
    }

  let split content = String.split_lines content |> List.map ~f:safe |> Array.of_list

  let create ?name content =
    let reformatted =
      lazy
        (match Option.bind name ~f:Syntax_highlight.Language.of_name with
         | Some Json -> Json_format.reformat content
         | _ -> None)
    in
    { raw = lazy (split content)
    ; formatted = lazy (Option.map (Lazy.force reformatted) ~f:(fun (text, _) -> split text))
    ; outcome = lazy (Option.map (Lazy.force reformatted) ~f:snd)
    ; show_formatted = true
    ; wrapped = None
    ; scroll = 0
    ; highlight = None
    }
  ;;

  let lines t =
    match t.show_formatted, Lazy.force t.formatted with
    | true, Some lines -> lines
    | _ -> Lazy.force t.raw
  ;;

  let state t =
    Option.map (Lazy.force t.outcome) ~f:(fun outcome ->
      if t.show_formatted then Formatted outcome else Raw)
  ;;

  (* Switch between the formatted and raw layouts, from the top. False when the text has
     no formatted layout. *)
  let toggle_format t =
    match Lazy.force t.formatted with
    | None -> false
    | Some _ ->
      t.show_formatted <- not t.show_formatted;
      t.wrapped <- None;
      t.scroll <- 0;
      true
  ;;

  type viewport =
    { rows : string array
    ; visible : int
    ; maximum : int
    ; scroll : int
    }

  (* Every viewport of one wrapping shares its [rows] array, so the array identifies the
     text and wrapping that a viewport shows (as [Bundle.match_index] relies on). The
     association is kept out of [viewport] so callers can still build plain viewports
     for text that has no origin; ephemerons keep it from retaining discarded texts. *)
  let origins : (string array, t * wrapped) Stdlib.Ephemeron.K1.Bucket.t =
    Stdlib.Ephemeron.K1.Bucket.make ()
  ;;

  let remember t (wrapped : wrapped) =
    (* Every empty array is the same atom; an empty text has nothing to style. *)
    if not (Array.is_empty wrapped.rows)
    then Stdlib.Ephemeron.K1.Bucket.add origins wrapped.rows (t, wrapped)
  ;;

  let origin (viewport : viewport) = Stdlib.Ephemeron.K1.Bucket.find origins viewport.rows

  let wrap_lines lines ~width =
    let rows = ref []
    and row_line = ref []
    and row_offset = ref [] in
    Array.iteri lines ~f:(fun index line ->
      List.fold (wrap ~width line) ~init:0 ~f:(fun offset row ->
        rows := row :: !rows;
        row_line := index :: !row_line;
        row_offset := offset :: !row_offset;
        offset + String.length row)
      |> (ignore : int -> unit));
    let array list = Array.of_list (List.rev list) in
    { width; lines; rows = array !rows; row_line = array !row_line; row_offset = array !row_offset }
  ;;

  (* [width] and [height] are the text cells and rows the pane paints; [Pane] computes
     them so rendering, scrolling and paging share one geometry. *)
  let viewport t ~width ~height =
    let width = Int.max 1 width in
    let wrapped =
      match t.wrapped with
      | Some wrapped when wrapped.width = width -> wrapped
      | _ ->
        let wrapped = wrap_lines (lines t) ~width in
        t.wrapped <- Some wrapped;
        remember t wrapped;
        wrapped
    in
    let rows = wrapped.rows in
    let visible = Int.max 0 height in
    let maximum = Int.max 0 (Array.length rows - Int.max 1 visible) in
    t.scroll <- Int.clamp_exn t.scroll ~min:0 ~max:maximum;
    { rows; visible; maximum; scroll = t.scroll }
  ;;

  let set_scroll (t : t) viewport offset =
    t.scroll <- Int.clamp_exn offset ~min:0 ~max:viewport.maximum
  ;;

  let visible_rows viewport =
    let count =
      Int.min viewport.visible (Array.length viewport.rows - viewport.scroll)
    in
    List.init count ~f:(fun i -> viewport.rows.(viewport.scroll + i))
  ;;

  (* Syntax spans of display row [index], in row-relative byte offsets. Lexer states are
     cached per text and language and computed only as far as the rows painted. *)
  let row_spans viewport ~language index =
    match origin viewport with
    | None -> []
    | Some _ when index < 0 || index >= Array.length viewport.rows -> []
    | Some (t, wrapped) ->
      let document =
        match t.highlight with
        | Some (lines, document)
          when phys_equal lines wrapped.lines
               && Syntax_highlight.Language.equal
                    (Syntax_highlight.Document.language document)
                    language -> document
        | _ ->
          let document = Syntax_highlight.Document.create language wrapped.lines in
          t.highlight <- Some (wrapped.lines, document);
          document
      in
      Syntax_highlight.clip
        (Syntax_highlight.Document.spans document wrapped.row_line.(index))
        ~offset:wrapped.row_offset.(index)
        ~length:(String.length viewport.rows.(index))
  ;;

  (* The formatting state of the text a viewport shows, if it has a formatted layout. *)
  let format_state viewport = Option.bind (origin viewport) ~f:(fun (t, _) -> state t)

  (* Heading row, one framed text pane, hint row. *)
  let layout ~(appearance : Appearance.t) ~width ~height =
    let width = Int.max 1 width
    and height = Int.max 1 height in
    Pane.create
      ~framed:(Panel.framed appearance ~width ~height)
      ~x:0
      ~y:1
      ~width
      ~height:(height - 2)
      ~horizontal_padding:1
  ;;

  let pane_viewport t (pane : Pane.t) =
    viewport t ~width:(Pane.text_width pane) ~height:(Pane.text_rows pane)
  ;;
end

module Bundle = struct
  type focus = Files | Preview

  type t =
    { attempt : string
    ; identity : string
    ; project : Project_id.t
    ; artifacts : Artifact_id.t array
    ; mutable index : int
    ; mutable files_top : int
    ; mutable focus : focus
    ; mutable loading : bool
    ; mutable error : string option
    ; mutable generation : int
    ; mutable awaiting_g : bool
    ; mutable search_edit : string option
    ; mutable search_query : string
    ; mutable search_notice : string option
    ; mutable search_match : (string array * int) option
    }

  let selected t = t.artifacts.(t.index)

  (* Match indices are display rows. A width change can rewrap the artifact,
     so only retain the match while the cached row array is unchanged. *)
  let match_index t (viewport : Path_text.viewport) =
    match t.search_match with
    | Some (rows, index) when phys_equal rows viewport.rows -> Some index
    | _ ->
      t.search_match <- None;
      None
  ;;

  type layout =
    { stacked : bool
    ; files : Pane.t
    ; preview : Pane.t
    }

  let header_rows = 2

  (* Heading and bundle rows, the two panes, then one hint row. Wide terminals place the
     panes side by side with the one-cell workspace gutter; narrow ones stack them. *)
  let layout ~(appearance : Appearance.t) ~width ~height =
    let width = Int.max 1 width
    and height = Int.max 1 height in
    let framed = Panel.framed appearance ~width ~height in
    let body_height = Int.max 0 (height - header_rows - 1) in
    let pane = Pane.create ~framed ~y:header_rows in
    if width >= 64
    then (
      let files_width = Int.min 44 (Int.max 24 (width / 3)) in
      { stacked = false
      ; files =
          pane ~x:0 ~width:files_width ~height:body_height ~horizontal_padding:0
      ; preview =
          pane
            ~x:(files_width + 1)
            ~width:(width - files_width - 1)
            ~height:body_height
            ~horizontal_padding:1
      })
    else (
      let minimum = if framed then 4 else 2 in
      let files_height = Int.min body_height (Int.max minimum (body_height / 3)) in
      { stacked = true
      ; files = pane ~x:0 ~width ~height:files_height ~horizontal_padding:0
      ; preview =
          Pane.create
            ~framed
            ~x:0
            ~y:(header_rows + files_height)
            ~width
            ~height:(body_height - files_height)
            ~horizontal_padding:1
      })
  ;;

  let files_capacity layout = Pane.rows layout.files

  (* Byte ranges of case-insensitive [query] occurrences. ASCII folding preserves byte
     offsets, so the ranges index the displayed row. *)
  let occurrences ~query text =
    if String.is_empty query
    then []
    else
      String.substr_index_all
        (String.lowercase text)
        ~may_overlap:false
        ~pattern:(String.lowercase query)
      |> List.map ~f:(fun pos -> pos, String.length query)
  ;;
end

let%test_unit "path artifact caches width and clamps indexed scrolling on resize" =
  let text = Path_text.create "01abcdef\n02abcdef\n03abcdef\n04abcdef" in
  let first = Path_text.viewport text ~width:4 ~height:2 in
  assert (Array.length first.rows = 8);
  assert (List.equal String.equal (Path_text.visible_rows first) [ "01ab"; "cdef" ]);
  Path_text.set_scroll text first 100;
  let bottom = Path_text.viewport text ~width:4 ~height:2 in
  assert (phys_equal first.rows bottom.rows);
  assert (bottom.scroll = 6);
  assert (List.equal String.equal (Path_text.visible_rows bottom) [ "04ab"; "cdef" ]);
  let taller = Path_text.viewport text ~width:4 ~height:4 in
  assert (phys_equal bottom.rows taller.rows);
  assert (taller.scroll = 4);
  let wider = Path_text.viewport text ~width:8 ~height:2 in
  assert (wider.scroll = 2);
  assert (List.equal String.equal (Path_text.visible_rows wider) [ "03abcdef"; "04abcdef" ]);
  Path_text.set_scroll text wider (wider.scroll - 1);
  let up = Path_text.viewport text ~width:8 ~height:2 in
  assert (up.scroll = 1);
  assert (List.equal String.equal (Path_text.visible_rows up) [ "02abcdef"; "03abcdef" ])
;;

let page_lines t ~width =
  match t.error, t.reading with
  | None, Some { page = Some p; _ } when not (String.is_empty p.text) ->
    String.split_lines p.text |> List.concat_map ~f:(fun text -> wrap ~width (safe text))
  | _ -> []
;;

let external_reference t ~viewer =
  let open Or_error.Let_syntax in
  let%bind viewer =
    match viewer with
    | None ->
      Or_error.error_string
        "External text view disabled; configure --artifact-viewer ABSOLUTE_EXECUTABLE"
    | Some viewer -> Artifact_export.executable viewer
  in
  let%bind reference =
    match t.reading with
    | Some r ->
      if List.exists t.catalog ~f:(Artifact_export.same_reference r.artifact)
      then Ok r.artifact
      else Or_error.error_string "Artifact reference changed; return to catalog"
    | None ->
      List.nth t.catalog t.selected
      |> Or_error.of_option ~error:(Error.of_string "Select a text artifact first")
  in
  let%map () = Artifact_export.eligible reference in
  viewer, reference
;;

let notice_rows t ~width =
  Option.value_map t.external_notice ~default:[] ~f:(fun notice ->
    wrap ~width ("External view: " ^ safe notice))
;;

(* Export controls, in the order the inspector names them. [available] is whether the
   key currently does something; otherwise [label] says why not. *)
type control =
  { key : string
  ; available : bool
  ; label : string
  }

let export_controls t =
  let text =
    if not t.viewer_configured
    then { key = "x"; available = false; label = "disabled (--artifact-viewer)" }
    else (
      let reference =
        match t.reading with
        | Some r -> Some r.artifact
        | None -> List.nth t.catalog t.selected
      in
      match reference with
      | None -> { key = "x"; available = false; label = "unavailable (select text)" }
      | Some reference when Or_error.is_error (Artifact_export.eligible reference) ->
        { key = "x"; available = false; label = "unavailable (non-text/over 16 MiB)" }
      | Some _ -> { key = "x"; available = true; label = "export sanitized text" })
  in
  let binary =
    if t.binary_viewer_configured
    then { key = "b"; available = true; label = "export exact physical binary" }
    else { key = "b"; available = false; label = "disabled (--artifact-binary-viewer)" }
  in
  [ text; binary ]
;;

(* Full-area inspector geometry: heading, wrapped external notices, an error row, the
   reader's two identity rows, one framed pane, then the hint row. The catalog pane is a
   list like the bundle Files pane; the reader pane is padded like the bundle Preview. *)
let reports_layout ~(appearance : Appearance.t) ~width ~height t =
  let width = Int.max 1 width
  and height = Int.max 1 height in
  let y =
    1
    + List.length (notice_rows t ~width)
    + Bool.to_int (Option.is_some t.error)
    + if Option.is_some t.reading then 2 else 0
  in
  Pane.create
    ~framed:(Panel.framed appearance ~width ~height)
    ~x:0
    ~y
    ~width
    ~height:(height - y - 1)
    ~horizontal_padding:(if Option.is_some t.reading then 1 else 0)
;;

(* Without [appearance], the plain-row layout: one heading and six fixed metadata/control
   rows. With it, the framed full-area pane. Clamp the persisted state to the last full
   viewport, not to bytes or a render-only suffix. *)
let clamp ?appearance t ~width ~height =
  let text_width, visible =
    match appearance with
    | None -> width, Int.max 1 (height - 7 - List.length (notice_rows t ~width))
    | Some appearance ->
      let pane = reports_layout ~appearance ~width ~height t in
      Pane.text_width pane, Int.max 1 (Pane.text_rows pane)
  in
  let last = Int.max 0 (List.length (page_lines t ~width:text_width) - visible) in
  { t with scroll = Int.max 0 (Int.min t.scroll last) }
;;

type input =
  | Open
  | Next
  | Previous
  | Up
  | Down
  | Back

let input ?appearance ?(width = 80) ?(height = 24) t event =
  let clamp = clamp ?appearance in
  let t = clamp t ~width ~height in
  match event with
  | Back ->
    (match t.reading with
     | None -> None, None
     | Some _ ->
       ( Some
           { t with
             reading = None
           ; error = None
           ; scroll = 0
           ; generation = t.generation + 1
           ; acknowledged = false
           ; transport_error = None
           }
       , None ))
  | (Up | Down) as direction ->
    let delta =
      match direction with
      | Up -> -1
      | _ -> 1
    in
    (match t.reading with
     | Some _ -> Some (clamp { t with scroll = t.scroll + delta } ~width ~height), None
     | None ->
       ( Some
           { t with
             selected =
               Int.max 0 (Int.min (List.length t.catalog - 1) (t.selected + delta))
           }
       , None ))
  | Open ->
    (match t.reading, List.nth t.catalog t.selected with
     | None, Some artifact ->
       let r = { artifact; offset = 0; previous = []; page = None } in
       Some (issue t r), Some (request r)
     | Some r, _ ->
       let r = { r with page = None } in
       Some (issue t r), Some (request r)
     | _ -> Some t, None)
  | Next ->
    (match t.reading with
     | Some ({ page = Some p; _ } as r) when (not p.eof) && Option.is_none t.error ->
       let r =
         { r with
           offset = p.next_offset
         ; previous = r.offset :: List.take r.previous 255
         ; page = None
         }
       in
       Some (issue t r), Some (request r)
     | _ -> Some t, None)
  | Previous ->
    (match t.reading with
     | Some ({ previous = offset :: previous; _ } as r) ->
       let r = { r with offset; previous; page = None } in
       Some (issue t r), Some (request r)
     | _ -> Some t, None)
;;

let rows ?(width = 80) t ~height =
  let t = clamp t ~width ~height in
  let heading = "REPORTS / ARTIFACTS — run " ^ t.run.id in
  let external_control =
    List.map (export_controls t) ~f:(fun c -> c.key ^ ": " ^ c.label)
    |> String.concat ~sep:" · "
  in
  let notices = notice_rows t ~width in
  let body =
    match t.reading with
    | None ->
      [ "Enter: read · ↑/↓: select · Esc: close · "
        ^ external_control
        ^ " · Space c x: close (≤32)"
      ]
      @ (if List.is_empty t.catalog
         then [ "No catalog entries received for this exact run" ]
         else [])
      @ (List.mapi t.catalog ~f:(fun i a ->
           sprintf
             "%s %s [%s, %d bytes]"
             (if i = t.selected then ">" else " ")
             (safe a.label)
             (safe a.kind)
             a.size)
         |> Fn.flip
              List.drop
              (Int.max 0 (t.selected - Int.max 1 (height - 5 - List.length notices))))
    | Some r ->
      [ safe r.artifact.label ^ " [" ^ safe r.artifact.kind ^ "]"
      ; "Daemon-host path: " ^ safe r.artifact.path
      ; "Attempt: " ^ safe r.artifact.terminal_attempt
      ; sprintf "SHA256: %s · %d bytes" (safe r.artifact.sha256) r.artifact.size
      ; sprintf
          "Offset %d · %s"
          r.offset
          (Option.value_map r.page ~default:"waiting for bounded page" ~f:(fun p ->
             sprintf "next %d · EOF %b" p.next_offset p.eof))
      ; "↑/↓: scroll · n/p: page · Esc: back · Enter: reread · "
        ^ external_control
        ^ " · Space c x: close"
      ]
      @
        (match t.error, r.page with
        | Some _, _ -> []
        | None, None ->
          [ "Loading text/metadata (binary content is not decoded locally)" ]
        | None, Some p ->
          if String.is_empty p.text
          then [ "No text returned (empty or non-text artifact); metadata shown above" ]
          else List.drop (page_lines t ~width) t.scroll)
  in
  ((heading :: notices)
   @ Option.to_list (Option.map t.error ~f:(fun e -> "ERROR: " ^ safe e)))
  @ body
  |> Fn.flip List.take (Int.max 0 height)
;;

let%test_unit "artifact inspector pins run/attempt/hash and pages with exact offset \
               history"
  =
  let run : Run_ref.t =
    { backend = Backend_id.of_string "asic"
    ; id = "artifact-fixture"
    ; build = None
    ; label = None
    }
  in
  let artifact : Asic_artifact.Reference.t =
    { id = "report"
    ; run
    ; terminal_attempt = "attempt-a"
    ; label = "Timing report"
    ; path = "/daemon/private/timing.txt"
    ; sha256 = "hash-a"
    ; size = 9000
    ; kind = "text"
    }
  in
  let page : Asic_artifact.Page.t =
    { artifact_id = artifact.id
    ; run
    ; terminal_attempt = artifact.terminal_attempt
    ; sha256 = artifact.sha256
    ; offset = 0
    ; limit
    ; next_offset = 4096
    ; eof = false
    ; text = "first page"
    ; error = None
    }
  in
  let snapshot pages : Asic.Snapshot.t =
    { configured = true
    ; flows = []
    ; chips = []
    ; chip_target = None
    ; catalog_default = None
    ; description_json = None
    ; preview = None
    ; runs = []
    ; operations = []
    ; launches = []
    ; fresh_intent = None
    ; workflows = []
    ; resources = None
    ; workloads = None
    ; summaries = []
    ; finalizations = []
    ; artifacts = [ artifact ]
    ; artifact_pages = pages
    ; artifact_byte_pages = []
    ; inspections = []
    ; inspection_details = []
    ; cache_error = None
    }
  in
  let catalog = reconcile (create run) (snapshot []) in
  assert (Or_error.is_error (external_reference catalog ~viewer:None));
  assert (
    String.is_substring (String.concat (rows catalog ~height:20)) ~substring:"x: disabled");
  assert (Or_error.is_error (external_reference catalog ~viewer:(Some "relative-viewer")));
  let viewer, exported =
    external_reference catalog ~viewer:(Some "/explicit/viewer") |> Or_error.ok_exn
  in
  assert (
    String.equal viewer "/explicit/viewer"
    && Asic_artifact.Reference.equal exported artifact);
  assert (
    Or_error.is_error
      (external_reference
         { catalog with catalog = [ { artifact with kind = "binary" } ] }
         ~viewer:(Some viewer)));
  assert (
    Or_error.is_error
      (external_reference
         { catalog with
           catalog = [ { artifact with size = Artifact_export.max_bytes + 1 } ]
         }
         ~viewer:(Some viewer)));
  assert (
    not
      (String.is_substring
         (String.concat (rows catalog ~height:20))
         ~substring:artifact.path));
  let state, operation = input catalog Open in
  let state = Option.value_exn state in
  (match operation with
   | Some (Read_artifact { run = actual; artifact_id; offset = 0; limit = 4096 }) ->
     assert (Run_ref.equal actual run && String.equal artifact_id artifact.id)
   | _ -> assert false);
  List.iter
    [ { page with sha256 = "stale" }
    ; { page with terminal_attempt = "stale" }
    ; { page with run = { run with id = "other-run" } }
    ; { page with offset = 1 }
    ; { page with limit = 65536; text = String.make 65536 'x' }
    ]
    ~f:(fun stale ->
      let ignored = reconcile state (snapshot [ stale ]) in
      assert (Option.is_none (Option.value_exn ignored.reading).page));
  let loaded = reconcile state (snapshot [ page ]) in
  let mixed =
    reconcile
      state
      (snapshot [ { page with limit = 65536; text = String.make 65536 'x' }; page ])
  in
  assert (Option.is_none mixed.error);
  assert (
    String.equal (Option.value_exn (Option.value_exn mixed.reading).page).text page.text);
  assert (
    String.is_substring (String.concat (rows loaded ~height:20)) ~substring:"first page");
  let next, operation = input loaded Next in
  let next = Option.value_exn next in
  (match operation with
   | Some (Read_artifact { offset = 4096; _ }) -> ()
   | _ -> assert false);
  let eof =
    { page with offset = 4096; next_offset = 5000; eof = true; text = "last page" }
  in
  let next = reconcile next (snapshot [ eof; page ]) in
  assert (Option.is_none (snd (input next Next)));
  let previous, operation = input next Previous in
  (match operation with
   | Some (Read_artifact { offset = 0; _ }) -> ()
   | _ -> assert false);
  let previous = reconcile (Option.value_exn previous) (snapshot [ page ]) in
  let catalog, _ = input previous Back in
  assert (Option.is_none (Option.value_exn catalog).reading);
  assert (Option.is_none (fst (input (Option.value_exn catalog) Back)));
  let changed =
    { (snapshot []) with artifacts = [ { artifact with sha256 = "new-hash" } ] }
  in
  assert (Option.is_some (reconcile loaded changed).error);
  assert (
    Option.is_some
      (reconcile state (snapshot [ { page with text = String.make (limit + 1) 'x' } ]))
        .error);
  let error = { page with error = Some "hash mismatch"; text = "must not display" } in
  let lines =
    rows (reconcile { state with acknowledged = true } (snapshot [ error ])) ~height:20
    |> String.concat
  in
  assert (String.is_substring lines ~substring:"hash mismatch");
  assert (not (String.is_substring lines ~substring:"must not display"));
  assert (String.equal (safe "\027[31m\000") "?[31m?");
  let instance_id = V1.Daemon_instance_id.of_string "artifact-daemon" in
  let project = Project_id.of_string "artifact-project" in
  let operation = request (Option.value_exn state.reading) in
  let ticket = Option.value_exn (capture state ~instance_id ~project operation) in
  assert (
    Option.is_none
      (capture
         state
         ~instance_id
         ~project
         (Read_artifact { run; artifact_id = artifact.id; offset = 0; limit = 65536 })));
  let wrong_budget = { ticket with identity = Page (artifact, 0, 65536) } in
  assert (
    Option.is_none
      (apply_response state wrong_budget ~instance_id ~project (Error "wrong budget"))
        .error);
  let complete : Asic.Pending.t =
    { key = Asic_artifact.read_key ~run ~artifact_id:artifact.id ~offset:0 ~limit
    ; kind = "artifact-read"
    ; state = "completed"
    ; run = None
    ; error = None
    ; activity = Unreported
    }
  in
  let missing = { (snapshot []) with operations = [ complete ] } in
  (* No task yet and a historical completed task before this request is acknowledged are
     distinct from a completed current request whose shared page has expired. *)
  assert (Option.is_none (reconcile state (snapshot [])).error);
  assert (Option.is_none (reconcile state missing).error);
  let accepted = apply_response state ticket ~instance_id ~project (Ok ()) in
  let expired = reconcile accepted missing in
  assert (
    String.is_substring
      (String.concat (rows expired ~height:20))
      ~substring:"Page expired; read again");
  let retry, operation = input expired Open in
  let retry = Option.value_exn retry in
  assert (retry.generation > expired.generation);
  (match operation with
   | Some (Read_artifact { offset = 0; limit = 4096; _ }) -> ()
   | _ -> assert false);
  assert (Option.is_none (reconcile retry missing).error);
  assert (Option.is_none (reconcile retry (snapshot [ error ])).error);
  let stale response state = apply_response state ticket ~instance_id ~project response in
  assert (Option.is_none (stale (Error "old retry error") retry).error);
  assert (not (stale (Ok ()) retry).acknowledged);
  let reopened = create ~generation:(retry.generation + 1) run in
  assert (Option.is_none (stale (Error "old inspector error") reopened).error);
  List.iter
    [ instance_id, Project_id.of_string "other-project"
    ; V1.Daemon_instance_id.of_string "other-daemon", project
    ]
    ~f:(fun (instance_id, project) ->
      assert (
        Option.is_none
          (apply_response state ticket ~instance_id ~project (Error "foreign owner"))
            .error));
  let reading = Option.value_exn state.reading in
  List.iter
    [ { reading with artifact = { artifact with sha256 = "new-hash" } }
    ; { reading with artifact = { artifact with terminal_attempt = "new-attempt" } }
    ; { reading with artifact = { artifact with run = { run with id = "other-run" } } }
    ; { reading with offset = 4096 }
    ]
    ~f:(fun reading ->
      assert (
        Option.is_none
          (stale (Error "stale page error") { state with reading = Some reading }).error));
  let ticket =
    Option.value_exn
      (capture retry ~instance_id ~project (request (Option.value_exn retry.reading)))
  in
  let failed =
    apply_response retry ticket ~instance_id ~project (Error "current transport failure")
  in
  assert (Option.equal String.equal failed.error (Some "current transport failure"));
  assert (Option.equal String.equal (reconcile failed missing).error failed.error);
  let catalog = Option.value_exn (fst (input failed Back)) in
  assert (Option.is_none (reconcile catalog missing).error)
;;

let%test_unit "wrapped viewport persists its bottom clamp and reclamps on resize" =
  let run : Run_ref.t =
    { backend = Backend_id.of_string "asic"
    ; id = "scroll-fixture"
    ; build = None
    ; label = None
    }
  in
  let artifact : Asic_artifact.Reference.t =
    { id = "report"
    ; run
    ; terminal_attempt = "attempt"
    ; label = "Report"
    ; path = "/daemon/report"
    ; sha256 = "hash"
    ; size = 4096
    ; kind = "text"
    }
  in
  let text =
    List.init 20 ~f:(fun i -> sprintf "row-%02d-abcdefghij" (i + 1))
    |> String.concat ~sep:"\n"
  in
  let page : Asic_artifact.Page.t =
    { artifact_id = artifact.id
    ; run
    ; terminal_attempt = artifact.terminal_attempt
    ; sha256 = artifact.sha256
    ; offset = 0
    ; limit
    ; next_offset = String.length text
    ; eof = true
    ; text
    ; error = None
    }
  in
  let initial =
    { (create ~scope:run run) with
      catalog = [ artifact ]
    ; reading = Some { artifact; offset = 0; previous = []; page = Some page }
    }
  in
  let step ~width ~height state event =
    let state, operation = input ~width ~height state event in
    assert (Option.is_none operation);
    Option.value_exn state
  in
  let bottom =
    List.fold (List.init 100 ~f:Fn.id) ~init:initial ~f:(fun state _ ->
      step state Down ~width:10 ~height:12)
  in
  assert (bottom.scroll = 35);
  let body state ~width ~height = List.drop (rows state ~width ~height) 7 in
  assert (List.length (body bottom ~width:10 ~height:12) = 5);
  let up = step bottom Up ~width:10 ~height:12 in
  assert (up.scroll = 34);
  assert (
    not
      (List.equal
         String.equal
         (body bottom ~width:10 ~height:12)
         (body up ~width:10 ~height:12)));
  let resized = clamp bottom ~width:20 ~height:17 in
  assert (resized.scroll = 10);
  assert (
    String.equal (List.hd_exn (body resized ~width:20 ~height:17)) "row-11-abcdefghij");
  let up = step resized Up ~width:20 ~height:17 in
  assert (up.scroll = 9);
  assert (String.equal (List.hd_exn (body up ~width:20 ~height:17)) "row-10-abcdefghij");
  (* Input also normalizes a changed viewport before applying the first key. *)
  assert ((step bottom Up ~width:20 ~height:17).scroll = 9);
  assert ((clamp bottom ~width:80 ~height:40).scroll = 0);
  assert (Option.is_some (reconcile_scope initial ~scope:(Some run)));
  assert (Option.is_none (reconcile_scope initial ~scope:(Some { run with id = "other" })));
  assert (Option.is_none (reconcile_scope initial ~scope:None));
  let snapshot : Asic.Snapshot.t =
    { configured = true
    ; flows = []
    ; chips = []
    ; chip_target = None
    ; catalog_default = None
    ; description_json = None
    ; preview = None
    ; runs = []
    ; operations = []
    ; launches = []
    ; fresh_intent = None
    ; workflows = []
    ; resources = None
    ; workloads = None
    ; summaries = []
    ; finalizations = []
    ; artifacts = List.init 40 ~f:(fun i -> { artifact with id = Int.to_string i })
    ; artifact_pages = []
    ; artifact_byte_pages = []
    ; inspections = []
    ; inspection_details = []
    ; cache_error = None
    }
  in
  assert (List.length (reconcile (create run) snapshot).catalog = 32)
;;

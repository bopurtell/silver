open! Core
open Silver_protocol

(** Canonical complete stock config, including the default window composition. *)
let stock_config = Stock.config

type fpga_kind =
  | Image
  | Synthesis
[@@deriving sexp]

let fpga_preset = function
  | Image -> "fpga-overview"
  | Synthesis -> "fpga-ip-overview"
;;

let fpga_config_for kind =
  let overview : Workspace_config.Instance.t =
    { key = "fpga-overview"
    ; name = "Overview"
    ; definition = Builtin (fpga_preset kind)
    }
  in
  let shared = [ "testing"; "waveforms"; "editor" ] in
  { stock_config with
    windows =
      List.map stock_config.windows ~f:(fun window ->
        { window with
          workspaces =
            overview
            :: List.filter window.workspaces ~f:(fun instance ->
              List.mem shared instance.key ~equal:String.equal)
        })
  }
;;

let fpga_config = fpga_config_for Image

let legacy_fpga_definitions =
  lazy ([%of_sexp: Workspace_config.Definition.t list] (Sexp.of_string Legacy_fpga_data.text))
;;

let initialized_stock =
  lazy
    (let initial = Workspace.initial ~session_id:(Workspace.Session_id.of_string "stock") in
     Workspace.apply initial (Initialize_config stock_config)
     |> Result.ok
     |> Option.value_exn)
;;

(* Legacy implicit and explicit stock initializations have the same provenance.
   This is an eligibility check for an explicit action, never a startup mutation. *)
let stock_asic_tabs (snapshot : Workspace.Snapshot.t) =
  let stock = Lazy.force initialized_stock in
  if Workspace.Snapshot.equal { snapshot with session_id = stock.session_id } stock
  then
    Some
      (List.filter_map snapshot.workspaces ~f:(fun workspace ->
         match workspace.preset with
         | Some ("overview" | "timing" | "resources") -> Some workspace.id
         | _ -> None))
  else None
;;

let export_config () = Workspace_config.Resolved.encode stock_config

(** CLI resolver contract. Built-ins never depend on the selected user catalog. *)
let builtins key =
  match
    List.find stock_config.definitions ~f:(fun d ->
      String.equal d.Workspace_config.Definition.key key)
  with
  | Some d -> Ok d
  | None -> Or_error.error_string ("Unknown built-in workspace: " ^ key)
;;

(** Accept complete stock exports as editable input while keeping reserved identities
    immutable. To edit a stock definition, rename its key, omit preset, and use Custom. *)
let decode text =
  match Workspace_config.decode text with
  | Ok config -> Ok config
  | Error original ->
    let open Or_error.Let_syntax in
    let%bind config = Workspace_config.Resolved.decode text in
    let%bind () =
      List.fold config.definitions ~init:(Ok ()) ~f:(fun acc d ->
        let%bind () = acc in
        if Workspace_config.builtin_definition d
        then (
          let%bind stock = builtins d.key in
           if Workspace_config.Definition.equal stock d
              || List.exists (Lazy.force legacy_fpga_definitions) ~f:(Workspace_config.Definition.equal d)
           then Ok ()
           else Error original)
        else Ok ())
    in
    let config =
      { config with
        definitions =
          List.filter config.definitions ~f:(fun d ->
            not (Workspace_config.builtin_definition d))
      }
    in
    let%map () = Workspace_config.validate config in
    config
;;

let resolve config = Workspace_config.resolve config ~builtins

module Project : sig
  type target =
    { kind : fpga_kind
    ; id : string
    }

  type t

  type context =
    | Fpga_only of fpga_kind
    | Mixed_fpga of fpga_kind
    | Chip
    | Generic

  val load : root:string -> t option Or_error.t
  val default_target : t -> target option
  val layout : t -> kind:fpga_kind -> Workspace_config.Resolved.t option
  val overview : t -> kind:fpga_kind -> Workspace_config.Definition.t option

  val startup_layout
    :  explicit:Workspace_config.Resolved.t option
    -> project:t option
    -> context:context
    -> Workspace_config.Resolved.t
end = struct
  module Location = Silver_project_integration.Config_location

  type target =
    { kind : fpga_kind
    ; id : string
    }
  [@@deriving of_sexp]

  type manifest =
    { version : int
    ; default_target : target option [@sexp.option]
     ; image_layout : string option [@sexp.option]
     ; ip_layout : string option [@sexp.option]
     ; image_overview : string option [@sexp.option]
     ; ip_overview : string option [@sexp.option]
    ; chip_layout : string option [@sexp.option]
    ; default_layout : string option [@sexp.option]
    }
  [@@deriving of_sexp]

  type t =
    { default_target : target option
     ; image : Workspace_config.Resolved.t option
     ; ip : Workspace_config.Resolved.t option
     ; image_overview : Workspace_config.Definition.t option
     ; ip_overview : Workspace_config.Definition.t option
    ; chip : Workspace_config.Resolved.t option
    ; default : Workspace_config.Resolved.t option
    }

  type context =
    | Fpga_only of fpga_kind
    | Mixed_fpga of fpga_kind
    | Chip
    | Generic

  let default_target t = t.default_target

  let layout t ~kind =
    match kind with
    | Image -> t.image
    | Synthesis -> t.ip
  ;;

  let overview t ~kind =
    match kind with
    | Image -> t.image_overview
    | Synthesis -> t.ip_overview
  ;;

  let startup_layout ~explicit ~project ~context =
    match explicit with
    | Some config -> config
    | None ->
      let repository =
        Option.bind project ~f:(fun t ->
          let specific =
            match context with
            | Fpga_only kind | Mixed_fpga kind -> layout t ~kind
            | Chip -> t.chip
            | Generic -> None
          in
          Option.first_some specific t.default)
      in
      (match repository, context with
       | Some config, _ -> config
       | None, Fpga_only kind -> fpga_config_for kind
       | None, (Mixed_fpga _ | Chip | Generic) -> stock_config)
  ;;

  let decode_manifest text =
    let open Or_error.Let_syntax in
    let%bind () = Workspace_config.check_text text in
    Or_error.try_with (fun () ->
      let manifest = manifest_of_sexp (Sexp.of_string text) in
      if manifest.version <> 1 then failwith "Unsupported project layout version";
      Option.iter manifest.default_target ~f:(fun target ->
        if not (Workspace_config.valid_key target.id && Char.is_alphanum target.id.[0])
        then failwith "Invalid default FPGA target ID");
      manifest)
  ;;

  let layout_path ~directory relative =
    if String.length relative > 1024
       || String.exists relative ~f:(fun c ->
         let code = Char.to_int c in
         code < 32 || code = 127 || Char.equal c '\\')
       || List.exists (String.split relative ~on:'/') ~f:(function
         | "" | "." | ".." -> true
         | _ -> false)
    then Or_error.errorf "Invalid path relative to .silver: %S" relative
    else Ok (Filename.concat directory relative)
  ;;

  let read path = Location.read_optional ~path ~max_bytes:Location.max_config_bytes

  let load_layout ~directory = function
    | None -> Ok None
    | Some relative ->
      let open Or_error.Let_syntax in
      let%bind path = layout_path ~directory relative in
      let result =
        let%bind contents = read path in
        match contents with
        | None -> Or_error.error_string "Referenced layout does not exist"
        | Some text ->
          let%bind config = decode text in
          let%map resolved = resolve config in
          Some resolved
      in
      Or_error.tag result ~tag:path
  ;;

  (* A repository can opt a custom primary instance into the FPGA Overview
     identity. Author it as an ordinary Custom definition; only this explicit
     project declaration selects the built-in navigation and restore behavior. *)
  let name_overview kind (layout : Workspace_config.Resolved.t option) key =
    let open Or_error.Let_syntax in
    match key with
    | None -> Ok (layout, None)
    | Some key ->
      let invalid () = Or_error.errorf "Expected custom primary Overview definition %S" key in
      (match layout with
       | Some
           ({ windows = ({ key = "main"; workspaces = primary :: tabs; _ } as window) :: other_windows
            ; _
            } as config)
         when String.equal primary.name "Overview"
              && Workspace_config.Reference.equal primary.definition (Custom key) ->
         let preset = fpga_preset kind in
         let%bind definition =
           match List.find config.definitions ~f:(fun d -> String.equal d.key key) with
           | Some d -> Ok d
           | None -> invalid ()
         in
         let definition =
            { definition with
              key = preset
            ; template = { definition.template with preset = Some preset }
            }
         in
         if List.exists config.definitions ~f:(fun d -> String.equal d.key preset)
         then Or_error.errorf "Project Overview conflicts with a separate %S definition" preset
         else (
           let primary = { primary with definition = Builtin preset } in
           let windows = { window with workspaces = primary :: tabs } :: other_windows in
           let config = { config with windows; definitions = definition :: config.definitions } in
           let%map () = Workspace_config.Resolved.validate config in
           Some config, Some definition)
       | _ -> invalid ())
  ;;

  let load ~root =
    let open Or_error.Let_syntax in
    let%bind root =
      Or_error.try_with (fun () ->
        if Filename.is_relative root then failwith "Expected an absolute project root";
        Filename_unix.realpath root)
    in
    let directory = Filename.concat root ".silver" in
    let path = Filename.concat directory "project.sexp" in
    let result =
      let%bind contents = read path in
      match contents with
      | None -> Ok None
      | Some text ->
        let%bind manifest = decode_manifest text in
        let%bind image = load_layout ~directory manifest.image_layout in
        let%bind image, image_overview = name_overview Image image manifest.image_overview in
        let%bind ip = load_layout ~directory manifest.ip_layout in
        let%bind ip, ip_overview = name_overview Synthesis ip manifest.ip_overview in
        let%bind chip = load_layout ~directory manifest.chip_layout in
        let%map default = load_layout ~directory manifest.default_layout in
        Some
          { default_target = manifest.default_target
          ; image
          ; ip
          ; image_overview
          ; ip_overview
          ; chip
          ; default
          }
    in
    Or_error.tag result ~tag:path
  ;;
end

let custom_example () = decode Custom_data.text
let all = List.map stock_config.definitions ~f:Definition.of_spec
let find id = List.find all ~f:(fun d -> String.equal d.Definition.id id)

module Primary_fpga_overview = struct
  open Workspace

  let fpga_preset_id = function
    | Some ("fpga-overview" | "fpga-ip-overview") -> true
    | _ -> false
  ;;

  let in_window snapshot window =
    List.filter (open_workspaces snapshot) ~f:(fun w -> Window_id.equal w.window window)
  ;;

  let owned (snapshot : Snapshot.t) id =
    List.filter snapshot.tiles ~f:(fun tile -> Workspace_id.equal tile.workspace id)
  ;;

  let origin (snapshot : Snapshot.t) id =
    List.find snapshot.config_workspaces ~f:(fun o -> Workspace_id.equal o.workspace id)
  ;;

  let stock_origin (snapshot : Snapshot.t) (w : Arrangement.t) preset =
    match origin snapshot w.id with
    | Some o ->
      String.equal o.config_id stock_config.id
      && String.equal o.window_key "main"
      && String.equal o.workspace_key preset
      && Workspace_config.Reference.equal o.reference (Builtin preset)
      && Workspace_config.Definition.equal o.definition (Stock.find preset)
      && List.is_prefix
           (List.map (owned snapshot w.id) ~f:(fun tile -> tile.id))
           ~prefix:(List.map o.tiles ~f:snd)
           ~equal:Tile_id.equal
    | None ->
      let legacy = initial ~session_id:snapshot.session_id in
      List.exists legacy.workspaces ~f:(fun original ->
        Workspace_id.equal original.id w.id && Window_id.equal original.window w.window
        && Option.equal String.equal original.preset (Some preset))
  ;;

  let primary_asic snapshot (w : Arrangement.t) =
    String.equal w.name "Overview" && stock_origin snapshot w "overview"
  ;;

  let apply_fixture (snapshot : Snapshot.t) mutation =
    apply snapshot (Mutate { expected_revision = snapshot.revision; mutation })
    |> Result.ok |> Option.value_exn
  ;;

  let restore_spec preset id =
    Definition.restore (Definition.of_spec (Stock.find preset)) ~workspace:id
  ;;

  let stock_fpga_definitions =
    lazy (List.map [ Image; Synthesis ] ~f:(fun kind -> Stock.find (fpga_preset kind))
          @ Lazy.force legacy_fpga_definitions)
  ;;

  (* Replay the stock operations that produced these desks. Compare the exact live tile
     sequence, bindings, visibility and geometry, including tiles kept hidden by Restore.
     In particular, a WS5 showing ASIC after a mistaken Restore still has its FPGA tiles. *)
  let stock_shapes =
    lazy
      (let snapshot = Lazy.force initialized_stock in
       let primary = List.hd_exn snapshot.workspaces in
       let legacy =
         let initial = initial ~session_id:snapshot.session_id in
         let templates = List.map [ "overview"; "timing" ] ~f:(fun key -> (Stock.find key).template) in
         apply initial (Bootstrap templates) |> Result.ok |> Option.value_exn
       in
       let primary_shapes =
         List.concat_map [ snapshot; legacy ] ~f:(fun source ->
           let id = (List.hd_exn source.workspaces).id in
           (source, id)
            :: List.map (Lazy.force stock_fpga_definitions) ~f:(fun definition ->
              apply_fixture source (Definition.restore (Definition.of_spec definition) ~workspace:id), id))
       in
       let duplicate_shapes =
          List.concat_map (Lazy.force stock_fpga_definitions) ~f:(fun definition ->
            let template = definition.template in
           let added =
             apply_fixture snapshot (Instantiate_template { window = primary.window; template })
           in
           let id = (List.last_exn added.workspaces).id in
           [ added, id; apply_fixture added (restore_spec "overview" id), id ])
       in
       primary_shapes, duplicate_shapes)
  ;;

  let matches_shape snapshot (w : Arrangement.t) (expected, expected_id) =
    Option.is_none w.zoomed_tile
    && Context_id.equal w.context snapshot.Snapshot.main_context
    && Option.equal String.equal w.preset (workspace expected expected_id).preset
    && List.equal
         (fun (live : Tile.t) (stock : Tile.t) ->
           Tile.equal live { stock with id = live.id; workspace = live.workspace })
         (owned snapshot w.id)
         (owned expected expected_id)
  ;;

  let shared_tabs (tabs : Arrangement.t list) =
    match tabs with
    | [ testing; waveforms; editor ] ->
      Option.equal String.equal testing.preset (Some "testing")
      && Option.equal String.equal waveforms.preset (Some "waveforms")
      && Workspace_id.equal editor.id Editor.workspace_id
    | _ -> false
  ;;

  let clock_upgrade snapshot ~window ~replacement =
    let no_clocks (s, id) =
      not (List.exists (owned s id) ~f:(fun tile -> String.equal tile.kind "fpga-clocks"))
    in
    match in_window snapshot window with
    | w :: _ when String.equal w.name "Overview" && fpga_preset_id w.preset ->
      let preset = Option.value_exn w.preset in
      let legacy = List.find_exn (Lazy.force legacy_fpga_definitions) ~f:(fun d ->
        String.equal d.key preset)
      in
      let unchanged =
        match origin snapshot w.id with
        | Some p when not p.policy_detached ->
          Workspace_config.Reference.equal p.reference (Builtin preset)
          && Workspace_config.Definition.equal p.definition legacy
          && List.equal Tile_id.equal (List.map p.tiles ~f:snd)
               (List.map (owned snapshot w.id) ~f:(fun tile -> tile.id))
          && (let expected =
                apply_fixture (Lazy.force initialized_stock)
                  (Instantiate_template { window = (List.hd_exn (Lazy.force initialized_stock).windows).id
                                        ; template = legacy.template })
              in
              matches_shape snapshot w (expected, (List.last_exn expected.workspaces).id))
        | Some _ when not (primary_asic snapshot w) -> false
        | Some _ | None ->
          let primary, standalone = Lazy.force stock_shapes in
          List.exists (primary @ standalone) ~f:(fun shape ->
            no_clocks shape && matches_shape snapshot w shape)
      in
      Option.some_if unchanged
        (Mutation.Restore_fpga_layout { workspace = w.id; definition = replacement preset })
    | _ -> None
  ;;

  let upgrade ?restore ?before ?retire ?(close = []) workspace =
    Mutation.Upgrade_fpga_overview { workspace; restore; before; retire; close }
  ;;

  let replacement kind =
    let preset = fpga_preset kind in
    preset, Definition.specs (Definition.of_spec (Stock.find preset))
  ;;

  let duplicate snapshot ~window ~kind ~personalized =
    let primary_shapes, duplicate_shapes = Lazy.force stock_shapes in
    match in_window snapshot window with
    | [ primary; testing; waveforms; editor; extra ]
      when Option.is_none snapshot.retired_fpga_overview
           && shared_tabs [ testing; waveforms; editor ]
           && primary_asic snapshot primary
           && not (personalized primary.id || personalized extra.id)
           && String.equal extra.name "FPGA Overview" && Option.is_none (origin snapshot extra.id)
           && List.exists primary_shapes ~f:(matches_shape snapshot primary)
           && List.exists duplicate_shapes ~f:(matches_shape snapshot extra) ->
      let restore = Option.some_if (not (fpga_preset_id primary.preset)) (replacement kind) in
      Some (upgrade ?restore ~retire:extra.id primary.id, primary.id)
    | _ -> None
  ;;

  let explicit ?(retire_stock_tabs = true) snapshot ~window ~kind ~personalized =
    let duplicate =
      if retire_stock_tabs then duplicate snapshot ~window ~kind ~personalized else None
    in
    match duplicate with
    | Some (mutation, id) -> Some (mutation, Some id)
    | None ->
      let primary_shapes, duplicate_shapes = Lazy.force stock_shapes in
      match in_window snapshot window with
      | primary :: _
        when primary_asic snapshot primary && not (personalized primary.id)
             && Option.equal String.equal primary.preset (Some "overview")
             && List.exists primary_shapes ~f:(matches_shape snapshot primary) ->
        (* Retire the chip-only companion tabs only on an exact stock desk. *)
        let close =
          (if retire_stock_tabs then Option.value (stock_asic_tabs snapshot) ~default:[] else [])
          |> List.filter ~f:(fun id -> not (Workspace_id.equal id primary.id) && not (personalized id))
        in
        Some (upgrade ~restore:(replacement kind) ~close primary.id, Some primary.id)
      | [ first; waveforms; editor; extra ]
        when shared_tabs [ first; waveforms; editor ]
              && Option.is_none snapshot.retired_fpga_overview
              && String.equal extra.name "FPGA Overview" && fpga_preset_id extra.preset
              && Option.is_none (origin snapshot extra.id) && not (personalized extra.id)
              && not (List.exists snapshot.workspaces ~f:(fun w ->
                Window_id.equal w.window window && w.closed && fpga_preset_id w.preset))
              && List.exists duplicate_shapes ~f:(matches_shape snapshot extra) ->
        Some (upgrade ~before:first.id extra.id, Some extra.id)
      | (first :: _ as tabs)
        when shared_tabs tabs
             && not (List.exists snapshot.workspaces ~f:(fun w ->
               Window_id.equal w.window window && fpga_preset_id w.preset)) ->
        let template = { (Stock.find (fpga_preset kind)).template with name = "Overview" } in
        Some (Insert_fpga_overview { window; template; before = first.id }, None)
      | _ -> None
  ;;
end

let starters =
  List.concat_map stock_config.windows ~f:(fun window ->
    List.map window.Workspace_config.Window.workspaces ~f:(fun instance ->
      match instance.Workspace_config.Instance.definition with
      | Builtin key -> find key |> Option.value_exn
      | Custom _ -> failwith "Stock startup instances must reference built-ins"))
;;

(** Safe after Get, after import, on reconnect, and concurrently from multiple clients.
    The service atomically persists both defaults and their completion marker. *)
let bootstrap =
  Silver_protocol.Workspace.Operation.Bootstrap
    (List.map starters ~f:(fun d ->
       (builtins d.Definition.id |> Or_error.ok_exn).template))
;;

(** Fresh sessions consume the actual shipped window composition, rather than reducing it
    to Bootstrap's two legacy placeholder arrangements. Bootstrap is retained only for
    unfinished legacy sessions whose live state must be preserved. *)
let startup_operation ?selected (snapshot : Workspace.Snapshot.t) =
  if snapshot.configuration_pending
  then
    Some
      (Workspace.Operation.Initialize_config (Option.value selected ~default:stock_config))
  else if not snapshot.defaults_initialized
  then Some bootstrap
  else None
;;

let for_arrangement (w : Silver_protocol.Workspace.Arrangement.t) =
  Option.bind w.preset ~f:find
;;

(** Machine-readable S-expression; the Python seeder consumes this directly. *)
let export_sexp () = [%sexp (all : Definition.t list)]

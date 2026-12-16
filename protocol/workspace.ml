(** Authoritative project-session state, independent of provider files and client
    navigation. IDs survive restart. [revision] orders all accepted mutations; context
    [selection_revision] orders selection within one context. Clients must capture both
    context identity and revision for queries, and discard responses whose
    binding/selection no longer matches. Requested geometry is persisted; dimensions,
    clamping, focus, browsing/filter/scroll and active workspace are local.

    RPC: validate instance/project before passing [operation] to the workspace service
    with a stable root/environment project key. [Get] also bootstraps a session with
    Overview, Timing and Editor linked to Main. *)
open! Core

module Session_id = Id.Make (struct
    let module_name = "Workspace.Session_id"
  end)

module Window_id = Id.Make (struct
    let module_name = "Workspace.Window_id"
  end)

module Workspace_id = Id.Make (struct
    let module_name = "Workspace.Workspace_id"
  end)

module Editor = struct
  (** The built-in project's Editor arrangement, independent of its label, window,
      order, or open/closed state. IDs assigned by the registry use a numeric suffix
      and cannot collide with this reserved ID. *)
  let workspace_id = Workspace_id.of_string "workspace-editor"
  let preset = Workspace_config.editor_preset
  let tile_kind = Workspace_config.editor_tile_kind
end

module Tile_id = Id.Make (struct
    let module_name = "Workspace.Tile_id"
  end)

module Context_id = Id.Make (struct
    let module_name = "Workspace.Context_id"
  end)

module Geometry = struct
  type t =
    { x : int
    ; y : int
    ; width : int
    ; height : int
    }
  [@@deriving bin_io, compare, equal, sexp]
end

module Binding = struct
  (** A pinned run remains a live provider reference, not a frozen result. Missing
      provider runs must be displayed unavailable; never substitute another run. *)
  type t =
    | Follow
    | Pin_run of Run_ref.t
  [@@deriving bin_io, compare, equal, sexp]
end

module Context = struct
  type t =
    { id : Context_id.t
    ; name : string
    ; selected_run : Run_ref.t option
      (* Immutable seed at detach, not the current selection. The ASIC service
          persists subsequent picks under this context's stable ID. *)
    ; initial_launch_target : Asic.Chip_target.t option [@sexp.option]
    ; selection_revision : int
    }
  [@@deriving bin_io, compare, equal, sexp]
end

module Window = struct
  type t =
    { id : Window_id.t
    ; name : string
    }
  [@@deriving bin_io, compare, equal, sexp]
end

module Arrangement = struct
  type t =
    { id : Workspace_id.t
    ; window : Window_id.t
    ; name : string
    ; context : Context_id.t
    ; binding_revision : int
    ; zoomed_tile : Tile_id.t option
    ; preset : string option [@sexp.default None]
    ; closed : bool [@sexp.default false]
    }
  [@@deriving bin_io, compare, equal, sexp]

  (** Infer only when the field is absent on disk. Explicit [None] denotes a custom
      arrangement; renaming a migrated arrangement never re-runs name inference. *)
  let t_of_sexp sexp =
    let value = t_of_sexp sexp in
    let present =
      match sexp with
      | Sexp.List fields ->
        List.exists fields ~f:(function
          | Sexp.List (Sexp.Atom "preset" :: _) -> true
          | _ -> false)
      | _ -> false
    in
    if present
    then value
    else
      { value with
        preset =
          (match value.name with
           | "Overview" -> Some "overview"
           | "Timing" -> Some "timing"
           | "Testing" -> Some "testing"
           | _ -> None)
      }
  ;;
end

module Tile = struct
  (** [kind] is an extensible view identifier, e.g. "run-selector". List order determines
      tile order; geometry is in client-interpreted layout cells. *)
  type t =
    { id : Tile_id.t
    ; workspace : Workspace_id.t
    ; kind : string
    ; binding : Binding.t
    ; hidden : bool
    ; requested_geometry : Geometry.t
    }
  [@@deriving bin_io, compare, equal, sexp]
end

module Config_window = struct
  type t =
    { config_id : string
    ; window_key : string
    ; window : Window_id.t
    }
  [@@deriving bin_io, compare, equal, sexp]
end

module Config_workspace = struct
  (** Definition policy is frozen on first application. Additive reapply appends new tile
      keys/defaults, but never rewrites existing policy or live state. Mappings describe
      origin, even when users move a workspace or tile elsewhere. [policy_detached] is set
      by explicit built-in Restore, including Restore of the same preset. Clients must
      ignore frozen layout/presentation when it is true and use the live arrangement's
      preset instead. Identity/key mappings remain authoritative for deduplication;
      additive apply never reattaches policy. *)
  type t =
    { config_id : string
    ; window_key : string
    ; workspace_key : string
    ; workspace : Workspace_id.t
    ; reference : Workspace_config.Reference.t
    ; definition : Workspace_config.Definition.t
    ; tiles : (string * Tile_id.t) list
    ; policy_detached : bool [@sexp.default false]
    }
  [@@deriving bin_io, compare, equal, sexp]
end

module Snapshot = struct
  type t =
    { schema_version : int
    ; session_id : Session_id.t
    ; revision : int
    ; next_id : int
    ; main_context : Context_id.t
    ; contexts : Context.t list
    ; windows : Window.t list
    ; workspaces : Arrangement.t list
    ; tiles : Tile.t list
        (* Missing on legacy disk snapshots means initialized, including sparse
           revision-zero arrangements. Only [initial] explicitly opts into caller-supplied
           defaults. *)
    ; defaults_initialized : bool [@sexp.default true]
    ; configuration_pending : bool [@sexp.default false]
    ; config_windows : Config_window.t list [@sexp.default []]
    ; config_workspaces : Config_workspace.t list [@sexp.default []]
    ; retired_fpga_overview : Workspace_id.t option [@sexp.option]
      (* A deliberate Reopen must survive the next FPGA layout check. *)
    }
  [@@deriving bin_io, compare, equal, sexp]
end

let append_default_editor ?name (s : Snapshot.t) ~window ~binding_revision =
  if List.exists s.workspaces ~f:(fun w -> Workspace_id.equal w.id Editor.workspace_id)
  then s
  else (
    let window, windows =
      match window, s.windows with
      | Some id, _ -> id, s.windows
      | None, primary :: _ -> primary.id, s.windows
      | None, [] ->
        let id = Window_id.of_string "window-editor" in
        id, [ { Window.id; name = "Main" } ]
    in
    let template = Workspace_config.editor_definition.template in
    let arrangement : Arrangement.t =
      { id = Editor.workspace_id
      ; window
      ; name = Option.value name ~default:template.name
      ; context = s.main_context
      ; binding_revision
      ; zoomed_tile = None
      ; preset = template.preset
      ; closed = false
      }
    in
    let tiles =
      List.map template.views ~f:(fun view ->
        let geometry = view.geometry in
        { Tile.id = Tile_id.of_string ("tile-default-editor-" ^ view.kind)
        ; workspace = arrangement.id
        ; kind = view.kind
        ; binding = Follow
        ; hidden = view.hidden
        ; requested_geometry =
            { x = geometry.x; y = geometry.y; width = geometry.width; height = geometry.height }
        })
    in
    { s with windows; workspaces = s.workspaces @ [ arrangement ]; tiles = s.tiles @ tiles })
;;

module Mutation = struct
  let close_workspaces_capability = "workspace-close-many"
  let primary_fpga_overview_capability = "workspace-primary-fpga-overview"
  let fpga_layout_definition_capability = "workspace-fpga-layout-definition"

  type t =
    | Select_run of
        { workspace : Workspace_id.t
        ; context : Context_id.t
        ; expected_selection_revision : int
        ; run : Run_ref.t option
        }
    | Make_independent of Workspace_id.t
    | Link_context of
        { workspace : Workspace_id.t
        ; context : Context_id.t
        }
    | Rename_context of
        { context : Context_id.t
        ; name : string
        }
    | Create_window of { name : string }
    | Create_workspace of
        { window : Window_id.t
        ; name : string
        ; context : Context_id.t
        }
    | Rename_workspace of
        { workspace : Workspace_id.t
        ; name : string
        }
    | Move_workspace of
        { workspace : Workspace_id.t
        ; window : Window_id.t
        }
    | Create_tile of
        { workspace : Workspace_id.t
        ; kind : string
        ; geometry : Geometry.t
        }
    | Set_tile_binding of
        { tile : Tile_id.t
        ; binding : Binding.t
        }
    | Set_tile_hidden of
        { tile : Tile_id.t
        ; hidden : bool
        }
    | Move_tile of
        { tile : Tile_id.t
        ; workspace : Workspace_id.t
        }
    | Resize_tile of
        { tile : Tile_id.t
        ; geometry : Geometry.t
        }
    | Reorder_tile of
        { tile : Tile_id.t
        ; before : Tile_id.t option
        }
    | Set_zoom of
        { workspace : Workspace_id.t
        ; tile : Tile_id.t option
        }
    | Instantiate_template of
        { window : Window_id.t
        ; template : Workspace_template.t
        }
    | Apply_preset of
        { workspace : Workspace_id.t
        ; preset : string
        ; tiles : (string * Geometry.t) list
        }
    | Reset_arrangement of
        { workspace : Workspace_id.t
        ; preset : string
        ; tiles : (string * Geometry.t) list
        }
    | Restore_default_layout of
        { workspace : Workspace_id.t
        ; preset : string
        ; tiles : (string * Geometry.t) list
        }
    | Apply_config of Workspace_config.Resolved.t
    | Reorder_workspace of
        { workspace : Workspace_id.t
        ; before : Workspace_id.t option
        }
    | Close_separate_investigation of Workspace_id.t
    | Detach_with_target of Workspace_id.t * Asic.Chip_target.t
    (** Delete a custom arrangement and its currently owned tiles. Contexts and
        provider data are not owned by an arrangement. *)
    | Delete_workspace of Workspace_id.t
    (** Hide/restore an arrangement without changing ownership, order or bindings. *)
    | Close_workspace of Workspace_id.t
    | Reopen_workspace of Workspace_id.t
    | Close_workspaces of Workspace_id.t list
    | Upgrade_fpga_overview of
        { workspace : Workspace_id.t
        ; restore : (string * (string * Geometry.t) list) option
        ; before : Workspace_id.t option
        ; retire : Workspace_id.t option
        ; close : Workspace_id.t list
        }
    | Insert_fpga_overview of
        { window : Window_id.t
        ; template : Workspace_template.t
        ; before : Workspace_id.t
        }
    | Restore_fpga_layout of
        { workspace : Workspace_id.t
        ; definition : Workspace_config.Definition.t
        }
  [@@deriving bin_io, compare, equal, sexp]
end

module Operation = struct
  (** Every mutation is compare-and-swap against the complete snapshot. A conflict
      requires [Get] and deliberate retry; it must not silently retarget selection.
      [Bootstrap] is instead an atomic initialize-once operation: it needs no captured
      revision, advances revision once on completion, and subsequent calls are no-ops.
      [Initialize_config] atomically replaces only untouched [Get] placeholders; all
      accepted mutations and Bootstrap consume that opportunity. Existing and legacy
      sessions win. Even no-op initialization validates the supplied config.
      [Mutate (Apply_config ...)] is revision-checked additive application: origin keys
      deduplicate objects even after live moves/renames. Existing references, policy and
      live edits win; only missing keys are instantiated. Removed keys remain live.
      Callers supply portable definitions; no renderer dependency. *)
  type t =
    | Get
    | Bootstrap of Workspace_template.t list
    | Mutate of
        { expected_revision : int
        ; mutation : Mutation.t
        }
    | Initialize_config of Workspace_config.Resolved.t
  [@@deriving bin_io, compare, equal, sexp]
end

module Request = struct
  type t =
    { instance_id : V1.Daemon_instance_id.t
    ; project : Project_id.t
    ; operation : Operation.t
    }
  [@@deriving bin_io, compare, equal, sexp]
end

module Response = struct
  type t = (Snapshot.t, V1.Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
end

let schema_version = 1

exception Invalid_state of V1.Error.t

let reject kind message = raise (Invalid_state (V1.Error.create kind message))
let require condition message = if not condition then reject Invalid_request message

let find values ~f what =
  match List.find values ~f with
  | Some value -> value
  | None -> reject Not_found ("Missing workspace registry reference: " ^ what)
;;

let context (s : Snapshot.t) id =
  find s.contexts ~f:(fun c -> Context_id.equal c.Context.id id) "context"
;;

let workspace (s : Snapshot.t) id =
  find s.workspaces ~f:(fun w -> Workspace_id.equal w.Arrangement.id id) "workspace"
;;

(** Open arrangements in registry order across all windows. *)
let open_workspaces (s : Snapshot.t) =
  List.filter s.workspaces ~f:(fun w -> not w.closed)
;;

(** Missing and closed IDs are both unavailable for open-workspace navigation. *)
let is_workspace_open (s : Snapshot.t) id =
  List.exists s.workspaces ~f:(fun w -> Workspace_id.equal w.id id && not w.closed)
;;

let window (s : Snapshot.t) id =
  find s.windows ~f:(fun w -> Window_id.equal w.Window.id id) "window"
;;

let tile (s : Snapshot.t) id =
  find s.tiles ~f:(fun t -> Tile_id.equal t.Tile.id id) "tile"
;;

let protect f =
  try Ok (f ()) with
  | Invalid_state error -> Error error
;;

let valid_geometry (g : Geometry.t) =
  require
    (g.x >= 0 && g.y >= 0 && g.width > 0 && g.height > 0)
    "Requested geometry requires nonnegative position and positive size"
;;

let valid_name name = require (not (String.is_empty (String.strip name))) "Empty name"

let valid_run (run : Run_ref.t) =
  valid_name (Backend_id.to_string run.backend);
  valid_name run.id
;;

let valid_template template =
  match Workspace_template.validate template with
  | Ok () -> ()
  | Error error -> reject Invalid_request (Error.to_string_hum error)
;;

let valid_resolved config =
  match Workspace_config.Resolved.encode config with
  | Ok _ -> ()
  | Error error -> reject Invalid_request (Error.to_string_hum error)
;;

let validate (s : Snapshot.t) =
  protect (fun () ->
    require (s.schema_version = schema_version) "Unsupported workspace snapshot schema";
    require (s.revision >= 0 && s.next_id > 0) "Invalid registry revision/ID counter";
    valid_name (Session_id.to_string s.session_id);
    let unique ids =
      List.iter ids ~f:valid_name;
      require
        (List.length (List.dedup_and_sort ids ~compare:String.compare) = List.length ids)
        "Duplicate registry identity"
    in
    unique (List.map s.contexts ~f:(fun c -> Context_id.to_string c.Context.id));
    unique (List.map s.windows ~f:(fun w -> Window_id.to_string w.Window.id));
    unique (List.map s.workspaces ~f:(fun w -> Workspace_id.to_string w.Arrangement.id));
    unique (List.map s.tiles ~f:(fun t -> Tile_id.to_string t.Tile.id));
    ignore (context s s.main_context : Context.t);
    List.iter s.contexts ~f:(fun c ->
      valid_name c.name;
      Option.iter c.initial_launch_target ~f:(fun t ->
        List.iter [ t.chip; t.variant ] ~f:(fun id ->
          require (not (String.is_empty id) && String.length id <= 256)
            "Invalid initial chip/variant"));
      Option.iter c.selected_run ~f:valid_run;
      require
        (c.selection_revision >= 0 && c.selection_revision <= s.revision)
        "Invalid context selection revision");
    List.iter s.windows ~f:(fun w -> valid_name w.name);
    List.iter s.workspaces ~f:(fun w ->
      valid_name w.name;
      Option.iter w.preset ~f:valid_name;
      ignore (window s w.window : Window.t);
      ignore (context s w.context : Context.t);
      require
        (w.binding_revision >= 0 && w.binding_revision <= s.revision)
        "Invalid workspace binding revision";
      Option.iter w.zoomed_tile ~f:(fun id ->
        let t = tile s id in
        require
          (Workspace_id.equal t.workspace w.id && not t.hidden)
          "Zoom must reference a visible tile in the workspace"));
    List.iter s.tiles ~f:(fun t ->
      valid_name t.kind;
      (match t.binding with
       | Follow -> ()
       | Pin_run run -> valid_run run);
      ignore (workspace s t.workspace : Arrangement.t);
      valid_geometry t.requested_geometry);
    unique
      (List.map s.config_windows ~f:(fun p ->
         Sexp.to_string [%sexp (p.config_id : string), (p.window_key : string)]));
    unique (List.map s.config_windows ~f:(fun p -> Window_id.to_string p.window));
    List.iter s.config_windows ~f:(fun p ->
      require
        (Workspace_config.valid_key p.config_id && Workspace_config.valid_key p.window_key)
        "Invalid configuration window provenance";
      ignore (window s p.window : Window.t));
    unique
      (List.map s.config_workspaces ~f:(fun p ->
         Sexp.to_string
           [%sexp
             (p.config_id : string), (p.window_key : string), (p.workspace_key : string)]));
    unique (List.map s.config_workspaces ~f:(fun p -> Workspace_id.to_string p.workspace));
    unique
      (List.concat_map s.config_workspaces ~f:(fun p ->
         List.map p.tiles ~f:(fun (_, id) -> Tile_id.to_string id)));
    List.iter s.config_workspaces ~f:(fun p ->
      require
        (Workspace_config.valid_key p.workspace_key)
        "Invalid workspace authoring key";
      require
        (List.exists s.config_windows ~f:(fun w ->
           String.equal w.config_id p.config_id && String.equal w.window_key p.window_key))
        "Missing configuration window provenance";
      ignore (workspace s p.workspace : Arrangement.t);
      let key, builtin =
        match p.reference with
        | Builtin key -> key, true
        | Custom key -> key, false
      in
      require
        (String.equal key p.definition.key
         && (if builtin
             then Workspace_config.is_builtin key
             else Workspace_config.custom_key_allowed key)
         && Option.equal
              String.equal
              p.definition.template.preset
              (if builtin then Some key else None))
        "Invalid definition provenance";
      (match Workspace_config.validate_definition p.definition with
       | Ok () -> ()
       | Error error -> reject Invalid_request (Error.to_string_hum error));
      require
        (List.equal
           String.equal
           (List.map p.tiles ~f:fst)
           (List.map p.definition.tiles ~f:(fun t -> t.Workspace_config.Tile.key)))
        "Definition tile mapping mismatch";
      List.iter p.tiles ~f:(fun (_, id) -> ignore (tile s id : Tile.t))))
;;

(** Disk upgrade only. Do not infer Editor from a display name/preset, reopen it if
    closed, or rebuild any existing arrangement. Ordinary mutations cannot allocate
    its reserved workspace/tile IDs. A persisted upgrade advances the CAS revision. *)
let migrate_default_editor (s : Snapshot.t) =
  let with_editor = append_default_editor s ~window:None ~binding_revision:0 in
  if phys_equal with_editor s
  then Ok s
  else
    Result.bind
      (protect (fun () ->
         require (s.revision < Int.max_value) "Snapshot revision exhausted";
         { with_editor with revision = s.revision + 1 }))
      ~f:(fun next -> Result.map (validate next) ~f:(fun () -> next))
;;

(** Pure initial template. The caller supplies a globally unique session seed, once, and
    persists it. No provider run is chosen implicitly. *)
let initial ~session_id : Snapshot.t =
  let main_context = Context_id.of_string "context-1" in
  let window = Window_id.of_string "window-2" in
  let overview = Workspace_id.of_string "workspace-3" in
  let timing = Workspace_id.of_string "workspace-4" in
  let arrangement id name : Arrangement.t =
    { id
    ; window
    ; name
    ; context = main_context
    ; binding_revision = 0
    ; zoomed_tile = None
    ; preset = Some (String.lowercase name)
    ; closed = false
    }
  in
  let selector id workspace width height : Tile.t =
    { id = Tile_id.of_string id
    ; workspace
    ; kind = "run-selector"
    ; binding = Follow
    ; hidden = false
    ; requested_geometry = { x = 0; y = 0; width; height }
    }
  in
  let legacy : Snapshot.t =
  { schema_version
  ; session_id
  ; revision = 0
  ; defaults_initialized = false
  ; configuration_pending = true
  ; config_windows = []
  ; config_workspaces = []
  ; retired_fpga_overview = None
  ; next_id = 7
  ; main_context
  ; contexts =
      [ { id = main_context; name = "Main"; selected_run = None; initial_launch_target = None; selection_revision = 0 }
      ]
  ; windows = [ { id = window; name = "Primary" } ]
  ; workspaces = [ arrangement overview "Overview"; arrangement timing "Timing" ]
  ; tiles = [ selector "tile-5" overview 80 20; selector "tile-6" timing 40 8 ]
  }
  in
  append_default_editor legacy ~window:(Some window) ~binding_revision:0
;;

let update_workspace (s : Snapshot.t) id ~f =
  ignore (workspace s id : Arrangement.t);
  { s with
    workspaces =
      List.map s.workspaces ~f:(fun w -> if Workspace_id.equal w.id id then f w else w)
  }
;;

let update_tile (s : Snapshot.t) id ~f =
  ignore (tile s id : Tile.t);
  { s with
    tiles = List.map s.tiles ~f:(fun t -> if Tile_id.equal t.id id then f t else t)
  }
;;

let clear_zoom (s : Snapshot.t) id =
  { s with
    workspaces =
      List.map s.workspaces ~f:(fun w ->
        if Option.equal Tile_id.equal w.zoomed_tile (Some id)
        then { w with zoomed_tile = None }
        else w)
  }
;;

let allocate (s : Snapshot.t) prefix =
  let used =
    List.map s.contexts ~f:(fun c -> Context_id.to_string c.id)
    @ List.map s.windows ~f:(fun w -> Window_id.to_string w.id)
    @ List.map s.workspaces ~f:(fun w -> Workspace_id.to_string w.id)
    @ List.map s.tiles ~f:(fun t -> Tile_id.to_string t.id)
  in
  let rec loop n =
    require (n < Int.max_value) "Registry identity counter exhausted";
    let id = prefix ^ "-" ^ Int.to_string n in
    if List.mem used id ~equal:String.equal then loop (n + 1) else id, n + 1
  in
  let id, next_id = loop s.next_id in
  id, { s with next_id }
;;

(** Export only the ordered layout. Pins, selections, context identities and zoom never
    cross this boundary. Import always creates a new Main-linked workspace. *)
let export_template ?name (s : Snapshot.t) id =
  Result.bind (validate s) ~f:(fun () ->
    protect (fun () ->
      let w = workspace s id in
      let template : Workspace_template.t =
        { version = Workspace_template.version
        ; name = Option.value name ~default:w.name
        ; preset = w.preset
        ; views =
            List.filter_map s.tiles ~f:(fun t ->
              if not (Workspace_id.equal t.workspace id)
              then None
              else (
                let g = t.requested_geometry in
                Some
                  { Workspace_template.View.kind = t.kind
                  ; hidden = t.hidden
                  ; geometry = { x = g.x; y = g.y; width = g.width; height = g.height }
                  }))
        }
      in
      valid_template template;
      template))
;;

let apply_config (s : Snapshot.t) (config : Workspace_config.Resolved.t) =
  valid_resolved config;
  List.fold config.windows ~init:s ~f:(fun s configured_window ->
    let window_id, s =
      match
        List.find s.config_windows ~f:(fun p ->
          String.equal p.config_id config.id
          && String.equal p.window_key configured_window.key)
      with
      | Some p -> p.window, s
      | None ->
        let fresh, s = allocate s "window" in
        let id = Window_id.of_string fresh in
        ( id
        , { s with
            windows = s.windows @ [ { Window.id; name = configured_window.name } ]
          ; config_windows =
              s.config_windows
              @ [ { Config_window.config_id = config.id
                  ; window_key = configured_window.key
                  ; window = id
                  }
                ]
          } )
    in
    List.fold configured_window.workspaces ~init:s ~f:(fun s instance ->
      if Workspace_config.is_stock_editor_instance
           ~config_id:config.id ~window_key:configured_window.key instance
      then
        append_default_editor
          ~name:instance.name s ~window:(Some window_id) ~binding_revision:s.revision
      else (
      let definition_key =
        match instance.Workspace_config.Instance.definition with
        | Builtin key | Custom key -> key
      in
      let definition =
        List.find_exn config.definitions ~f:(fun d ->
          String.equal d.Workspace_config.Definition.key definition_key)
      in
      let existing =
        List.find s.config_workspaces ~f:(fun p ->
          String.equal p.config_id config.id
          && String.equal p.window_key configured_window.key
          && String.equal p.workspace_key instance.key)
      in
      let provenance, s =
        match existing with
        | Some p ->
          (* Changing the reference under an existing key is a reset request, not additive
             application. Keep the original instance in its entirety. *)
          p, s
        | None ->
          let fresh, s = allocate s "workspace" in
          let id = Workspace_id.of_string fresh in
          ( { Config_workspace.config_id = config.id
            ; window_key = configured_window.key
            ; workspace_key = instance.key
            ; workspace = id
            ; reference = instance.definition
            ; definition =
                { definition with
                  tiles = []
                ; template = { definition.template with views = [] }
                ; layout = None
                }
            ; tiles = []
            ; policy_detached = false
            }
          , { s with
              workspaces =
                s.workspaces
                @ [ { Arrangement.id
                    ; window = window_id
                    ; name = instance.name
                    ; context = s.main_context
                    ; binding_revision = s.revision
                    ; zoomed_tile = None
                    ; preset = definition.template.preset
                    ; closed = false
                    }
                  ]
            } )
      in
      let compatible =
        Workspace_config.Reference.equal provenance.reference instance.definition
      in
      let provenance, s =
        if not compatible
        then provenance, s
        else
          List.fold
            (List.zip_exn definition.tiles definition.template.views)
            ~init:(provenance, s)
            ~f:(fun (p, s) (keyed, view) ->
              if List.Assoc.mem
                   p.tiles
                   keyed.Workspace_config.Tile.key
                   ~equal:String.equal
              then p, s
              else (
                let fresh, s = allocate s "tile" in
                let id = Tile_id.of_string fresh in
                let g = view.Workspace_template.View.geometry in
                ( { p with
                    tiles = p.tiles @ [ keyed.key, id ]
                  ; definition =
                      { p.definition with
                        tiles = p.definition.tiles @ [ keyed ]
                      ; template =
                          { p.definition.template with
                            views = p.definition.template.views @ [ view ]
                          }
                      }
                  }
                , { s with
                    tiles =
                      s.tiles
                      @ [ { Tile.id
                          ; workspace = p.workspace
                          ; kind = view.kind
                          ; binding = Follow
                          ; hidden = view.hidden
                          ; requested_geometry =
                              { x = g.x; y = g.y; width = g.width; height = g.height }
                          }
                        ]
                  } )))
      in
      let provenance =
        if Option.is_none existing
        then
          { provenance with
            definition = { provenance.definition with layout = definition.layout }
          }
        else provenance
      in
      { s with
        config_workspaces =
          (match existing with
           | None -> s.config_workspaces @ [ provenance ]
           | Some _ ->
             List.map s.config_workspaces ~f:(fun p ->
               if Workspace_id.equal p.workspace provenance.workspace
               then provenance
                else p))
       })))
;;

let has_other_open_workspace (s : Snapshot.t) (w : Arrangement.t) =
  List.exists s.workspaces ~f:(fun other ->
    (not other.closed)
    && Window_id.equal other.window w.window
    && not (Workspace_id.equal other.id w.id))
;;

let is_separate_investigation (w : Arrangement.t) =
  String.is_prefix w.name ~prefix:"Timing · captured "
;;

let remove_workspace (s : Snapshot.t) id =
  let owns (tile : Tile.t) = Workspace_id.equal tile.workspace id in
  let removed =
    List.filter_map s.tiles ~f:(fun tile -> Option.some_if (owns tile) tile.id)
    |> Tile_id.Set.of_list
  in
  { s with
    workspaces = List.filter s.workspaces ~f:(fun w -> not (Workspace_id.equal w.id id))
  ; tiles = List.filter s.tiles ~f:(fun tile -> not (owns tile))
  ; config_workspaces =
      List.filter_map s.config_workspaces ~f:(fun origin ->
        if Workspace_id.equal origin.workspace id
        then None
        else if not (List.exists origin.tiles ~f:(fun (_, id) -> Set.mem removed id))
        then Some origin
        else (
          (* An authored tile may have been moved here from another arrangement.
             Remove its live mapping and its frozen definition entry together. *)
          let tiles =
            List.filter origin.tiles ~f:(fun (_, id) -> not (Set.mem removed id))
          in
          let keep = String.Set.of_list (List.map tiles ~f:fst) in
          let definition = origin.definition in
          let definition_tiles, views =
            List.zip_exn definition.tiles definition.template.views
            |> List.filter ~f:(fun (tile, _) -> Set.mem keep tile.Workspace_config.Tile.key)
            |> List.unzip
          in
          let rec prune (tree : Workspace_config.Tree.t) =
            let open Workspace_config.Tree in
            let group children ~f =
              Option.some_if (not (List.is_empty children)) (f children)
            in
            match tree with
            | Leaf { tile; _ } -> Option.some_if (Set.mem keep tile) tree
            | Stack children ->
              group (List.filter_map children ~f:prune) ~f:(fun ts -> Stack ts)
            | Columns children ->
              group (List.filter_map children ~f:prune) ~f:(fun ts -> Columns ts)
            | Weighted_columns children ->
              group
                (List.filter_map children ~f:(fun (weight, t) ->
                   Option.map (prune t) ~f:(fun t -> weight, t)))
                ~f:(fun ts -> Weighted_columns ts)
            | Narrow t -> Option.map (prune t) ~f:(fun t -> Narrow t)
          in
          Some
            { origin with
              tiles
            ; definition =
                { definition with
                  tiles = definition_tiles
                ; template = { definition.template with views }
                ; layout = Option.bind definition.layout ~f:prune
                }
            }))
  }
;;

let close_workspace (s : Snapshot.t) id =
  let w = workspace s id in
  require (not w.closed) "Workspace is already closed";
  require (has_other_open_workspace s w) "Cannot close the last open workspace in a window";
  update_workspace s id ~f:(fun w -> { w with closed = true })
;;

let restore_layout_tiles (s : Snapshot.t) id ~preset ~unavailable tiles =
  valid_name preset;
  require (not (List.is_empty tiles)) "Empty default layout definition";
  List.iter tiles ~f:(fun (kind, geometry, _) ->
    valid_name kind;
    valid_geometry geometry);
  ignore (workspace s id : Arrangement.t);
  let claimed, s =
    List.fold tiles ~init:([], s) ~f:(fun (claimed, s) (kind, geometry, hidden) ->
      match
        List.find s.tiles ~f:(fun t ->
          Workspace_id.equal t.workspace id
          && String.equal t.kind kind
          && not (Set.mem unavailable t.id)
          && not (List.mem claimed t.id ~equal:Tile_id.equal))
      with
      | Some t ->
        ( t.id :: claimed
        , update_tile s t.id ~f:(fun t -> { t with hidden; requested_geometry = geometry }) )
      | None ->
        let fresh, s = allocate s "tile" in
        let tile_id = Tile_id.of_string fresh in
        ( tile_id :: claimed
        , { s with
            tiles =
              s.tiles
              @ [ { Tile.id = tile_id
                  ; workspace = id
                  ; kind
                  ; binding = Follow
                  ; hidden
                  ; requested_geometry = geometry
                  }
                ]
          } ))
  in
  let s =
    { s with
      tiles =
        List.map s.tiles ~f:(fun t ->
          if Workspace_id.equal t.workspace id && not (List.mem claimed t.id ~equal:Tile_id.equal)
          then { t with hidden = true }
          else t)
    }
  in
  update_workspace s id ~f:(fun w -> { w with preset = Some preset; zoomed_tile = None }),
  List.rev claimed
;;

let rec apply_mutation (s : Snapshot.t) (mutation : Mutation.t) =
  match mutation with
  | Apply_config config -> apply_config { s with defaults_initialized = true } config
  | Select_run { workspace = id; context = context_id; expected_selection_revision; run }
    ->
    let w = workspace s id in
    let c = context s context_id in
    if (not (Context_id.equal w.context context_id))
       || c.selection_revision <> expected_selection_revision
    then reject Conflict "Stale context binding or selection revision";
    require (c.selection_revision < Int.max_value) "Selection revision exhausted";
    { s with
      contexts =
        List.map s.contexts ~f:(fun c ->
          if Context_id.equal c.id context_id
          then
            { c with selected_run = run; selection_revision = c.selection_revision + 1 }
          else c)
    }
  | (Make_independent id | Detach_with_target (id, _)) ->
    let w = workspace s id in
    let c = context s w.context in
    let fresh, s = allocate s "context" in
    let fresh = Context_id.of_string fresh in
    let s =
      { s with
        contexts =
          s.contexts
          @ [ { c with
                id = fresh
              ; name = w.name ^ " independent"
              ; selection_revision = 0
              ; initial_launch_target =
                  (match mutation with
                   | Detach_with_target (_, target) -> Some target
                   | _ -> None)
              }
            ]
      }
    in
    update_workspace s id ~f:(fun w ->
      { w with context = fresh; binding_revision = s.revision })
  | Link_context { workspace = id; context = context_id } ->
    ignore (context s context_id : Context.t);
    update_workspace s id ~f:(fun w ->
      { w with context = context_id; binding_revision = s.revision })
  | Rename_context { context = id; name } ->
    valid_name name;
    ignore (context s id : Context.t);
    { s with
      contexts =
        List.map s.contexts ~f:(fun c ->
          if Context_id.equal c.id id then { c with name } else c)
    }
  | Create_window { name } ->
    valid_name name;
    let id, s = allocate s "window" in
    { s with windows = s.windows @ [ { id = Window_id.of_string id; name } ] }
  | Create_workspace { window = window_id; name; context = context_id } ->
    valid_name name;
    ignore (window s window_id : Window.t);
    ignore (context s context_id : Context.t);
    let id, s = allocate s "workspace" in
    { s with
      workspaces =
        s.workspaces
        @ [ { id = Workspace_id.of_string id
            ; name
            ; window = window_id
            ; context = context_id
            ; binding_revision = s.revision
             ; zoomed_tile = None
             ; preset = None
             ; closed = false
            }
          ]
    }
  | Rename_workspace { workspace = id; name } ->
    valid_name name;
    update_workspace s id ~f:(fun w -> { w with name })
  | Move_workspace { workspace = id; window = window_id } ->
    ignore (window s window_id : Window.t);
    update_workspace s id ~f:(fun w -> { w with window = window_id })
  | Reorder_workspace { workspace = id; before } ->
    let w = workspace s id in
    Option.iter before ~f:(fun other ->
      let target = workspace s other in
      require (not (Workspace_id.equal id other)) "Cannot reorder before itself";
      require (Window_id.equal w.window target.window) "Reorder requires same window");
    let remaining =
      List.filter s.workspaces ~f:(fun w -> not (Workspace_id.equal w.id id))
    in
    let rec insert = function
      | [] -> [ w ]
      | next :: rest
        when Option.equal Workspace_id.equal before (Some next.Arrangement.id) ->
        w :: next :: rest
      | next :: rest -> next :: insert rest
    in
    { s with workspaces = insert remaining }
  | Close_workspace id -> close_workspace s id
  | Close_workspaces ids ->
    require (not (List.is_empty ids)) "No workspaces to close";
    List.fold ids ~init:s ~f:close_workspace
  | Upgrade_fpga_overview { workspace = id; restore; before; retire; close } ->
    let primary = workspace s id in
    require (not primary.closed) "The primary Overview is closed";
    List.iter close ~f:(fun other ->
      require (not (Workspace_id.equal id other)) "Cannot close the primary Overview";
      require (Window_id.equal primary.window (workspace s other).window)
        "Companion workspaces must belong to the same window");
    let s =
      match restore with
      | None -> s
      | Some (preset, tiles) ->
        apply_mutation s (Restore_default_layout { workspace = id; preset; tiles })
    in
    let s = update_workspace s id ~f:(fun w -> { w with name = "Overview" }) in
    let s =
      match before with
      | None -> s
      | Some _ -> apply_mutation s (Reorder_workspace { workspace = id; before })
    in
    let s = List.fold close ~init:s ~f:close_workspace in
    (match retire with
     | None -> s
     | Some duplicate ->
       require (Option.is_none s.retired_fpga_overview) "FPGA Overview was already retired";
       require (not (Workspace_id.equal id duplicate)) "Cannot retire the primary Overview";
       require (Window_id.equal primary.window (workspace s duplicate).window)
         "Both Overview tabs must belong to the same window";
       let s = close_workspace s duplicate in
       { s with retired_fpga_overview = Some duplicate })
  | Insert_fpga_overview { window; template; before } ->
    let s = apply_mutation s (Instantiate_template { window; template }) in
    let added = List.last_exn s.workspaces in
    apply_mutation s (Reorder_workspace { workspace = added.id; before = Some before })
  | Reopen_workspace id ->
    let w = workspace s id in
    require w.closed "Workspace is already open";
    update_workspace s id ~f:(fun w -> { w with closed = false })
  | Delete_workspace id ->
    let w = workspace s id in
    require
      (not (is_separate_investigation w))
      "Use Close_separate_investigation for a separate Timing investigation";
    require (Option.is_none w.preset) "Cannot delete a preset workspace";
    require
      (w.closed || has_other_open_workspace s w)
      "Cannot delete the last open workspace in a window";
    remove_workspace s id
  | Close_separate_investigation id ->
    let w = workspace s id in
    require
      (is_separate_investigation w)
      "Only an explicitly separate Timing investigation can be closed";
    (* The legacy startup presets have no configuration origin. Renaming one to
       the investigation prefix must not bypass its protection. *)
    require
      (not
         (List.exists (initial ~session_id:s.session_id).workspaces ~f:(fun original ->
            Workspace_id.equal original.id id)))
      "Cannot close a stock workspace as a separate investigation";
    require (not (Context_id.equal w.context s.main_context)) "Cannot close Main context";
    require
      (List.count s.workspaces ~f:(fun other -> Context_id.equal other.context w.context)
       = 1)
      "Investigation context is shared; unlink explicitly before closing";
    require
      (w.closed || has_other_open_workspace s w)
      "Cannot close the last open workspace in a window";
    require
      (not
         (List.exists s.config_workspaces ~f:(fun origin ->
            Workspace_id.equal origin.workspace id)))
      "Cannot close a configured workspace as a separate investigation";
    let s = remove_workspace s id in
    { s with
      contexts = List.filter s.contexts ~f:(fun c -> not (Context_id.equal c.id w.context))
    }
  | Create_tile { workspace = workspace_id; kind; geometry } ->
    ignore (workspace s workspace_id : Arrangement.t);
    valid_name kind;
    valid_geometry geometry;
    let id, s = allocate s "tile" in
    { s with
      tiles =
        s.tiles
        @ [ { id = Tile_id.of_string id
            ; workspace = workspace_id
            ; kind
            ; binding = Follow
            ; hidden = false
            ; requested_geometry = geometry
            }
          ]
    }
  | Set_tile_binding { tile = id; binding } ->
    update_tile s id ~f:(fun t -> { t with binding })
  | Set_tile_hidden { tile = id; hidden } ->
    let s = if hidden then clear_zoom s id else s in
    update_tile s id ~f:(fun t -> { t with hidden })
  | Move_tile { tile = id; workspace = workspace_id } ->
    ignore (workspace s workspace_id : Arrangement.t);
    let s = clear_zoom s id in
    update_tile s id ~f:(fun t -> { t with workspace = workspace_id })
  | Resize_tile { tile = id; geometry } ->
    valid_geometry geometry;
    update_tile s id ~f:(fun t -> { t with requested_geometry = geometry })
  | Reorder_tile { tile = id; before } ->
    let moved = tile s id in
    Option.iter before ~f:(fun before ->
      let target = tile s before in
      require (not (Tile_id.equal id before)) "Cannot reorder a tile before itself";
      require
        (Workspace_id.equal moved.workspace target.workspace)
        "Reorder requires same workspace");
    let others = List.filter s.tiles ~f:(fun t -> not (Tile_id.equal t.id id)) in
    let rec insert = function
      | [] -> [ moved ]
      | t :: rest when Option.equal Tile_id.equal before (Some t.Tile.id) ->
        moved :: t :: rest
      | t :: rest -> t :: insert rest
    in
    { s with tiles = insert others }
  | Set_zoom { workspace = id; tile = zoomed_tile } ->
    Option.iter zoomed_tile ~f:(fun tile_id ->
      let t = tile s tile_id in
      require
        (Workspace_id.equal t.workspace id && not t.hidden)
        "Zoom requires a visible tile in this workspace");
    update_workspace s id ~f:(fun w -> { w with zoomed_tile })
  | Instantiate_template { window = window_id; template } ->
    valid_template template;
    ignore (window s window_id : Window.t);
    let id, s = allocate s "workspace" in
    let id = Workspace_id.of_string id in
    let s =
      { s with
        workspaces =
          s.workspaces
          @ [ { id
              ; window = window_id
              ; name = template.name
              ; context = s.main_context
              ; binding_revision = s.revision
               ; zoomed_tile = None
               ; preset = template.preset
               ; closed = false
              }
            ]
      }
    in
    List.fold template.views ~init:s ~f:(fun s view ->
      let fresh, s = allocate s "tile" in
      let g = view.geometry in
      { s with
        tiles =
          s.tiles
          @ [ { id = Tile_id.of_string fresh
              ; workspace = id
              ; kind = view.kind
              ; binding = Follow
              ; hidden = view.hidden
              ; requested_geometry =
                  { x = g.x; y = g.y; width = g.width; height = g.height }
              }
            ]
      })
  | Restore_fpga_layout { workspace = id; definition } ->
    let preset = definition.key in
    require
      (List.mem [ "fpga-overview"; "fpga-ip-overview" ] preset ~equal:String.equal
       && Workspace_config.builtin_definition definition)
      "Expected an FPGA Overview definition";
    (match Workspace_config.validate_definition definition with
     | Ok () -> ()
     | Error error -> reject Invalid_request (Error.to_string_hum error));
    let tiles =
      List.map definition.template.views ~f:(fun view ->
        let g = view.geometry in
        view.kind, { Geometry.x = g.x; y = g.y; width = g.width; height = g.height }, view.hidden)
    in
    (* Moving a tile does not erase its original ownership. Keep those
       identities available to their original workspace rather than binding
       them to two different portable definitions. *)
    let unavailable =
      List.concat_map s.config_workspaces ~f:(fun p ->
        if Workspace_id.equal p.workspace id then [] else List.map p.tiles ~f:snd)
      |> Tile_id.Set.of_list
    in
    let s, claimed = restore_layout_tiles s id ~preset ~unavailable tiles in
    let reference = Workspace_config.Reference.Builtin preset in
    let tiles = List.map2_exn definition.tiles claimed ~f:(fun keyed id -> keyed.key, id) in
    let existing = List.find s.config_workspaces ~f:(fun p -> Workspace_id.equal p.workspace id) in
    (match existing with
     | Some _ ->
       { s with config_workspaces =
           List.map s.config_workspaces ~f:(fun p ->
             if Workspace_id.equal p.workspace id
             then { p with reference; definition; tiles; policy_detached = false }
             else p) }
     | None ->
       let window = (workspace s id).window in
       let unused_key used prefix =
         let rec choose n =
           let key = sprintf "%s-%d" prefix n in
           if used key then choose (n + 1) else key
         in
         choose 1
       in
       let origin, s =
         match List.find s.config_windows ~f:(fun p -> Window_id.equal p.window window) with
         | Some p -> p, s
         | None ->
           let config_id =
             unused_key
               (fun key -> List.exists s.config_windows ~f:(fun p -> String.equal p.config_id key))
               "fpga-layout"
           in
           let origin = { Config_window.config_id; window_key = "main"; window } in
           origin, { s with config_windows = s.config_windows @ [ origin ] }
       in
       let workspace_key =
         unused_key
           (fun key -> List.exists s.config_workspaces ~f:(fun p ->
              String.equal p.config_id origin.config_id
              && String.equal p.window_key origin.window_key && String.equal p.workspace_key key))
           "fpga-layout"
       in
       let provenance =
         { Config_workspace.config_id = origin.config_id
         ; window_key = origin.window_key
         ; workspace_key
         ; workspace = id
         ; reference
         ; definition
         ; tiles
         ; policy_detached = false
         }
       in
       { s with config_workspaces = s.config_workspaces @ [ provenance ] })
  | Restore_default_layout { workspace = id; preset; tiles } ->
    let tiles = List.map tiles ~f:(fun (kind, geometry) -> kind, geometry, false) in
    let s, _ = restore_layout_tiles s id ~preset ~unavailable:Tile_id.Set.empty tiles in
    { s with
      config_workspaces =
        List.map s.config_workspaces ~f:(fun p ->
          if Workspace_id.equal p.workspace id then { p with policy_detached = true } else p)
    }
  | Apply_preset { workspace = id; preset; tiles }
  | Reset_arrangement { workspace = id; preset; tiles } ->
    valid_name preset;
    ignore (workspace s id : Arrangement.t);
    let reset =
      match mutation with
      | Reset_arrangement _ -> true
      | _ -> false
    in
    let _, s =
      List.fold tiles ~init:([], s) ~f:(fun (claimed, s) (kind, geometry) ->
        valid_name kind;
        valid_geometry geometry;
        match
          List.find s.tiles ~f:(fun t ->
            Workspace_id.equal t.workspace id
            && String.equal t.kind kind
            && not (List.mem claimed t.id ~equal:Tile_id.equal))
        with
        | Some t ->
          let s =
            if reset
            then update_tile s t.id ~f:(fun t -> { t with requested_geometry = geometry })
            else s
          in
          t.id :: claimed, s
        | None ->
          let fresh, s = allocate s "tile" in
          let tile_id = Tile_id.of_string fresh in
          ( tile_id :: claimed
          , { s with
              tiles =
                s.tiles
                @ [ { Tile.id = tile_id
                    ; workspace = id
                    ; kind
                    ; binding = Follow
                    ; hidden = false
                    ; requested_geometry = geometry
                    }
                  ]
            } ))
    in
    (* Neither operation deletes/rebinds/unhides existing tiles, changes context, reorders
       user extras, nor clears zoom. Apply is strictly additive; reset additionally
       restores the first matching tile's requested geometry. *)
    update_workspace s id ~f:(fun w -> { w with preset = Some preset })
;;

(** Pure CAS reducer. Invalid snapshots/references and stale writes are explicit errors;
    on error the caller retains the original snapshot without modification. *)
let apply (s : Snapshot.t) (operation : Operation.t) : Response.t =
  Result.bind (validate s) ~f:(fun () ->
    protect (fun () ->
      match operation with
      | Get -> s
      | Initialize_config config ->
        valid_resolved config;
        if not s.configuration_pending
        then s
        else (
          let prototype = initial ~session_id:s.session_id in
          require
            (Snapshot.equal s { prototype with revision = s.revision })
            "Configuration initialization requires untouched initial placeholders";
          require (s.revision < Int.max_value) "Snapshot revision exhausted";
           let next =
             apply_config
              { s with
                windows = []
              ; workspaces = []
              ; tiles = []
              ; defaults_initialized = true
              ; configuration_pending = false
              ; revision = s.revision + 1
               }
               config
           in
           let next = append_default_editor next ~window:None ~binding_revision:next.revision in
          match validate next with
          | Ok () -> next
          | Error error -> raise (Invalid_state error))
      | Bootstrap _ when s.defaults_initialized -> s
      | Bootstrap templates ->
        (* Only the two original arrangements are bootstrap targets. Imports and other
           mutations may already have advanced revision; their state is never a target.
           Legacy disk snapshots default the marker to true, even at revision zero. *)
        let prototypes = initial ~session_id:s.session_id in
        List.iter templates ~f:valid_template;
        let defaults =
           List.filter_map prototypes.workspaces ~f:(fun original ->
             if Workspace_id.equal original.id Editor.workspace_id
             then None
             else
             let template =
              find
                templates
                ~f:(fun t ->
                  Option.equal String.equal t.Workspace_template.preset original.preset)
                "bootstrap preset definition"
            in
             Some (original, template))
        in
        require (s.revision < Int.max_value) "Snapshot revision exhausted";
        let next =
          { s with
            revision = s.revision + 1
          ; defaults_initialized = true
          ; configuration_pending = false
          }
        in
        let next =
          List.fold defaults ~init:next ~f:(fun s (original, template) ->
            match
              List.find s.workspaces ~f:(fun w -> Workspace_id.equal w.id original.id)
            with
            | None -> s
            | Some w when not (Option.equal String.equal w.preset original.preset) -> s
            | Some w ->
              (* Normalize only untouched protocol placeholders. Explicit user geometry,
                 hidden state, bindings and order survive startup in either order. *)
              let s =
                List.fold
                  (List.filter prototypes.tiles ~f:(fun t ->
                     Workspace_id.equal t.workspace w.id))
                  ~init:s
                  ~f:(fun s prototype ->
                    match List.find s.tiles ~f:(Tile.equal prototype) with
                    | None -> s
                    | Some tile ->
                      (match
                         List.find template.views ~f:(fun v ->
                           String.equal v.kind tile.kind)
                       with
                       | None -> s
                       | Some view ->
                         let g = view.geometry in
                         update_tile s tile.id ~f:(fun t ->
                           { t with
                             requested_geometry =
                               { x = g.x; y = g.y; width = g.width; height = g.height }
                           })))
              in
              apply_mutation
                s
                (Apply_preset
                   { workspace = w.id
                   ; preset = Option.value_exn template.preset
                   ; tiles =
                       List.map template.views ~f:(fun view ->
                         let g = view.geometry in
                         ( view.kind
                         , { Geometry.x = g.x
                           ; y = g.y
                           ; width = g.width
                           ; height = g.height
                           } ))
                   }))
        in
        (match validate next with
         | Ok () -> next
         | Error error -> raise (Invalid_state error))
      | Mutate { expected_revision; mutation } ->
        if expected_revision <> s.revision
        then reject Conflict "Stale workspace snapshot revision";
        require (s.revision < Int.max_value) "Snapshot revision exhausted";
        let next =
          apply_mutation
            { s with revision = s.revision + 1; configuration_pending = false }
            mutation
        in
        (match validate next with
         | Ok () -> next
         | Error error -> raise (Invalid_state error))))
;;

module View_reference = struct
  (** Conservative query fence: any registry mutation invalidates this token. Include the
      provider query/result identity separately in data cache keys. *)
  type t =
    { session_id : Session_id.t
    ; snapshot_revision : int
    ; tile : Tile_id.t
    ; context : Context_id.t option
    ; selection_revision : int option
    ; run : Run_ref.t option
    }
  [@@deriving bin_io, compare, equal, sexp]
end

let resolve_tile (s : Snapshot.t) id =
  protect (fun () ->
    let t = tile s id in
    let context_id, selection_revision, run =
      match t.binding with
      | Pin_run run -> None, None, Some run
      | Follow ->
        let w = workspace s t.workspace in
        let c = context s w.context in
        Some c.id, Some c.selection_revision, c.selected_run
    in
    ({ session_id = s.session_id
     ; snapshot_revision = s.revision
     ; tile = id
     ; context = context_id
     ; selection_revision
     ; run
     }
     : View_reference.t))
;;

let view_is_current snapshot reference =
  match resolve_tile snapshot reference.View_reference.tile with
  | Error _ -> false
  | Ok current -> View_reference.equal current reference
;;

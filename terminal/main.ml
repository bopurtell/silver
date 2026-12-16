open! Core
open! Async
open Silver_protocol
module Http = Silver_native_http
module Baseline_fixture = Terminal_presentation.Baseline_fixture
module Presentation = Terminal_presentation.Presentation
module Build_tool = Presentation.Build_tool
module State = Terminal_presentation.State
module Host = Terminal_presentation.Workspace_host
module Flow_authoring = Terminal_presentation.Flow_authoring
module Host_view = Terminal_presentation.Host_view
module Browser = Terminal_presentation.Project_browser
module Fpga_catalog = Silver_backend.Fpga_catalog
module Fpga_run = Silver_backend.Fpga_run
module Fpga_action = V1.Fpga_action
module Fpga_ui = Terminal_presentation.Fpga_workspace
module Presets = Silver_workspaces.Presets
module Appearance = Terminal_presentation.Appearance
module Indicator = Terminal_presentation.Indicator
module Synthesis_view = Terminal_presentation.Synthesis_view
module Terminal_result_view = Terminal_presentation.Terminal_result_view
module Plain_rpc = Terminal_presentation.Plain_rpc
module Launch_preferences = Terminal_presentation.Launch_preferences
module Presentation_preferences = Terminal_presentation.Presentation_preferences

let timing_preload_override = ref None
let timing_preload_details_override = ref None
let background_evidence_verification = ref true

module Asic_intents = Terminal_presentation.Asic_intents
module Artifact_view = Terminal_presentation.Artifact_view
module Artifact_export = Terminal_presentation.Artifact_export
module Artifact_binary_export = Terminal_presentation.Artifact_binary_export
module Inspection_view = Terminal_presentation.Inspection_view
module Timing_workspace = Terminal_presentation.Timing_workspace
module Asic_snapshot_fixture = Terminal_presentation.Asic_snapshot_fixture
module Simulation_view = Terminal_presentation.Simulation_view
module Testing_workspace = Terminal_presentation.Testing_workspace
module Simulation_catalog = Terminal_presentation.Simulation_catalog
module Simulation_export = Terminal_presentation.Simulation_export
module Export_clipboard = Terminal_presentation.Export_clipboard
module Waveform_data = Terminal_presentation.Waveform_data
module Waveform_view = Terminal_presentation.Waveform_view
module Waveform_routing = Terminal_presentation.Waveform_routing
module Waveform_preferences = Terminal_presentation.Waveform_preferences
module Waveforms = Silver_workspaces.Waveforms
module Resources_view = Terminal_presentation.Resources_view
module Workloads_view = Terminal_presentation.Workloads_view
module Planned_run = Terminal_presentation.Planned_run
module Stage_action = Terminal_presentation.Stage_action
module Jump = Silver_backend.Module_jump

let console_limit = 500
let minimum_width = 68
let minimum_height = 20
let take_end values count = List.rev values |> Fn.flip List.take count |> List.rev

let bounded_waveform_logs records =
  List.rev records
  |> List.fold ~init:([], 0) ~f:(fun (kept, bytes) record ->
    let size = String.length record.V1.Read_log.Record.data in
    if bytes + size > 128 * 1024 || List.length kept >= console_limit
    then kept, 128 * 1024
    else record :: kept, bytes + size)
  |> fst
;;

type log_state =
  { mutable next_offset : int
  ; mutable records : V1.Read_log.Record.t list
  ; mutable fetch : Presentation.Log_fetch.t
  }

type artifact_view =
  { mutable artifact : Artifact_id.t
  ; mutable content : string
  ; mutable truncated : bool
  ; mutable viewport : Artifact_view.Path_text.t
  ; bundle : Artifact_view.Bundle.t option
  }

let create_artifact_view ?name ~artifact ~content ~truncated () =
  { artifact; content; truncated; viewport = Artifact_view.Path_text.create ?name content
  ; bundle = None }
;;

type hierarchy_view =
  { hierarchy : Hierarchy.t
  ; nodes : Hierarchy.Node.t String.Table.t
  ; children : Hierarchy.Node.t list String.Table.t
  ; mutable selected_key : string
  ; mutable expanded : String.Set.t
  ; mutable scroll : int
  ; mutable pane_scroll : int
  }

type waveform_pane_spec =
  { pane : Waveforms.pane
  ; width : int
  ; height : int
  ; hints : bool
  ; string_compression : bool
  }
[@@deriving equal]

type waveform_viewport =
  { appearance : Appearance.t
  ; value_layout : Waveform_view.value_layout
  ; panes : waveform_pane_spec list
  }
[@@deriving equal]

type waveform_runtime =
  { pin : Waveforms.pin
  ; token : unit ref
  ; automatic : bool
  ; owner : Http.Client.t
  ; registry : Workspace.Session_id.t option
  ; mutable epoch : unit ref
  ; mutable view : Waveform_view.t
  ; mutable prepared :
      (Waveform_view.t * waveform_viewport * (waveform_pane_spec * Bonsai_term.View.t) list)
        option
  ; mutable loading : bool
  ; mutable restore_navigation : bool
  ; mutable artifacts : Simulation.Artifact.t list
  ; mutable picker_index : int
  ; mutable picker_status : string
  ; mutable metadata_loaded : bool
  ; mutable metadata_busy : bool
  ; logs : log_state
  ; mutable log_busy : bool
  }

type terminal_attachment =
  { project_root : string
  ; session_id : Workspace.Session_id.t
  ; workspace : Workspace.Workspace_id.t
  }

type terminal_prefix =
  { owner : terminal_attachment
  ; reversed_keys : Bonsai_term.Event.t list
  ; deadline : Time_ns.t
  }

type fpga_ui_state =
  { mutable saved : Fpga_ui.saved
  ; mutable touched : bool
  ; mutable catalog : (Fpga_catalog.t option, string) Result.t
  ; mutable project_layout : Presets.Project.t option
  ; mutable layout_notice : string option
  ; mutable layout_checked : bool
  ; mutable overview_checked : bool
  ; mutable runs : (Fpga_ui.target * (V1.Fpga_run.snapshot list, string) Result.t) option
  ; mutable console : (string * string list) option
  ; mutable read_after : Time_ns.t
  ; mutable reading : bool
  ; mutable submissions : Fpga_action.t list
  }

let new_fpga_ui () =
  { saved = Fpga_ui.empty; touched = false; catalog = Ok None; project_layout = None
  ; layout_notice = None; layout_checked = false; overview_checked = false
  ; runs = None; console = None
  ; read_after = Time_ns.epoch; reading = false; submissions = [] }
;;

type session =
  { requested_endpoint : string option
  ; local_project_files : bool
  ; mutable terminal : Shared_terminal.t option
  ; mutable terminal_workspace : terminal_attachment option
  ; mutable terminal_prefix : terminal_prefix option
  ; editor : Editor_workspace.t
  ; mutable painted_editor : Editor_workspace.placement option
  ; mutable project_entry : [ `New | `Open ] option
  ; mutable adopted_root : string option
  ; project_root : string option
  ; environment_selection : V1.Environment_selection.t
  ; environment_label : string
  ; diagnostics_file : string option
  ; mutable client : Http.Client.t
  ; mutable hello : V1.Hello.Response.t
  ; mutable opened : V1.Open_project.Payload.t option
  ; mutable snapshot : V1.Snapshot.Payload.t
  ; mutable selected : int
  ; mutable selected_target : Target_id.t option
  ; mutable selected_configuration : Configuration_id.t option
  ; mutable selected_artifact : Artifact_id.t option
  ; mutable artifact_view : artifact_view option
  ; mutable hierarchy_view : hierarchy_view option
  ; mutable hierarchy_intent : unit ref
  ; hierarchy_errors : string Artifact_id.Table.t
  ; hierarchy_reads :
      (string
      * (Terminal_presentation.Hierarchy_view.evidence, string) Result.t Deferred.t)
        list
        ref
  ; logs : log_state Job_id.Table.t
  ; mutable status : string
  ; mutable polling : bool
  ; mutable hydration : Terminal_presentation.Retained_hydration.Coordinator.t
  ; mutable retained_reads : Terminal_presentation.Retained_hydration.t
  ; mutable simulation_discovery :
      Terminal_presentation.Retained_hydration.Simulation_discovery.t
  ; mutable simulation_launches_pending :
      (Http.Client.t * Project_id.t * string * Simulation.Selection.t) list
  ; navigation_loaded : Terminal_presentation.Retained_hydration.Load.t
  ; mutable navigation_pending : Terminal_presentation.Navigation_preferences.t option
  ; mutable navigation_saved : string option
  ; mutable navigation_failed : bool
  ; mutable navigation_revision : int
  ; mutable navigation_restore_revision : int
  ; mutable navigation_touched : string list
  ; mutable navigation_focus_touched : string list
  ; mutable reconnect_delay_ms : int
  ; mutable last_dimensions : Bonsai_term.Dimensions.t option
  ; mutable painted_palette : Host.t option
  ; mutable painted_quit : Host.quit_choice option
  ; mutable browser : Browser.t option
  ; sharing : Project_sharing.t
  ; mutable share_wizard : (unit ref * int * Share_wizard.t) option
  ; mutable browser_epoch : int
  ; mutable owner_read : unit ref
  ; mutable painted_browser : (Browser.t * bool) option
  ; mutable show_connection_details : bool
  ; mutable connection_details_scroll : int
  ; mutable host : Host.t
  ; mutable fpga : fpga_ui_state
  ; mutable workspace_config : Workspace_config.Resolved.t option
  ; mutable registry_busy : bool
  ; mutable asic : Asic.Snapshot.t option
  ; mutable asic_request_id : int
  ; mutable context_epoch : int
  ; mutable selecting_chip : bool
  ; staged_contexts : Planned_run.staged String.Table.t
  ; mutable catalog_open_checked : bool
  ; mutable background_summary_attempted : bool
  ; mutable resource_navigation_intent : unit ref
  ; mutable preparation_request_id : int
  ; mutable asic_applied_id : int
  ; mutable timing_demand :
      (Workspace.Tile.t * Http.Client.t * Terminal_presentation.Timing_demand.t ref)
        option
  ; mutable timing_preload : Terminal_presentation.Timing_preload.t
  ; mutable timing_detail_preload : Terminal_presentation.Timing_preload.t
  ; mutable timing_detail_lane :
      (Http.Client.t * string * string * int option ref * Inspection_view.t) option
  ; mutable timing_index_inflight : (string * unit Deferred.t) list
  ; mutable timing_preload_receipt : (string * string * string * int) option
  ; mutable view_on_allocation : (string * Host.launch_target) option
  ; mutable remembered_selection : Asic.Selection.t option
  ; mutable preferences_loaded : bool
  ; mutable presentation_preferences_loaded : string option
      (* Pending first-registry restoration only; consumed before ordinary polling. *)
  ; mutable presentation_preferences : Presentation_preferences.t option
  ; mutable presentation_preference_notice : string option
  ; mutable preference_saves : unit Deferred.t
  ; mutable asic_reads : Asic_intents.t
  ; mutable remembered_acceptance : string
  ; mutable artifact_viewer : string option
  ; mutable artifact_binary_viewer : string option
  ; mutable artifact_export_busy : bool
  ; export_clipboard : Export_clipboard.t
  ; mutable waveform : Waveform_view.t option
  ; mutable waveform_visible : bool
  ; mutable waveform_generation : int
  ; mutable waveform_history : Waveform_view.t list
  ; mutable waveform_workspaces : (string * waveform_runtime) list
  ; mutable waveform_testing_observed : (Http.Client.t * unit ref * int) option
  ; mutable waveform_read_busy : bool
  ; mutable waveform_prepare_busy : bool
  ; mutable waveform_preferences_loaded : string option
  ; mutable waveform_preferences_ready : bool
  ; mutable waveform_preferences_pending : Host.waveform_preferences option
  ; mutable waveform_preferences_saved : string option
  ; mutable waveform_preferences_failed : bool
  ; mutable waveform_open_generation : int
  ; mutable waveform_value_layout : Waveform_view.value_layout
  ; mutable waveform_display_loaded : string option
  ; mutable waveform_display_revision : int
  }

let append_diagnostic file message =
  Option.iter file ~f:(fun file ->
    try
      Out_channel.with_file file ~append:true ~f:(fun channel ->
        Out_channel.fprintf
          channel
          "%s %s\n"
          (Time_ns.to_string_utc (Time_ns.now ()))
          message)
    with
    | _ -> ())
;;

let error_message error = Error.to_string_hum error

let protocol_error (error : V1.Error.t) =
  sprintf "%s: %s" (Sexp.to_string_hum (V1.Error.Kind.sexp_of_t error.kind)) error.message
;;

let request diagnostics thunk =
  Monitor.try_with_or_error thunk
  >>| Or_error.join
  >>| function
  | Error error ->
    append_diagnostic diagnostics ("request error: " ^ error_message error);
    Error (error_message error)
  | Ok (Error error) ->
    let message = protocol_error error in
    append_diagnostic diagnostics ("protocol error: " ^ message);
    Error message
  | Ok (Ok value) -> Ok value
;;

let hello_request diagnostics thunk =
  Monitor.try_with_or_error thunk
  >>| Or_error.join
  >>| Result.map_error ~f:(fun error ->
    let message = error_message error in
    append_diagnostic diagnostics ("connection error: " ^ message);
    message)
;;

let explicit_client endpoint =
  let uri = Uri.of_string endpoint in
  match Uri.scheme uri, Uri.host uri with
  | Some scheme, Some host
    when String.Caseless.equal scheme "http"
         && (String.Caseless.equal host "localhost"
             || String.equal host "127.0.0.1"
             || String.equal host "::1") -> Ok (Http.Client.create endpoint)
  | _ ->
    Or_error.error_string
      "--connect requires http://localhost, http://127.0.0.1, or http://[::1]; for a remote \
       daemon, forward its port over SSH and use the local endpoint"
;;

let connect_client ~endpoint ~diagnostics =
  match endpoint with
  | Some endpoint ->
    (match explicit_client endpoint with
     | Error error -> return (Error (error_message error))
     | Ok client ->
       let%map hello = hello_request diagnostics (fun () -> Http.Client.hello client) in
       Result.map hello ~f:(fun hello -> client, hello))
  | None ->
    Monitor.try_with_or_error Http.Runtime.connect_or_start
    >>| Or_error.join
    >>| Result.map_error ~f:(fun error ->
      let message = error_message error in
      append_diagnostic diagnostics ("startup error: " ^ message);
      message)
;;

let check_version hello =
  if List.mem hello.V1.Hello.Response.protocol_versions V1.version ~equal:Int.equal
  then Ok ()
  else
    Or_error.error_s
      [%message
        "daemon does not support this client's protocol version"
          (V1.version : int)
          (hello.protocol_versions : int list)]
;;

let load_state ~endpoint ~project_root ~environment_selection ~diagnostics =
  let%bind connected = connect_client ~endpoint ~diagnostics in
  match connected with
  | Error _ as error -> return error
  | Ok (client, hello) ->
    (match check_version hello with
     | Error error -> return (Error (error_message error))
     | Ok () ->
       let instance_id = hello.instance_id in
       let%bind opened =
         match project_root with
         | None -> return (Ok None)
         | Some root ->
           request diagnostics (fun () ->
             Http.Client.open_project
               client
               { instance_id; root; environment = environment_selection })
           >>| Result.map ~f:Option.some
       in
       (match opened with
        | Error _ as error -> return error
        | Ok opened ->
          let%map snapshot =
            request diagnostics (fun () -> Http.Client.snapshot client { instance_id })
          in
          Result.map snapshot ~f:(fun snapshot -> client, hello, opened, snapshot)))
;;

let create_session
  ~local_project_files
  ?embedded_endpoint
  ~endpoint
  ~project_root
  ~environment_selection
  ~environment_label
  ~diagnostics_file
  ()
  =
  let%map loaded =
    load_state
      ~endpoint
      ~project_root
      ~environment_selection
      ~diagnostics:diagnostics_file
  in
  Result.map loaded ~f:(fun (client, hello, opened, snapshot) ->
    let session =
      { requested_endpoint = endpoint
      ; local_project_files
      ; terminal = None
      ; terminal_workspace = None
      ; terminal_prefix = None
      ; editor = Editor_workspace.create ()
      ; painted_editor = None
      ; project_entry = None
      ; adopted_root = None
      ; project_root
      ; environment_selection
      ; environment_label
      ; diagnostics_file
      ; client
      ; hello
      ; opened
      ; snapshot
      ; selected = 0
      ; selected_target = None
      ; selected_configuration = None
      ; selected_artifact = None
      ; artifact_view = None
      ; hierarchy_view = None
      ; hierarchy_intent = ref ()
      ; hierarchy_errors = Artifact_id.Table.create ()
      ; hierarchy_reads = ref []
      ; logs = Job_id.Table.create ()
      ; status = "connected"
      ; polling = false
      ; hydration = Terminal_presentation.Retained_hydration.Coordinator.create ()
      ; retained_reads = Terminal_presentation.Retained_hydration.create ()
      ; simulation_discovery =
          Terminal_presentation.Retained_hydration.Simulation_discovery.create ()
      ; simulation_launches_pending = []
      ; navigation_loaded = Terminal_presentation.Retained_hydration.Load.create ()
      ; navigation_pending = None
      ; navigation_saved = None
      ; navigation_failed = false
      ; navigation_revision = 0
      ; navigation_restore_revision = 0
      ; navigation_touched = []
      ; navigation_focus_touched = []
      ; reconnect_delay_ms = 250
      ; last_dimensions = None
       ; painted_palette = None
       ; painted_quit = None
      ; browser = None
      ; sharing =
          Project_sharing.create
            (match embedded_endpoint with
             | Some started_endpoint -> Embedded { started_endpoint }
             | None -> Attached)
      ; share_wizard = None
      ; browser_epoch = 0
      ; owner_read = ref ()
      ; painted_browser = None
      ; show_connection_details = false
      ; connection_details_scroll = 0
       ; host = Host.empty
       ; fpga = new_fpga_ui ()
      ; workspace_config = None
      ; registry_busy = false
      ; asic = None
      ; asic_request_id = 0
      ; context_epoch = 0
      ; selecting_chip = false
      ; staged_contexts = String.Table.create ()
      ; catalog_open_checked = false
      ; background_summary_attempted = false
      ; resource_navigation_intent = ref ()
      ; preparation_request_id = 0
      ; asic_applied_id = 0
      ; timing_demand = None
      ; timing_preload = Terminal_presentation.Timing_preload.empty
      ; timing_detail_preload = Terminal_presentation.Timing_preload.empty
      ; timing_detail_lane = None
      ; timing_index_inflight = []
      ; timing_preload_receipt = None
      ; view_on_allocation = None
      ; remembered_selection = None
      ; preferences_loaded = false
      ; presentation_preferences_loaded = None
      ; presentation_preferences = None
      ; presentation_preference_notice = None
      ; preference_saves = Deferred.unit
      ; asic_reads = Asic_intents.empty
      ; remembered_acceptance = ""
      ; artifact_viewer = None
      ; artifact_binary_viewer = None
      ; artifact_export_busy = false
      ; export_clipboard = Export_clipboard.create ()
      ; waveform = None
      ; waveform_visible = false
      ; waveform_generation = 0
      ; waveform_history = []
      ; waveform_workspaces = []
      ; waveform_testing_observed = None
      ; waveform_read_busy = false
      ; waveform_prepare_busy = false
      ; waveform_preferences_loaded = None
      ; waveform_preferences_ready = false
      ; waveform_preferences_pending = None
      ; waveform_preferences_saved = None
      ; waveform_preferences_failed = false
      ; waveform_open_generation = 0
      ; waveform_value_layout = Inline
      ; waveform_display_loaded = None
      ; waveform_display_revision = 0
      }
    in
    session)
;;

let project_jobs session =
  let jobs =
    match session.opened with
    | None -> session.snapshot.jobs
    | Some opened ->
      List.filter session.snapshot.jobs ~f:(fun job ->
        Project_id.equal job.project opened.project.id)
  in
  List.sort jobs ~compare:(fun a b -> Timestamp.compare b.created_at a.created_at)
;;

let adopted_here session =
  Option.exists session.opened ~f:(fun opened ->
    Option.exists session.adopted_root ~f:(fun root ->
      String.equal root (Project_root.to_absolute_path opened.project.root)))
;;

let adoption_complete =
  "ASIC design configured. Reopen with a fresh daemon to discover flows."
;;

let current_project session =
  State.current_project ~opened:session.opened session.snapshot
;;

let project_build_tool session =
  Option.map session.opened ~f:(fun opened -> Build_tool.of_environment opened.environment)
;;

let sharing_binding session : Project_sharing.binding option =
  (* [current_project] can fall back to a cached open response for rendering.
     Publication requires the actual open identity in the current snapshot. *)
  let%bind.Option opened = session.opened in
  let root = Project_root.to_absolute_path opened.project.root in
  let%map.Option project =
    List.find session.snapshot.projects ~f:(fun p ->
      Project_id.equal p.id opened.project.id
      && String.equal (Project_root.to_absolute_path p.root) root)
  in
  { Project_sharing.client = session.client
  ; instance = session.hello.instance_id
  ; project = project.id
  ; root
  }
;;

let sync_sharing session = Project_sharing.sync session.sharing (sharing_binding session)
let activate_sharing session = Project_sharing.activate session.sharing (sharing_binding session)

let share_wizard session =
  match session.share_wizard with
  | Some (_, generation, _) when generation <> session.sharing.generation ->
    session.share_wizard <- None;
    None
  | wizard -> wizard
;;

let begin_share_wizard session =
  let token = ref () in
  let generation = session.sharing.generation in
  let wizard =
    Share_wizard.create
      (Option.map (current_project session) ~f:(fun p ->
         p.name, Project_root.to_absolute_path p.root))
  in
  session.share_wizard <- Some (token, generation, wizard);
  let current () =
    Option.exists (share_wizard session) ~f:(fun (id, _, _) -> phys_equal id token)
  in
  Bonsai_term.Effect.of_deferred_thunk (fun () ->
    let%map eligibility = Project_sharing.check session.sharing ~current in
    if current ()
    then
      Option.iter session.share_wizard ~f:(fun (_, _, wizard) ->
        let wizard =
          match eligibility with
          | Ok (remembered, eligible) ->
            let eligibility =
              match eligible with
              | Ok () -> Share_wizard.Available
              | Error error -> Unavailable (Error.to_string_hum error)
            in
            { wizard with eligibility; remembered; notice = session.sharing.notice }
          | Error error ->
            { wizard with eligibility = Unavailable (Error.to_string_hum error) }
        in
        session.share_wizard <- Some (token, generation, wizard)))
;;

let share_wizard_key session event =
  let open Bonsai_term in
  match share_wizard session, Host.decode_event event with
  | Some (token, generation, wizard), Some key ->
    let sharing = Project_sharing.is_sharing session.sharing in
    let set wizard = session.share_wizard <- Some (token, generation, wizard) in
    (match Share_wizard.input wizard ~sharing key with
     | Stay wizard -> set wizard; Effect.Ignore
     | Dismiss -> session.share_wizard <- None; Effect.Ignore
     | (Share _ | Stop) as action ->
       set { wizard with busy = true; notice = None };
       let current () =
         Option.exists (share_wizard session) ~f:(fun (id, _, _) -> phys_equal id token)
       in
       Effect.of_deferred_thunk (fun () ->
         let%map result =
           match action with
           | Share remember -> Project_sharing.share session.sharing ~current ~remember
           | Stop -> Project_sharing.stop session.sharing ~current
           | _ -> assert false
         in
         if current ()
         then
           match result with
           | Ok () ->
             let remembered =
               match action with
               | Share remember -> wizard.remembered || remember
               | _ -> false
             in
             set { wizard with busy = false; confirmed = true; remembered }
           | Error error ->
             set { wizard with busy = false; notice = Some (Error.to_string_hum error) }))
  | _ -> Effect.Ignore
;;

let editor_project session : Editor_workspace.project option =
  if not session.local_project_files
  then None
  else (
    match session.project_root, current_project session with
    | Some root, Some project
      when String.equal root (Project_root.to_absolute_path project.root) ->
      Some { id = project.id; root }
    | _ -> None)
;;

let fpga_root session =
  match editor_project session, session.opened with
  | Some project, Some opened when V1.Environment_summary.uses_dune opened.environment ->
    Some project.root
  | _ -> None
;;

let asic_configured session ~root =
  let module Integration = Silver_project_integration in
  Option.exists session.asic ~f:(fun asic -> asic.configured)
  || List.exists
      (Integration.Config_location.candidate_paths ~root ~filename:Integration.Asic_config.filename)
      ~f:(fun path -> not (Poly.equal (Sys_unix.file_exists path) `No))
;;

let fpga_only session =
  Option.exists (fpga_root session) ~f:(fun root ->
    Option.value ~default:false
      (Result.ok (Fpga_catalog.checked (fun () -> Fpga_catalog.present ~root)))
    && not (asic_configured session ~root))
;;

let fpga_layout_editable session =
  Option.is_none session.workspace_config
  && Option.is_none session.presentation_preference_notice
  && List.mem session.hello.capabilities Workspace.Mutation.primary_fpga_overview_capability
       ~equal:String.equal
  && fpga_only session
;;

let fpga_workspace_personalized session (registry : Workspace.Snapshot.t) id =
  let module W = Workspace in
  let module T = Terminal_presentation.Tile_presentation in
  List.Assoc.mem session.host.resource_orientations id ~equal:W.Workspace_id.equal
  || List.Assoc.mem session.host.workspace_presentation
       (W.Workspace_id.to_string id) ~equal:String.equal
  || List.exists registry.tiles ~f:(fun tile ->
       W.Workspace_id.equal id tile.workspace
       && not (T.equal_overrides (Host.local session.host tile.id).presentation T.inherit_))
;;

let fpga_service session =
  List.mem session.hello.capabilities Fpga_action.capability ~equal:String.equal
;;

let fpga_layout_kind = function
  | Fpga_action.Kind.Image -> Presets.Image
  | Synthesis -> Presets.Synthesis
;;

let fpga_repository_overview session preset =
  if Option.is_some session.workspace_config
     || not (List.mem session.hello.capabilities
               Workspace.Mutation.fpga_layout_definition_capability ~equal:String.equal)
  then None
  else (
    let kind =
      match preset with
      | "fpga-overview" -> Some Presets.Image
      | "fpga-ip-overview" -> Some Presets.Synthesis
      | _ -> None
    in
    Option.bind kind ~f:(fun kind ->
      Option.bind session.fpga.project_layout ~f:(fun project ->
        Presets.Project.overview project ~kind)))
;;

let fpga_repository_target fpga catalog =
  Option.bind fpga.project_layout ~f:Presets.Project.default_target
  |> Option.bind ~f:(fun target ->
    let kind =
      match target.kind with
      | Presets.Image -> Fpga_action.Kind.Image
      | Synthesis -> Synthesis
    in
    List.find (Fpga_ui.targets catalog) ~f:(fun t ->
      Fpga_ui.equal_target (kind, target.id) (Fpga_ui.key t)))
;;

let fpga_selection fpga catalog =
  if Option.is_some fpga.saved.target
  then fpga.saved
  else
    { fpga.saved with target = Option.map (fpga_repository_target fpga catalog) ~f:Fpga_ui.key }
;;

let fpga_target ?(allow_fallback = true) fpga =
  match fpga.catalog with
  | Ok (Some catalog) ->
    let selection = fpga_selection fpga catalog in
    if allow_fallback || Option.is_some selection.target
    then Fpga_ui.selected_target selection catalog
    else None
  | _ -> None
;;

let fpga_workspace_defaults session =
  let open Option.Let_syntax in
  let%bind target = fpga_target session.fpga in
  let%bind registry = session.host.registry in
  let%bind active = Host.active session.host in
  if fpga_layout_editable session
  then
    Presets.Primary_fpga_overview.explicit registry ~window:active.window
      ~kind:(fpga_layout_kind target.kind) ~personalized:(fpga_workspace_personalized session registry)
  else None
;;

let fpga_runs fpga target =
  match fpga.runs with
  | Some (key, runs) when Fpga_ui.equal_target key target -> runs
  | _ -> Error "Reading retained FPGA runs…"
;;

let load_fpga_layout session =
  let fpga = session.fpga in
  match fpga_root session with
  | Some root when not fpga.layout_checked ->
    let%map catalog, layout = In_thread.run (fun () ->
      Fpga_catalog.load ~root, Presets.Project.load ~root) in
    if phys_equal session.fpga fpga then (
      fpga.layout_checked <- true;
      fpga.catalog <- catalog;
      let notice text =
        fpga.layout_notice <- Some text;
        session.host <- { session.host with notice = Artifact_view.safe text }
      in
      (match layout with
       | Error error -> notice ("Repository workspace layout: " ^ Error.to_string_hum error)
       | Ok layout -> fpga.project_layout <- layout);
      match catalog, fpga.project_layout with
      | Ok (Some catalog), Some layout
        when Option.is_some (Presets.Project.default_target layout)
             && Option.is_none (fpga_repository_target fpga catalog) ->
        notice "Repository default FPGA target is not declared in the current catalog"
      | _ -> ())
  | _ -> return ()
;;

(* As with embedded editing, use the root supplied to this local Silver
   invocation, never a daemon-only path or the selected run's environment. *)
let terminal_project_root session = Option.map (editor_project session) ~f:(fun p -> p.root)

let terminal_workspace session =
  Option.map2 (terminal_project_root session) (Host.capture session.host)
    ~f:(fun project_root capture ->
      { project_root; session_id = capture.session; workspace = capture.workspace })
;;

let hide_terminal session =
  session.terminal_prefix <- None;
  session.terminal_workspace <- None;
  Option.iter session.terminal ~f:Shared_terminal.hide
;;

let terminal_workspace_is_current session =
  let equal (a : terminal_attachment) (b : terminal_attachment) =
    String.equal a.project_root b.project_root
    && Workspace.Session_id.equal a.session_id b.session_id
    && Workspace.Workspace_id.equal a.workspace b.workspace
  in
  Option.equal equal session.terminal_workspace (terminal_workspace session)
;;

let terminal_visible session =
  Option.is_some session.terminal_workspace
  && Option.exists session.terminal ~f:Shared_terminal.is_visible
  && terminal_workspace_is_current session
;;

let sync_terminal_workspace session =
  if Option.is_some session.terminal_workspace
     && not (terminal_workspace_is_current session)
  then hide_terminal session
;;

let terminal_action session ~dimensions action =
  sync_terminal_workspace session;
  match session.terminal, terminal_workspace session with
  | Some terminal, Some workspace ->
    session.host <- { session.host with prefix = 0 };
    let toggle number =
      Shared_terminal.toggle terminal ~project_root:workspace.project_root ~number ~dimensions
    in
    (match action with
     | `Placement placement ->
       Shared_terminal.resize terminal ~dimensions;
       Shared_terminal.set_placement terminal placement
     | (`Toggle _ | `Restart) as action ->
       session.terminal_prefix <- None;
       (match action with
        | `Toggle number -> toggle number
        | `Restart ->
          if not (Shared_terminal.is_visible terminal) then toggle None;
          Shared_terminal.resize terminal ~dimensions;
          Shared_terminal.restart terminal);
       (* A fresh attachment fences delayed input from previous selections,
          including close/reopen of the same number in the same workspace. *)
       session.terminal_workspace <-
         Option.some_if (Shared_terminal.is_visible terminal) workspace)
  | _ ->
    session.host
    <- { session.host with notice = "Terminal requires an open local Silver project" }
;;

let launch_context session =
  Option.bind session.host.registry ~f:(fun registry ->
    Option.bind (Host.active session.host) ~f:(fun workspace ->
      Option.some_if
        (not (Workspace.Context_id.equal workspace.context registry.main_context))
        (Workspace.context registry workspace.context)))
;;

let scoped_operation context operation =
  match context with
  | None -> operation
  | Some (c : Workspace.Context.t) ->
    Asic.Operation.In_context
      { context = Workspace.Context_id.to_string c.id
      ; initial_target = c.initial_launch_target
      ; operation
      }
;;

let plan_scope session (project : Project.t) =
  Sexp.to_string_mach
    (Sexp.List
       [ V1.Daemon_instance_id.sexp_of_t session.hello.instance_id
       ; Project_id.sexp_of_t project.id
       ; [%sexp_of: Workspace.Context_id.t option]
           (Option.map (launch_context session) ~f:(fun c -> c.id))
       ])
;;

let reconcile_launch_context session project =
  let planned_run =
    Planned_run.reset session.host.planned_run ~scope:(plan_scope session project)
  in
  if not (phys_equal planned_run session.host.planned_run)
  then (
    Option.iter (Planned_run.suspend session.host.planned_run) ~f:(fun (key, data) ->
      Hashtbl.set session.staged_contexts ~key ~data);
    session.context_epoch <- session.context_epoch + 1;
    if Option.exists session.artifact_view ~f:(fun view -> Option.is_some view.bundle)
    then session.artifact_view <- None;
    session.selecting_chip <- false;
    session.asic <- None;
    session.catalog_open_checked <- false;
    session.preferences_loaded <- false;
    session.remembered_selection <- None;
    session.host <- { session.host with planned_run; remembered_selection = None;
      stage_generation = session.host.stage_generation + 1;
      stage_preparation = None; planned_preparation = false })
;;

let project_artifacts session =
  match current_project session with
  | None -> []
  | Some project ->
    List.filter session.snapshot.artifacts ~f:(fun artifact ->
      Project_id.equal artifact.project project.id)
    |> List.sort ~compare:(fun a b ->
      Timestamp.compare b.metadata.provenance.created_at a.metadata.provenance.created_at)
;;

(* The display name (a bundle-relative path for bundle files) picks preview formatting
   and highlighting. *)
let artifact_name session id =
  List.find (project_artifacts session) ~f:(fun (artifact : Artifact.t) ->
    Artifact_id.equal artifact.id id)
  |> Option.map ~f:(fun (artifact : Artifact.t) -> artifact.metadata.display_name)
;;

let reconcile_selection session =
  match current_project session with
  | None ->
    Hashtbl.clear session.staged_contexts;
    session.host
    <- { session.host with
         planned_run = Planned_run.reset session.host.planned_run ~scope:""
       ; preparation_rtl_scope = None
       };
    session.asic <- None;
    session.selected_target <- None;
    session.selected_configuration <- None;
    session.selected_artifact <- None;
    session.artifact_view <- None;
    session.hierarchy_view <- None
  | Some project ->
    reconcile_launch_context session project;
    let target, configuration =
      State.reconcile_selection
        project
        ~target:session.selected_target
        ~configuration:session.selected_configuration
    in
    session.selected_target <- target;
    session.selected_configuration <- configuration;
    session.host
    <- { session.host with
         preparation_rtl_scope =
           Terminal_presentation.Preparation_view.Rtl_scope.create
             ~project:(Some project)
             ~target
             ~configuration
       };
    let artifacts = project_artifacts session in
    let selected_artifact =
      Option.first_some
        (Option.bind session.selected_artifact ~f:(fun id ->
           List.find artifacts ~f:(fun artifact -> Artifact_id.equal artifact.id id)))
        (List.hd artifacts)
    in
    session.selected_artifact
    <- Option.map selected_artifact ~f:(fun artifact -> artifact.id);
    Option.iter session.artifact_view ~f:(fun view ->
      if not
           (match view.bundle with
            | Some bundle -> Project_id.equal bundle.project project.id
            | None ->
              Option.value_map session.selected_artifact ~default:false ~f:(fun id ->
                Artifact_id.equal id view.artifact))
      then session.artifact_view <- None);
    Option.iter session.hierarchy_view ~f:(fun view ->
      if not
           (List.exists artifacts ~f:(fun artifact ->
              Artifact_id.equal artifact.id view.hierarchy.artifact))
      then session.hierarchy_view <- None)
;;

let selected_target session =
  match current_project session, session.selected_target with
  | Some project, Some id ->
    List.find project.targets ~f:(fun target -> Target_id.equal target.id id)
  | _ -> None
;;

let selected_configuration session =
  match current_project session, session.selected_configuration with
  | Some project, Some id ->
    List.find project.configurations ~f:(fun configuration ->
      Configuration_id.equal configuration.id id)
  | _ -> None
;;

let selected_artifact session =
  Option.bind session.selected_artifact ~f:(fun id ->
    List.find (project_artifacts session) ~f:(fun artifact ->
      Artifact_id.equal artifact.id id))
;;

let selected_job session = List.nth (project_jobs session) session.selected

let preserve_selected_job session selected_job_id =
  let jobs = project_jobs session in
  session.selected
  <- State.preserve_job_selection
       jobs
       ~selected_job:selected_job_id
       ~fallback_index:session.selected
;;

let is_hierarchy_artifact (artifact : Artifact.t) =
  String.equal artifact.kind.namespace "hardcaml"
  && String.equal artifact.kind.name "elaboration-hierarchy"
  && Artifact.Role.equal artifact.kind.role Report
  && Option.equal
       String.equal
       artifact.kind.media
       (Some "application/x-hardcaml-workbench-hierarchy-sexp")
;;

let hierarchy_artifact_for_job session job =
  List.find_map job.Job.artifacts ~f:(fun id ->
    List.find session.snapshot.artifacts ~f:(fun artifact ->
      Artifact_id.equal artifact.id id && is_hierarchy_artifact artifact))
;;

let current_generation session =
  match
    current_project session, session.selected_target, session.selected_configuration
  with
  | Some project, Some target, Some configuration ->
    State.latest_generation
      session.snapshot.jobs
      ~project:project.id
      ~target
      ~configuration
  | _ -> None
;;

let log_state session job =
  Hashtbl.find_or_add session.logs job ~default:(fun () ->
    { next_offset = 0; records = []; fetch = Presentation.Log_fetch.Not_requested })
;;

let read_job_log_id session (job : Job_id.t option) =
  match job with
  | None -> return ()
  | Some job ->
    let state = log_state session job in
    (match state.fetch with
     | Presentation.Log_fetch.Received { eof = true } | Fetching -> return ()
     | _ ->
       let requested_instance = session.hello.instance_id in
       state.fetch <- Presentation.Log_fetch.Fetching;
       let%map response =
         request session.diagnostics_file (fun () ->
           Http.Client.read_log
             session.client
             { instance_id = session.hello.instance_id
             ; job
             ; offset = state.next_offset
             ; max_records = 128
             ; max_bytes = V1.max_log_bytes
             })
       in
       (match response with
        | _
          when not
                 (V1.Daemon_instance_id.equal
                    requested_instance
                    session.hello.instance_id) -> ()
        | Error message -> state.fetch <- Presentation.Log_fetch.Error message
        | Ok payload ->
          let records =
            List.filter payload.records ~f:(fun record ->
              record.offset >= state.next_offset)
          in
          state.next_offset <- payload.next_offset;
          state.records <- take_end (state.records @ records) console_limit;
          state.fetch <- Presentation.Log_fetch.Received { eof = payload.eof }))
;;

let read_job_log session job =
  read_job_log_id session (Option.map job ~f:(fun (j : Job.t) -> j.id))
;;

let read_selected_log session = read_job_log session (selected_job session)

let refresh_fpga session =
  let fpga = session.fpga in
  let visible = List.exists (Host.tiles session.host) ~f:(fun tile -> Fpga_ui.is_pane tile.kind) in
  match fpga_root session with
  | Some root when visible && not fpga.reading
                   && Time_ns.(now () >= fpga.read_after) ->
    fpga.reading <- true;
    fpga.read_after <- Time_ns.add (Time_ns.now ()) (Time_ns.Span.of_ms 850.);
    Monitor.protect ~finally:(fun () -> fpga.reading <- false; return ()) (fun () ->
      let client = session.client in
      let active_jobs = List.filter_map (project_jobs session) ~f:(fun job ->
        Option.some_if (not (Job.is_terminal job)) job.id) in
      let still_current () = phys_equal session.fpga fpga && phys_equal session.client client in
      let%bind catalog = In_thread.run (fun () -> Fpga_catalog.load ~root) in
      if not (still_current ()) then return ()
      else (
        fpga.catalog <- catalog;
        match fpga_target fpga with
        | None -> fpga.runs <- None; fpga.console <- None; return ()
        | Some target ->
          let key = Fpga_ui.key target in
          let selected = Fpga_ui.selection fpga.saved key in
          let%bind runs, console = In_thread.run (fun () ->
            match Fpga_run.snapshots ~active_jobs ~root ~target:(Some key) () with
            | Error _ as error -> error, None
            | Ok runs ->
              let runs =
                List.fold (List.filter_opt [selected.pinned; selected.baseline]) ~init:runs
                  ~f:(fun runs directory ->
                    if List.exists runs ~f:(fun (run : V1.Fpga_run.snapshot) ->
                         String.equal run.directory directory)
                    then runs
                    else
                      match Fpga_run.snapshot ~active_jobs ~root ~directory () with
                      | Ok run when Fpga_ui.equal_target key (run.action.kind, run.action.id) ->
                        runs @ [run]
                      | _ -> runs)
              in
              let inspected = Fpga_ui.inspected runs selected in
              let runs =
                match Option.bind inspected ~f:(fun run ->
                  Fpga_run.snapshot ~active_jobs ~root ~directory:run.directory () |> Result.ok) with
                | Some full when Fpga_ui.equal_target key (full.action.kind, full.action.id) ->
                  List.map runs ~f:(fun run ->
                    if String.equal run.directory full.directory then full else run)
                | _ -> runs
              in
              let console = Option.bind inspected ~f:(fun run ->
                match Fpga_run.preview ~root ~directory:run.directory ~artifact:None with
                | Ok (contents, truncated) ->
                  Some (run.directory,
                    String.split_lines contents
                    @ if truncated then [ "Preview capped at 64 KiB; full log retained." ] else [])
                | Error _ -> None)
              in
              Ok runs, console)
          in
          if not (still_current ()
                  && Option.equal Fpga_ui.equal_target (Some key)
                       (Option.map (fpga_target fpga) ~f:Fpga_ui.key))
          then return ()
          else (
            fpga.runs <- Some (key, runs);
            fpga.console <- console;
            let run =
              Result.ok runs |> Option.bind ~f:(fun runs ->
                Fpga_ui.inspected runs (Fpga_ui.selection fpga.saved key))
              |> Option.filter ~f:(fun run -> List.mem active_jobs run.job ~equal:Job_id.equal)
            in
            read_job_log_id session (Option.map run ~f:(fun run -> run.job)))))
  | _ -> return ()
;;

let updates_request diagnostics thunk =
  Monitor.try_with_or_error thunk
  >>| Or_error.join
  >>| function
  | Error error -> Error (`Transport (error_message error))
  | Ok (Error error) -> Error (`Protocol error)
  | Ok (Ok payload) -> Ok payload
;;

let snapshot_request session ~instance_id =
  request session.diagnostics_file (fun () ->
    Http.Client.snapshot session.client { instance_id })
;;

let preference_context session =
  let opened = Option.value_exn session.opened in
  let project_key =
    Sexp.to_string_mach
      (Sexp.List
         [ Atom (Project_root.to_absolute_path opened.project.root)
         ; V1.Environment_selection.sexp_of_t opened.environment.selection
         ])
  in
  let state_directory =
    match Sys.getenv "XDG_STATE_HOME", Sys.getenv "HOME" with
    | Some directory, _ when not (String.is_empty directory) -> directory
    | _, Some home -> Filename.concat home ".local/state"
    | _ -> failwith "No XDG_STATE_HOME or HOME for terminal preferences"
  in
  let state_directory = Http.Runtime.named_directory ~root:state_directory ~suffix:"terminal" in
  project_key, state_directory
;;

let preference_location session =
  let project_key, state_directory = preference_context session in
  let project_key =
    Option.value_map (launch_context session) ~default:project_key ~f:(fun c ->
      Sexp.to_string_mach (Sexp.List [ Atom project_key; Workspace.Context_id.sexp_of_t c.id ]))
  in
  project_key, Launch_preferences.path ~state_directory ~project_key
;;

let presentation_preference_error session message error =
  let message = message ^ ": " ^ Error.to_string_hum error in
  session.presentation_preference_notice <- Some message;
  append_diagnostic session.diagnostics_file message
;;

let load_presentation_preferences session =
  if Option.is_none session.opened
  then return ()
  else (
    match Or_error.try_with (fun () -> preference_context session) with
    | Error error ->
      presentation_preference_error
        session
        "Could not load presentation preferences; using defaults (file left untouched)"
        error;
      return ()
    | Ok (project_key, state_directory) ->
      if Option.equal
           String.equal
           session.presentation_preferences_loaded
           (Some project_key)
      then return ()
      else (
        session.host <- Host.invalidate_layout_intent session.host;
        (* Reopening a changed canonical project/environment must not carry the previous
           context's presentation into the new registry. *)
        if Option.is_some session.presentation_preferences_loaded
        then
          session.host
          <- { (Host.dismiss_theme_picker session.host) with
               appearance = Appearance.default
             ; layout_mode = Fit
             ; resource_orientations = []
             ; chrome = true
             ; main_hints = true
             ; fpga_main_hints = false
             ; browser_hints = false
             ; palette_hints = true
             ; quit_confirm = true
             ; quit_default_yes = true
              ; timing_preload = true
              ; timing_preload_details = Terminal_presentation.Timing_preload.default_details
             ; quick_launch_view = true
             ; planned_preparation = true
             ; locals = []
             };
        session.presentation_preferences_loaded <- Some project_key;
        session.presentation_preferences <- None;
        session.presentation_preference_notice <- None;
        let%map result =
          In_thread.run (fun () ->
            Or_error.try_with (fun () ->
              Presentation_preferences.load ~state_directory ~project_key))
        in
        (match result with
         | Ok preferences ->
           session.presentation_preferences
           <- (if Option.is_none session.host.registry then preferences else None);
           Option.iter preferences ~f:(fun preferences ->
             session.host <- Presentation_preferences.apply preferences session.host)
         | Error error ->
           presentation_preference_error
             session
             "Could not load presentation preferences; using defaults (file left \
              untouched)"
             error);
         Option.iter !timing_preload_override ~f:(fun timing_preload ->
           session.host <- { session.host with timing_preload });
         Option.iter !timing_preload_details_override ~f:(fun timing_preload_details ->
           session.host <- { session.host with timing_preload_details })))
;;

let save_presentation_preferences session =
  (* Capture before yielding, so polling and later keypresses cannot change this save. *)
  match Or_error.try_with (fun () -> preference_context session) with
  | Error error ->
    presentation_preference_error session "Could not save presentation preferences" error;
    return ()
  | Ok (project_key, state_directory) ->
    let preferences = Presentation_preferences.capture ~project_key session.host in
    session.presentation_preferences <- None;
    let previous = session.preference_saves in
    let finished = Ivar.create () in
    session.preference_saves <- Ivar.read finished;
    Monitor.protect
      ~finally:(fun () ->
        Ivar.fill_exn finished ();
        Deferred.unit)
      (fun () ->
        let%bind () = previous in
        let%map result =
          In_thread.run (fun () ->
            Or_error.try_with (fun () ->
              Presentation_preferences.save ~state_directory preferences))
        in
        if Option.equal
             String.equal
             session.presentation_preferences_loaded
             (Some project_key)
        then (
          match result with
          | Ok () -> session.presentation_preference_notice <- None
          | Error error ->
            presentation_preference_error
              session
              "Could not save presentation preferences"
              error))
;;

let apply_waveform_preferences session =
  if Option.is_some session.host.registry
  then (
    Option.iter session.waveform_preferences_pending ~f:(fun saved ->
      session.host <- Host.restore_waveform_preferences saved session.host);
    session.waveform_preferences_pending <- None)
;;

let load_waveform_display_preferences session =
  match Or_error.try_with (fun () -> preference_context session) with
  | Error _ -> return ()
  | Ok (project_key, state_directory) ->
    if Option.equal String.equal session.waveform_display_loaded (Some project_key)
    then return ()
    else (
      session.waveform_display_loaded <- Some project_key;
      session.waveform_value_layout <- Inline;
      let revision = session.waveform_display_revision in
      let%map result =
        In_thread.run (fun () ->
          Or_error.try_with (fun () ->
            Waveform_preferences.load ~state_directory ~project_key))
      in
      if session.waveform_display_revision = revision
         && Option.equal String.equal session.waveform_display_loaded (Some project_key)
         &&
         match Or_error.try_with (fun () -> fst (preference_context session)) with
         | Ok current -> String.equal current project_key
         | Error _ -> false
      then (
        match result with
        | Ok saved ->
          session.waveform_value_layout
          <- Option.value_map saved ~default:Waveform_view.Inline ~f:(fun saved ->
               saved.Waveform_preferences.value_layout)
        | Error e ->
          presentation_preference_error
            session
            "Could not load waveform display preferences (file left untouched)"
            e))
;;

let save_waveform_display_preferences session =
  match Or_error.try_with (fun () -> preference_context session) with
  | Error e ->
    presentation_preference_error session "Could not save waveform display preferences" e;
    return ()
  | Ok (project_key, state_directory) ->
    let saved = Waveform_preferences.create ~project_key session.waveform_value_layout in
    let previous = session.preference_saves in
    let finished = Ivar.create () in
    session.preference_saves <- Ivar.read finished;
    Monitor.protect
      ~finally:(fun () ->
        Ivar.fill_exn finished ();
        return ())
      (fun () ->
        let%bind () = previous in
        let%map result =
          In_thread.run (fun () ->
            Or_error.try_with (fun () -> Waveform_preferences.save ~state_directory saved))
        in
        match result with
        | Ok () -> ()
        | Error e ->
          presentation_preference_error
            session
            "Could not save waveform display preferences"
            e)
;;

let load_waveform_preferences session =
  match Or_error.try_with (fun () -> preference_context session) with
  | Error _ -> return ()
  | Ok (project_key, state_directory) ->
    if Option.equal String.equal session.waveform_preferences_loaded (Some project_key)
    then return ()
    else (
      session.waveform_preferences_loaded <- Some project_key;
      session.waveform_preferences_ready <- false;
      session.waveform_preferences_pending <- None;
      session.waveform_preferences_saved <- None;
      session.waveform_preferences_failed <- false;
      let%map result =
        In_thread.run (fun () ->
          Or_error.try_with (fun () ->
            Host.load_waveform_preferences ~state_directory ~project_key))
      in
      if Option.equal String.equal session.waveform_preferences_loaded (Some project_key)
      then (
        session.waveform_preferences_ready <- true;
        match result with
        | Ok saved ->
          session.waveform_preferences_pending <- saved;
          session.waveform_preferences_saved
          <- Option.map saved ~f:Host.encode_waveform_preferences
        | Error e ->
          session.waveform_preferences_failed <- true;
          presentation_preference_error session "Could not load Waveforms pins" e))
;;

let save_waveform_preferences session =
  match Or_error.try_with (fun () -> preference_context session) with
  | Error _ -> return ()
  | Ok (project_key, state_directory) ->
    if not session.waveform_preferences_ready
       || session.waveform_preferences_failed
       || Option.is_none session.host.registry
       || not
            (Option.equal
               String.equal
               session.waveform_preferences_loaded
               (Some project_key))
    then return ()
    else (
      let saved = Host.waveform_preferences ~project_key session.host in
      let encoded = Host.encode_waveform_preferences saved in
      if Option.is_none session.waveform_preferences_saved
         && List.is_empty session.host.waveforms
      then (
        session.waveform_preferences_saved <- Some encoded;
        return ())
      else if Option.equal String.equal session.waveform_preferences_saved (Some encoded)
      then return ()
      else (
        session.waveform_preferences_saved <- Some encoded;
        let previous = session.preference_saves in
        let finished = Ivar.create () in
        session.preference_saves <- Ivar.read finished;
        Monitor.protect
          ~finally:(fun () ->
            Ivar.fill_exn finished ();
            return ())
          (fun () ->
            let%bind () = previous in
            let%map result =
              In_thread.run (fun () ->
                Or_error.try_with (fun () ->
                  Host.save_waveform_preferences ~state_directory saved))
            in
            match result with
            | Ok () -> ()
            | Error e ->
              presentation_preference_error session "Could not save Waveforms pins" e)))
;;

let load_navigation_preferences session =
  let module N = Terminal_presentation.Navigation_preferences in
  if Option.is_none session.opened
  then return ()
  else (
    match Or_error.try_with (fun () -> preference_context session) with
    | Error error ->
      session.navigation_failed <- true;
      presentation_preference_error session "Could not load navigation preferences" error;
      return ()
    | Ok (project_key, state_directory) ->
      if Terminal_presentation.Retained_hydration.Load.loaded
           session.navigation_loaded
           project_key
      then return ()
      else (
        let ticket =
          Terminal_presentation.Retained_hydration.Load.begin_load
            session.navigation_loaded
        in
        session.navigation_failed <- false;
        let client = session.client in
        let%map result =
          In_thread.run (fun () ->
            Or_error.try_with (fun () -> N.load ~state_directory ~project_key))
        in
        if phys_equal client session.client
           && Terminal_presentation.Retained_hydration.Load.complete
                session.navigation_loaded
                ticket
                project_key
        then (
          match result with
          | Error error ->
            session.navigation_failed <- true;
            presentation_preference_error
              session
              "Could not load navigation preferences (file left untouched)"
              error
          | Ok saved ->
            session.navigation_saved <- Option.map saved ~f:N.encode;
            session.navigation_pending <- saved)))
;;

let clear_waveform_transients session =
  session.waveform <- Option.map session.waveform ~f:Waveform_routing.clear_view;
  List.iter session.waveform_workspaces ~f:(fun (_, rt) ->
    rt.view <- Waveform_routing.clear_view rt.view)
;;

let clear_waveform_on_navigation session host =
  if Waveform_routing.navigation_changed session.host host
  then clear_waveform_transients session
;;

let apply_navigation_preferences session =
  match session.navigation_pending, session.host.registry, current_project session with
  | Some saved, Some _, Some project ->
     session.navigation_pending <- None;
    if not session.fpga.touched
    then Option.iter saved.fpga ~f:(fun saved -> session.fpga.saved <- saved);
    let host =
      Host.restore_navigation_focus
        saved
        session.host
        ~restore_active:
          (session.navigation_revision = session.navigation_restore_revision)
        ~preserve_focus:session.navigation_focus_touched
    in
    clear_waveform_on_navigation session host;
    session.host <- host;
    let saved =
      { saved with
        workspaces =
          List.filter saved.workspaces ~f:(fun workspace ->
            not (List.mem session.navigation_touched workspace.id ~equal:String.equal))
      }
    in
    session.host
    <- Host.restore_navigation_selections
         saved
         session.host
         ~scope:(Project_id.to_string project.id)
  | _ -> ()
;;

let save_navigation_preferences session =
  let module N = Terminal_presentation.Navigation_preferences in
  if session.navigation_failed
     || Option.is_some session.navigation_pending
     || Terminal_presentation.Retained_hydration.Coordinator.busy session.hydration
     || not
          (Terminal_presentation.Retained_hydration.Load.ready session.navigation_loaded)
  then return ()
  else (
    match
      Or_error.try_with (fun () ->
        let project_key, state_directory = preference_context session in
        let saved = Host.navigation_preferences ~project_key session.host in
        state_directory, saved)
    with
    | Error error ->
      presentation_preference_error session "Could not save navigation preferences" error;
      return ()
    | Ok (_, None) -> return ()
    | Ok (state_directory, Some saved) ->
      (* Inactive or not-yet-hydrated panes must not erase saved investigation intent. *)
      let baseline =
        Option.bind session.navigation_saved ~f:(fun encoded ->
          Or_error.try_with (fun () -> N.decode ~project_key:saved.project_key encoded)
          |> Result.ok)
      in
      let valid =
        Option.value_map baseline ~default:[] ~f:(fun baseline ->
          Host.valid_navigation_workspaces baseline session.host)
      in
      let saved =
        { saved with
          workspaces =
            List.map saved.workspaces ~f:(fun workspace ->
              match List.find valid ~f:(fun old -> String.equal old.id workspace.id) with
              | None -> workspace
              | Some old ->
                { workspace with
                  testing = Option.first_some workspace.testing old.testing
                 ; timing = Option.first_some workspace.timing old.timing
                 })
        ; fpga =
            (if Fpga_ui.equal_saved session.fpga.saved Fpga_ui.empty
             then None else Some session.fpga.saved)
        }
      in
      let encoded = N.encode saved in
      if Option.equal String.equal session.navigation_saved (Some encoded)
      then return ()
      else (
        session.navigation_saved <- Some encoded;
        let previous = session.preference_saves in
        let finished = Ivar.create () in
        session.preference_saves <- Ivar.read finished;
        Monitor.protect
          ~finally:(fun () ->
            Ivar.fill_exn finished ();
            return ())
          (fun () ->
            let%bind () = previous in
            let%map result =
              In_thread.run (fun () ->
                Or_error.try_with (fun () -> N.save ~state_directory saved))
            in
            match result with
            | Ok () -> ()
            | Error error ->
              session.navigation_failed <- true;
              presentation_preference_error
                session
                "Could not save navigation preferences"
                error)))
;;

let load_preferences session =
  if session.preferences_loaded || Option.is_none session.opened
  then return ()
  else (
    session.preferences_loaded <- true;
    let epoch = session.context_epoch in
    let location = Or_error.try_with (fun () -> preference_location session) in
    let pending_saves = session.preference_saves in
    let%bind () = pending_saves in
    let%map result =
      In_thread.run (fun () ->
        Or_error.try_with (fun () ->
          let project_key, path = Or_error.ok_exn location in
          match Sys_unix.file_exists path with
          | `No -> None
          | `Unknown -> failwith ("Cannot inspect terminal preferences: " ^ path)
          | `Yes ->
            let content = In_channel.read_all path in
            if String.length content > 64 * 1024
            then failwith "Terminal preference size limit exceeded";
            Some (Launch_preferences.decode ~project_key (Sexp.of_string content))))
    in
    if epoch = session.context_epoch && phys_equal pending_saves session.preference_saves
    then match result with
    | Ok selection ->
      session.remembered_selection <- selection;
      session.host <- { session.host with remembered_selection = selection }
    | Error error ->
      append_diagnostic
        session.diagnostics_file
        ("preference load: " ^ Error.to_string_hum error))
;;

let save_preferences session selection =
  let location = Or_error.try_with (fun () -> preference_location session) in
  session.remembered_selection <- Some selection;
  session.host <- { session.host with remembered_selection = Some selection };
  let previous = session.preference_saves in
  let finished = Ivar.create () in
  session.preference_saves <- Ivar.read finished;
  Monitor.protect
    ~finally:(fun () ->
      Ivar.fill_exn finished ();
      Deferred.unit)
    (fun () ->
      let%bind () = previous in
      let%map result =
        In_thread.run (fun () ->
          Or_error.try_with (fun () ->
            let project_key, path = Or_error.ok_exn location in
            let directory = Filename.dirname path in
            Core_unix.mkdir_p directory ~perm:0o700;
            let temp = Filename_unix.temp_file ~in_dir:directory ".launch-" ".tmp" in
            Exn.protect
              ~finally:(fun () ->
                if Poly.equal (Sys_unix.file_exists temp) `Yes then Core_unix.unlink temp)
              ~f:(fun () ->
                Out_channel.write_all
                  temp
                  ~data:
                    (Sexp.to_string_hum
                       (Launch_preferences.sexp_of_t
                          (Launch_preferences.create ~project_key selection))
                     ^ "\n");
                Core_unix.rename ~src:temp ~dst:path)))
      in
      match result with
      | Ok () -> ()
      | Error error ->
        session.host
        <- { session.host with
             notice = "Could not save launch preferences: " ^ Error.to_string_hum error
           })
;;

let synthesis_summary session tile =
  Option.bind session.host.registry ~f:(fun registry ->
    Workspace.resolve_tile registry tile.Workspace.Tile.id
    |> Result.ok
    |> Option.bind ~f:(fun reference -> reference.run)
    |> Option.bind ~f:(fun run ->
      Option.bind session.asic ~f:(fun asic ->
        List.find asic.summaries ~f:(fun summary ->
          Run_ref.equal summary.Asic.Summary.run run))))
;;

let terminal_result_context session tile =
  Option.bind session.host.registry ~f:(fun registry ->
    Workspace.resolve_tile registry tile.Workspace.Tile.id
    |> Result.ok
    |> Option.bind ~f:(fun reference -> reference.run)
    |> Option.map ~f:(fun run -> run, synthesis_summary session tile))
;;

let reconcile_synthesis session =
  session.host <- Host.reconcile_visible_and_builtin_timing session.host session.asic;
  Option.iter session.host.registry ~f:(fun registry ->
    let timing =
      List.filter_map session.host.timing ~f:(fun (id, view) ->
        List.find registry.tiles ~f:(fun tile ->
          String.equal id (Workspace.Workspace_id.to_string tile.workspace)
          && Option.is_some (Timing_workspace.pane tile.kind))
        |> Option.bind ~f:(fun tile ->
          if Option.is_none (Host.timing session.host tile)
             || Option.is_none
                  (Host.coherent_timing_run registry (Host.timing_panes registry tile.workspace))
          then None
          else
            Some
              ( id
              , Option.value_map session.asic ~default:view ~f:(fun snapshot ->
                  if Option.is_none view.index
                  then Timing_workspace.attach_retained view snapshot
                  else (
                    let view = Inspection_view.reconcile view snapshot in
                    if session.host.timing_preload && session.host.timing_preload_details > 0
                    then Timing_workspace.attach_selected view snapshot
                    else Timing_workspace.prepare_detail view)) )))
    in
    session.host <- { session.host with timing };
    List.iter registry.tiles ~f:(fun tile ->
      let local = Host.local session.host tile.id in
      let artifacts =
        Option.bind local.artifacts ~f:(fun view ->
          Workspace.resolve_tile registry tile.id
          |> Result.ok
          |> Option.bind ~f:(fun reference ->
            Artifact_view.reconcile_scope view ~scope:reference.run)
          |> Option.map ~f:(fun view ->
            let view =
              Option.value_map
                session.asic
                ~default:view
                ~f:(Artifact_view.reconcile view)
            in
            Option.value_map session.last_dimensions ~default:view ~f:(fun dimensions ->
              Artifact_view.clamp
                view
                ~appearance:(Host.effective_appearance session.host)
                ~width:dimensions.width
                ~height:dimensions.height)))
      in
      let inspection =
        Option.bind local.inspection ~f:(fun view ->
          Workspace.resolve_tile registry tile.id
          |> Result.ok
          |> Option.bind ~f:(fun reference ->
            Inspection_view.reconcile_scope view ~scope:reference.run)
          |> Option.map ~f:(fun view ->
            let view =
              Option.value_map
                session.asic
                ~default:view
                ~f:(Inspection_view.reconcile view)
            in
            Option.value_map session.last_dimensions ~default:view ~f:(fun dimensions ->
              let width, height = Host_view.inspection_viewport dimensions in
              Inspection_view.clamp view ~width ~height)))
      in
      session.host
      <- Host.set_local session.host tile.id { local with artifacts; inspection };
      if Resources_view.is_kind tile.kind
      then (
        let local = Host.local session.host tile.id in
        let resources =
          Resources_view.reconcile
            ~revision:session.asic_applied_id
            local.resources
            ~run:(Host.tile_run session.host tile)
            ~filter:local.filter
            session.asic
        in
        session.host <- Host.set_local session.host tile.id { local with resources });
      if String.equal tile.kind "workloads"
      then (
        let local = Host.local session.host tile.id in
        let workloads =
          Workloads_view.reconcile
            ~revision:session.asic_applied_id
            local.workloads
            session.asic
        in
        session.host <- Host.set_local session.host tile.id { local with workloads });
      if String.equal tile.kind "synthesis"
      then (
        let local = Host.local session.host tile.id in
        let synthesis =
          Synthesis_view.State.reconcile
            local.synthesis
            ~summary:(synthesis_summary session tile)
            ~filter:local.filter
        in
        session.host <- Host.set_local session.host tile.id { local with synthesis })
      else if String.equal tile.kind "stage-checklist"
      then (
        let local = Host.local session.host tile.id in
        let run =
          Workspace.resolve_tile registry tile.id
          |> Result.ok
          |> Option.bind ~f:(fun reference -> reference.run)
        in
        let stages =
          Terminal_presentation.Overview_tiles.selectable_checklist ~asic:session.asic
            ~remembered:session.remembered_selection ~run
        in
        session.host
        <- Host.set_local
             session.host
             tile.id
             (Host.reconcile_checklist local ~run ~items:stages))
      else if Terminal_result_view.supports tile.kind
      then (
        let local = Host.local session.host tile.id in
        let terminal_result =
          match terminal_result_context session tile with
          | None -> Terminal_result_view.State.empty
          | Some (run, summary) ->
            Terminal_result_view.State.reconcile local.terminal_result ~run ~summary
        in
        session.host <- Host.set_local session.host tile.id { local with terminal_result })));
  session.host <- Host.reconcile_navigation_timing session.host session.asic
;;

let change_terminal_result session f =
  reconcile_synthesis session;
  Option.iter (Host.focused session.host) ~f:(fun tile ->
    if Terminal_result_view.supports tile.kind
    then (
      let local = Host.local session.host tile.id in
      session.host
      <- Host.set_local
           session.host
           tile.id
           { local with terminal_result = f local.terminal_result }))
;;

let change_synthesis session f =
  reconcile_synthesis session;
  Option.iter (Host.focused session.host) ~f:(fun tile ->
    if String.equal tile.kind "synthesis"
    then (
      let local = Host.local session.host tile.id in
      let (next : Host.local) = f tile local in
      let next =
        if Synthesis_view.Mode.equal
             (Synthesis_view.State.mode local.synthesis)
             (Synthesis_view.State.mode next.synthesis)
        then next
        else { next with scroll = 0; metrics_scope = None }
      in
      session.host <- Host.set_local session.host tile.id next))
;;

let workspace_request ?(poll = false) ?(on_snapshot = fun _ -> ()) session operation =
  match current_project session with
  | None -> return ()
  | Some project ->
    let instance_id = session.hello.instance_id in
    let client = session.client in
    let%map response =
      request session.diagnostics_file (fun () ->
        Http.Client.workspace client { instance_id; project = project.id; operation })
    in
    if phys_equal client session.client
       && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
       && Option.value_map (current_project session) ~default:false ~f:(fun p ->
         Project_id.equal p.id project.id)
    then (
      match response with
       | Error message ->
         if not poll
         then session.host <- { session.host with notice = "Workspace: " ^ message }
       | Ok snapshot ->
         let previous = session.host in
         if Option.exists session.host.registry ~f:(fun previous ->
             not (Workspace.Session_id.equal previous.session_id snapshot.session_id))
         then (
           clear_waveform_transients session;
           Terminal_presentation.Retained_hydration.Load.reconnect
            session.navigation_loaded
            ~replacement:true;
          session.navigation_pending <- None;
          session.navigation_restore_revision <- session.navigation_revision;
          session.navigation_touched <- [];
          session.navigation_focus_touched <- [];
           session.waveform_preferences_loaded <- None;
           session.waveform_preferences_ready <- false;
          session.waveform_preferences_pending <- None;
          session.retained_reads <- Terminal_presentation.Retained_hydration.create ();
          Terminal_presentation.Retained_hydration.Coordinator.invalidate
            session.hydration);
        let host, pending =
          Presentation_preferences.receive
            session.presentation_preferences
            session.host
             snapshot
          in
          clear_waveform_on_navigation session host;
          if not (Option.equal Workspace.Workspace_id.equal previous.active host.active)
          then (
            session.timing_demand <- None;
            session.waveform_visible <- false;
            session.waveform_generation <- session.waveform_generation + 1);
          let unchanged =
            Option.exists previous.registry ~f:(fun registry ->
              Workspace.Session_id.equal registry.session_id snapshot.session_id
              && registry.revision >= snapshot.revision)
          in
          session.host
          <- (if poll && unchanged then { host with notice = previous.notice } else host);
        sync_terminal_workspace session;
        reconcile_launch_context session project;
        session.presentation_preferences <- pending;
        apply_waveform_preferences session;
        reconcile_synthesis session;
        on_snapshot snapshot)
;;

let mutate_workspace ?on_snapshot ?expected_revision ?(current = fun () -> true) session mutation =
  match session.host.registry with
  | None -> return ()
  | Some snapshot ->
    let capture_mutation () =
      match mutation with
      | Workspace.Mutation.Make_independent id ->
        let workspace = Workspace.workspace snapshot id in
        let capture (s : Asic.Snapshot.t) =
          Option.value_map s.chip_target ~default:mutation ~f:(fun t ->
            Workspace.Mutation.Detach_with_target (id, t))
        in
        if session.selecting_chip then return (Error "Chip selection pending; retry detach")
        else (match Host.active session.host, session.asic, current_project session with
        | Some active, Some s, _ when Workspace.Context_id.equal active.context workspace.context ->
          return (Ok (capture s))
        | _, _, Some project ->
          let client = session.client and instance_id = session.hello.instance_id in
          let context =
            Option.some_if (not (Workspace.Context_id.equal workspace.context snapshot.main_context))
              (Workspace.context snapshot workspace.context)
          in
          let%map result = request session.diagnostics_file (fun () ->
            Http.Client.asic client
              { instance_id; project = project.id
              ; operation = scoped_operation context Get }) in
          if phys_equal client session.client
             && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
             && Option.exists (current_project session) ~f:(fun p ->
               Project_id.equal p.id project.id)
          then Result.map result ~f:capture
          else Error "Project changed before workspace detach"
        | _ -> return (Error "Workspace project unavailable"))
      | _ -> return (Ok mutation)
    in
    if session.registry_busy
    then (
      session.host
      <- { session.host with notice = "Workspace update pending; retry deliberately" };
      return ())
    else (
      session.registry_busy <- true;
      Monitor.protect
        ~finally:(fun () ->
          session.registry_busy <- false;
          return ())
        (fun () ->
          let%bind () =
             let%bind captured = capture_mutation () in
             match captured with
             | Error notice -> session.host <- { session.host with notice }; return ()
             | Ok _ when not (current ()) ->
               session.host
               <- { session.host with notice = "Workspace changed before dispatch; reopen palette" };
               return ()
            | Ok mutation -> workspace_request
              ?on_snapshot
              session
               (Mutate
                  { expected_revision = Option.value expected_revision ~default:snapshot.revision
                  ; mutation
                  })
          in
          (* Refresh after a conflict, but never silently retry the captured mutation. *)
          let notice = session.host.notice in
          let%map () = workspace_request session Get in
          if not (String.is_empty notice)
          then session.host <- { session.host with notice }))
;;

let restore_default_layout session (captured : Host.capture) ticket workspace definition =
  match current_project session with
  | None -> return ()
  | Some project ->
    if (not (Host.current session.host captured))
       || not (Workspace.Workspace_id.equal workspace captured.workspace)
    then return ()
    else if session.registry_busy
    then (
      session.host
      <- { session.host with notice = "Workspace update pending; retry deliberately" };
      return ())
    else (
      let instance_id = session.hello.instance_id in
      let client = session.client in
      session.registry_busy <- true;
      Monitor.protect
        ~finally:(fun () ->
          session.registry_busy <- false;
          return ())
        (fun () ->
          let%bind response =
            request session.diagnostics_file (fun () ->
              Http.Client.workspace
                client
                { instance_id
                ; project = project.id
                ; operation =
                    Mutate
                      { expected_revision = captured.revision
                      ; mutation =
                          (match fpga_repository_overview session definition.Silver_workspaces.Definition.id with
                           | Some definition -> Restore_fpga_layout { workspace; definition }
                           | None -> Silver_workspaces.Definition.restore definition ~workspace)
                      }
                })
          in
          if not
               (phys_equal client session.client
                && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
                && Option.value_map (current_project session) ~default:false ~f:(fun p ->
                  Project_id.equal p.id project.id))
          then return ()
          else (
            let acknowledged =
              match response with
              | Error message ->
                session.host <- { session.host with notice = "Workspace: " ^ message };
                false
              | Ok snapshot ->
                let host, pending =
                  Presentation_preferences.receive
                    session.presentation_preferences
                    session.host
                    snapshot
                in
                session.host <- host;
                session.presentation_preferences <- pending;
                reconcile_synthesis session;
                Workspace.Session_id.equal snapshot.session_id captured.session
            in
            let host, save = Host.finish_restore session.host ticket ~acknowledged in
            session.host <- host;
            if save then save_presentation_preferences session else return ())))
;;

let capture_artifact_request session (tile : Workspace.Tile.t) view operation =
  Option.bind (current_project session) ~f:(fun project ->
    Artifact_view.capture
      view
      ~instance_id:session.hello.instance_id
      ~project:project.id
      operation
    |> Option.map ~f:(fun ticket -> tile.id, ticket))
;;

let timing_preload_scope session =
  Sexp.to_string
    ([%sexp_of: V1.Daemon_instance_id.t * Project_id.t option]
       (session.hello.instance_id, Option.map (current_project session) ~f:(fun p -> p.id)))
;;

let timing_background_enabled session =
  session.host.timing_preload
  && Option.is_some session.presentation_preferences_loaded
  && not (Terminal_presentation.Retained_hydration.Coordinator.busy session.hydration)
;;

let timing_detail_busy session =
  let active key snapshot =
    List.exists snapshot.Asic.Snapshot.operations ~f:(fun op ->
      String.equal key op.key
      && List.mem [ "pending"; "executing" ] op.state ~equal:String.equal)
  in
  Option.iter session.timing_detail_lane ~f:(fun (client, scope, key, floor, _) ->
    if not (phys_equal client session.client && String.equal scope (timing_preload_scope session))
       || Option.exists !floor ~f:(fun floor ->
         session.asic_applied_id >= floor
         && not (Option.exists session.asic ~f:(active key)))
    then session.timing_detail_lane <- None);
  Option.is_some session.timing_detail_lane
;;

let rec asic_request
  ?artifact_request
  ?inspection_request
  ?plan_request
  ?timing_receipt
  ?fresh_receipt
  session
  operation
  =
  let scope = timing_preload_scope session in
  let key =
    match operation with
    | Asic.Operation.Inspect_analysis { run; target; _ } ->
      Some (scope ^ Asic_inspection.analysis_index_key ~run ~target)
    | Inspect { run; domain; stage; refresh = false } when String.equal domain "timing" ->
      Some (scope ^ Asic_inspection.index_key ~run ~domain ~stage)
    | _ -> None
  in
  match
    Option.bind key ~f:(fun key ->
      List.Assoc.find session.timing_index_inflight key ~equal:String.equal)
  with
  | Some pending -> pending
  | None ->
    let finished = Ivar.create () in
    Option.iter key ~f:(fun key ->
      session.timing_index_inflight
      <- (key, Ivar.read finished) :: session.timing_index_inflight);
    let%map () =
      perform_asic_request
        ?artifact_request
        ?inspection_request
        ?plan_request
        ?timing_receipt
        ?fresh_receipt
        session
        operation
    in
    Option.iter key ~f:(fun key ->
      session.timing_index_inflight
      <- List.Assoc.remove session.timing_index_inflight key ~equal:String.equal);
    Ivar.fill_exn finished ();
    drive_timing_preload session

and perform_asic_request
  ?artifact_request
  ?inspection_request
  ?plan_request
  ?timing_receipt
  ?fresh_receipt
  session
  operation
  =
  match current_project session with
  | None -> return ()
  | Some _ when session.selecting_chip && (match operation with
      | Asic.Operation.Select_chip _ | Plan _ | Stage_fresh _ | Launch_fresh _
      | Run _ | Discover | Ensure_discovered -> true | _ -> false) ->
    session.host <- { session.host with notice = "Chip selection pending; retry after discovery" };
    return ()
  | Some project ->
    let instance_id = session.hello.instance_id in
    let client = session.client in
    let artifact_identity =
      Option.map artifact_request ~f:(fun (id, _) ->
        (Host.local session.host id).identity)
    in
    let inspection_identity =
      Option.map inspection_request ~f:(fun (id, _) ->
        (Host.local session.host id).identity)
    in
    session.asic_request_id <- session.asic_request_id + 1;
    let request_id = session.asic_request_id in
    let selecting = match operation with Asic.Operation.Select_chip _ -> true | _ -> false in
    let apply_snapshot = not session.selecting_chip in
    if selecting then (
      session.selecting_chip <- true;
      session.context_epoch <- session.context_epoch + 1;
      session.host
      <- { session.host with
           stage_generation = session.host.stage_generation + 1
         ; stage_preparation = None
         ; fresh_launch_origin = None
         });
    let epoch = session.context_epoch in
    let context = launch_context session in
    let scope = plan_scope session project in
    let planned_run = Planned_run.reset session.host.planned_run ~scope in
    let planned_run, plan_ticket =
      match operation with
      | Asic.Operation.Plan _ when Option.is_some plan_request ->
        planned_run, plan_request
      | Asic.Operation.Plan selection ->
        let planned_run, ticket = Planned_run.begin_plan planned_run selection in
        planned_run, Some ticket
      | Asic.Operation.Stage_fresh { selection; elaboration_only; _ } ->
        let planned_run, ticket =
          Planned_run.begin_fresh planned_run ~elaboration_only selection
        in
        planned_run, Some ticket
      | _ -> planned_run, None
    in
    let planned_run, launch_ticket =
      match operation with
      | Asic.Operation.Run { key; preview } ->
        let planned_run, ticket = Planned_run.begin_launch planned_run ~key preview in
        planned_run, Some ticket
      | Asic.Operation.Launch_fresh { key; intent_id } ->
        (match Planned_run.fresh_intent planned_run with
         | Some intent when String.equal intent.id intent_id ->
           let planned_run, ticket =
             Planned_run.begin_fresh_launch planned_run ~key intent
           in
           planned_run, Some ticket
         | _ -> planned_run, None)
      | _ -> planned_run, None
    in
    session.host <- { session.host with planned_run };
    let%map response =
      request session.diagnostics_file (fun () ->
        Http.Client.asic client { instance_id; project = project.id;
          operation = scoped_operation context operation })
    in
    let same_project =
      phys_equal client session.client
      && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
      && Option.value_map (current_project session) ~default:false ~f:(fun p ->
        Project_id.equal p.id project.id)
    in
    let current =
      same_project && epoch = session.context_epoch && String.equal scope (plan_scope session project)
    in
    let plan_current =
      Option.value_map plan_ticket ~default:true ~f:(fun ticket ->
        Planned_run.current_ticket session.host.planned_run ticket)
    in
    if current && selecting then session.selecting_chip <- false;
    if current && plan_current then Option.iter fresh_receipt ~f:(fun f -> f response);
    if current
    then
      Option.iter launch_ticket ~f:(fun ticket ->
        session.host
        <- { session.host with
             planned_run =
               Planned_run.launch_receipt
                 session.host.planned_run
                 ticket
                 ~floor:(session.asic_request_id + 1)
                 (Result.map response ~f:(fun _ -> ()))
           });
    if current
    then
      Option.iter plan_ticket ~f:(fun ticket ->
        (* IDs order request issuance, not daemon snapshot capture. A higher-ID Get can
           still have read the old same-selection completed task before Plan reached the
           daemon. Require a request issued after the receipt. *)
        let floor = session.asic_request_id + 1 in
        session.host
        <- { session.host with
             planned_run =
               (match operation with
                | Stage_fresh _ ->
                  Planned_run.fresh_receipt
                    session.host.planned_run
                    ticket
                    ~floor
                    (Result.bind response ~f:(fun s ->
                       Option.value_map
                         s.Asic.Snapshot.fresh_intent
                         ~default:
                           (Error "Successful staging response omitted its input intent")
                         ~f:Result.return))
                | _ ->
                  Planned_run.receipt
                    session.host.planned_run
                    ticket
                    ~floor
                    (Result.map response ~f:(fun _ -> ())))
           });
    (* A rejected/timed-out launch must release its pending view even when a newer Get
       snapshot has already arrived. Never retry a potentially accepted launch. *)
    if same_project
    then (
      match operation, response, session.view_on_allocation with
      | ( (Asic.Operation.Run { key; _ } | Launch_fresh { key; _ })
        , Error message
        , Some (pending, _) )
        when String.equal key pending ->
        session.view_on_allocation <- None;
        session.host
        <- { session.host with notice = "ASIC launch not confirmed: " ^ message }
      | _ -> ());
    (* Artifact receipts belong to a tile-local intention, not the newest Get request. A
       later poll must not suppress a matching transport failure or acknowledge a
       different retry/reopened inspector. *)
    if current
    then
      Option.iter artifact_request ~f:(fun (tile_id, ticket) ->
        reconcile_synthesis session;
        let local = Host.local session.host tile_id in
        if Option.exists artifact_identity ~f:(phys_equal local.identity)
        then
          Option.iter local.artifacts ~f:(fun view ->
            let artifacts =
              Artifact_view.apply_response
                view
                ticket
                ~instance_id:session.hello.instance_id
                ~project:project.id
                (Result.map response ~f:(fun _ -> ()))
            in
            session.host
            <- Host.set_local
                 session.host
                 tile_id
                 { local with artifacts = Some artifacts }));
    if current
    then
      Option.iter inspection_request ~f:(fun (tile_id, ticket) ->
        reconcile_synthesis session;
        Option.iter inspection_identity ~f:(fun identity ->
          session.host
          <- Terminal_presentation.Evidence_activity.inspection_receipt
               session.host
               ~tile_id
               ~identity
               ~ticket
               ~publish_notice:(request_id >= session.asic_applied_id)
               (Result.map response ~f:(fun _ -> ()))));
    if apply_snapshot && request_id >= session.asic_applied_id && current
    then (
      match response with
      | Error message ->
        if Option.is_none artifact_request
           && Option.is_none inspection_request
           && Option.is_none timing_receipt
           && (match operation with Validate_cached_summary _ -> false | _ -> true)
           && plan_current
        then session.host <- { session.host with notice = "ASIC: " ^ message }
      | Ok snapshot ->
        session.asic_applied_id <- request_id;
        let changed =
          not (Option.equal Asic.Chip_target.equal
            (Launch_preferences.chip_target session.asic) snapshot.chip_target)
        in
        if changed then
          session.host
          <- { session.host with
               stage_generation = session.host.stage_generation + 1
             ; stage_preparation = None
             ; planned_preparation = false
             ; fresh_launch_origin = None
             };
        let missing = Launch_preferences.missing_target snapshot in
        if not (Option.equal String.equal missing
                  (Option.bind session.asic ~f:Launch_preferences.missing_target))
        then Option.iter missing ~f:(fun reason ->
          session.host <- { session.host with notice = Artifact_view.safe reason });
        session.asic <- Some snapshot;
        let planned_run =
          Planned_run.receive session.host.planned_run ~revision:request_id snapshot in
        let planned_run =
          match Hashtbl.find_and_remove session.staged_contexts scope with
          | None -> planned_run
          | Some staged -> Planned_run.resume planned_run staged
        in
        session.host <- { session.host with planned_run };
        reconcile_synthesis session);
    if current && Option.is_some artifact_request then reconcile_synthesis session;
    Option.iter timing_receipt ~f:(fun receipt ->
      receipt (Result.map response ~f:(fun _ -> ())));
    if current then drive_timing_demand session

and drive_timing_demand session =
  match session.timing_demand with
  | None -> ()
  | Some (tile, client, demand) ->
    let speculative = session.host.timing_preload in
    let view = Host.inspection session.host tile.id in
    let active =
      phys_equal client session.client
      && Option.is_some (current_project session)
      && (not (Terminal_presentation.Timing_demand.is_automatic !demand)
          || (speculative && session.host.timing_preload_details > 0))
      && Option.exists session.host.registry ~f:(fun registry ->
        List.exists registry.tiles ~f:(fun current ->
          Workspace.Tile_id.equal current.id tile.id && not current.hidden))
      && Option.exists (Host.active session.host) ~f:(fun workspace ->
        Workspace.Workspace_id.equal workspace.id tile.workspace)
    in
    (match active, view, session.asic with
     | true, Some view, Some snapshot ->
        let blocked = timing_detail_busy session in
        let joining =
          Option.bind session.timing_detail_lane ~f:(fun (_, _, key, _, origin) ->
            Option.some_if
              (Option.equal Inspection_view.same_index_source origin.index view.index
               && Option.equal
                    Inspection_view.equal_observation
                    origin.observation
                    view.observation)
              key)
        in
        let next, view, request =
          Terminal_presentation.Timing_demand.step
            ~revision:session.asic_applied_id
           ?joining
           ~allow_neighbors:speculative
            ~blocked:
              (blocked
               || List.exists snapshot.operations ~f:(fun op ->
                 String.equal op.kind "inspection-detail"
                 && Terminal_presentation.Plain_rpc.active op))
           !demand
           ~view
           snapshot
       in
       (match next with
        | None -> session.timing_demand <- None
        | Some next ->
          demand := next;
          session.host <- Host.set_inspection session.host tile.id (Some view);
          Option.iter request ~f:(fun request ->
            let inspection_request =
              if request.selected
              then Some (tile.id, Inspection_view.capture view request.operation)
              else None
            in
            let timing_receipt response =
              if Option.exists session.timing_demand ~f:(fun (_, _, current) ->
                   phys_equal current demand)
              then
                demand
                := Terminal_presentation.Timing_demand.receipt
                     ~floor:(session.asic_request_id + 1)
                     !demand
                     ~ticket:request.ticket
                     response
            in
             send_timing_detail ?inspection_request ~timing_receipt session view request.operation))
      | _ -> session.timing_demand <- None)

and send_timing_detail ?inspection_request ?timing_receipt session (view : Inspection_view.t) operation =
  let scope = timing_preload_scope session in
  let client = session.client in
  let source_digest, row_id =
    match operation with
    | Asic.Operation.Inspect_detail { source_digest; row_id; _ }
    | Inspect_analysis_detail { source_digest; row_id; _ } -> source_digest, row_id
    | _ -> invalid_arg "Expected an exact timing detail operation"
  in
  let key = Inspection_view.detail_key view ~source_digest ~row_id in
  if Option.is_some timing_receipt && session.host.timing_preload
     && session.host.timing_preload_details > 0
     && List.mem
          (Timing_workspace.preload_path_ids view ~count:session.host.timing_preload_details)
          row_id ~equal:String.equal
  then
    Option.iter view.index ~f:(fun index ->
      let module P = Terminal_presentation.Timing_preload in
      let source = P.detail_source view index in
      session.timing_detail_preload
      <- P.remember
           session.timing_detail_preload
           ~scope
           ~key:(P.detail_attempt_key ~source ~row_id));
  let floor = ref None in
  session.timing_detail_lane <- Some (client, scope, key, floor, view);
  let receipt response =
    if phys_equal client session.client
       && String.equal scope (timing_preload_scope session)
       && Option.exists session.timing_detail_lane ~f:(fun (_, _, _, current, _) ->
         phys_equal current floor)
    then (
      (* Even an uncertain/failed HTTP receipt may have reached the daemon. *)
      floor := Some (session.asic_request_id + 1);
      Option.iter timing_receipt ~f:(fun receipt -> receipt response))
  in
  don't_wait_for (asic_request ?inspection_request ~timing_receipt:receipt session operation)

and drive_timing_preload session =
  let module P = Terminal_presentation.Timing_preload in
  (* Always give the current highlighted/explicit demand the next available slot. *)
  drive_timing_demand session;
  let scope = timing_preload_scope session in
  let speculative = timing_background_enabled session in
  let stock_paths =
    if speculative then List.map (Host.builtin_timing_paths session.host) ~f:fst else []
  in
  let inspection_active =
    timing_detail_busy session
    || not (List.is_empty session.timing_index_inflight)
    || Option.exists session.asic ~f:(fun snapshot ->
      List.exists snapshot.operations ~f:(fun op ->
        List.mem [ "inspection"; "inspection-detail" ] op.kind ~equal:String.equal
        && List.mem [ "pending"; "executing" ] op.state ~equal:String.equal))
  in
  (* The HTTP receipt only acknowledges queued work. The shared automatic index lane
     stays occupied until a later snapshot publishes the index or a terminal failure. *)
  Option.iter session.timing_preload_receipt ~f:(fun (flight_scope, attempt, key, floor) ->
    if not (String.equal scope flight_scope)
    then session.timing_preload_receipt <- None
    else if session.asic_applied_id >= floor
    then
      Option.iter session.asic ~f:(fun snapshot ->
        let operation =
          List.find snapshot.operations ~f:(fun op -> String.equal op.key key)
        in
        let terminal =
          Option.value_map operation ~default:true ~f:(fun op ->
            not (List.mem [ "pending"; "executing" ] op.state ~equal:String.equal))
        in
        if terminal
        then (
          session.timing_preload_receipt <- None;
          session.timing_preload <- P.finish session.timing_preload ~scope ~key:attempt;
          session.host
          <- { session.host with
               timing =
                 List.map session.host.timing ~f:(fun (id, view) ->
                    if String.equal (P.index_attempt_key view) attempt
                   then
                     ( id
                     , { view with
                         index_loading = false
                       ; error =
                           (if Option.is_some view.index
                            then None
                            else
                              Some
                                (Option.bind operation ~f:(fun op -> op.error)
                                 |> Option.value
                                      ~default:
                                        "Timing index unavailable · Inspect/refresh to \
                                         retry"))
                       } )
                   else id, view)
             })));
  let visible = Host.visible_timing session.host |> Option.map ~f:fst in
  let candidates =
    let candidate tile ~visible =
      Option.bind (Host.timing session.host tile) ~f:(fun view ->
        if Option.is_none view.index
           && Option.exists session.asic ~f:(fun snapshot ->
             Terminal_presentation.Overview_tiles.timing_index_available snapshot view ~visible)
        then Some (P.index_attempt_key view, (tile, view))
        else None)
    in
    let hidden = List.filter_map stock_paths ~f:(candidate ~visible:false) in
    Option.to_list (Option.bind visible ~f:(candidate ~visible:true)) @ hidden
  in
  let planner, next =
    P.step
      session.timing_preload
      ~scope
      ~enabled:(not session.selecting_chip)
      ~interactive:inspection_active
      ~candidates:(List.map candidates ~f:fst)
  in
  session.timing_preload <- planner;
  Option.iter next ~f:(fun attempt ->
    let client = session.client in
    let tile, view = List.Assoc.find_exn candidates attempt ~equal:String.equal in
    let key = Inspection_view.index_key view in
    let epoch = view.workspace_epoch in
    session.host
    <- Host.set_timing session.host tile { view with index_loading = true; error = None };
    let timing_receipt response =
      if String.equal scope (timing_preload_scope session)
      then
        (match response with
         | Ok () ->
           session.timing_preload_receipt <- Some (scope, attempt, key, session.asic_request_id + 1)
         | Error _ ->
           session.timing_preload <- P.finish session.timing_preload ~scope ~key:attempt);
      if phys_equal client session.client && String.equal scope (timing_preload_scope session)
      then
        Option.iter (Host.timing session.host tile) ~f:(fun current ->
          if String.equal (P.index_attempt_key current) attempt
             && Option.equal String.equal epoch current.workspace_epoch
          then (
            let error =
              match response, current.index with
              | Error message, _ -> Some message
              | Ok (), None -> None
              | Ok (), Some _ -> None
            in
            session.host
            <- Host.set_timing
                 session.host
                 tile
                 { current with
                   index_loading = Result.is_ok response && Option.is_none current.index
                 ; error
                 }))
    in
    don't_wait_for
      (asic_request
         ~timing_receipt
         session
         (Inspection_view.operation ~refresh:false view)));
  if speculative
     && Option.is_none next
     && not inspection_active
     && Option.is_none planner.running
     && Option.is_some (current_project session)
     && not session.selecting_chip
     && session.host.timing_preload_details > 0
  then
    Option.iter session.asic ~f:(fun snapshot ->
      let candidates =
        List.concat_map (Option.to_list visible @ stock_paths) ~f:(fun tile ->
          Option.value_map (Host.timing session.host tile) ~default:[] ~f:(fun view ->
            P.detail_candidates view snapshot ~count:session.host.timing_preload_details))
      in
      let details, next =
        P.step
          session.timing_detail_preload
          ~scope ~enabled:true ~interactive:false ~candidates:(List.map candidates ~f:fst)
      in
      session.timing_detail_preload <- details;
      Option.iter next ~f:(fun key ->
        let view, operation = List.Assoc.find_exn candidates key ~equal:String.equal in
        (* The shared lane owns serialization through daemon completion. The planner
           only keeps the finite attempt ledger. *)
        session.timing_detail_preload <- P.finish details ~scope ~key;
        send_timing_detail session view operation))
;;

let artifact_export_notice session tile_id message =
  let message = Artifact_view.safe message in
  session.host <- { session.host with notice = message };
  let local = Host.local session.host tile_id in
  Option.iter local.artifacts ~f:(fun view ->
    session.host
    <- Host.set_local
         session.host
         tile_id
         { local with artifacts = Some { view with external_notice = Some message } });
  append_diagnostic session.diagnostics_file message
;;

let export_artifact_text session tile_id ~viewer (reference : Asic_artifact.Reference.t) =
  let target =
    Host_view.run_label reference.run ^ " / " ^ Artifact_view.safe reference.label
  in
  let notice message =
    artifact_export_notice session tile_id (message ^ " — " ^ target)
  in
  if session.artifact_export_busy
  then (
    notice "Another external text export is in progress";
    return ())
  else (
    match current_project session with
    | None ->
      notice "Export requires an open project";
      return ()
    | Some project ->
      session.artifact_export_busy <- true;
      let client = session.client in
      let instance_id = session.hello.instance_id in
      let project_id = project.id in
      notice "Exporting sanitized text (≤16 MiB, ≤120 seconds)";
      Monitor.protect
        ~finally:(fun () ->
          session.artifact_export_busy <- false;
          return ())
        (fun () ->
          let scope = launch_context session in
          let call operation =
            let%map response =
              request session.diagnostics_file (fun () ->
                Http.Client.asic client { instance_id; project = project_id; operation = scoped_operation scope operation })
            in
            Result.map_error response ~f:Error.of_string
          in
          let fetch ~(reference : Asic_artifact.Reference.t) ~offset ~limit ~check =
            let key =
              Asic_artifact.read_key
                ~run:reference.run
                ~artifact_id:reference.id
                ~offset
                ~limit
            in
            let rec poll remaining response =
              check ();
              let owner_current =
                V1.Daemon_instance_id.equal instance_id session.hello.instance_id
                && Option.value_map (current_project session) ~default:false ~f:(fun p ->
                  Project_id.equal p.id project_id)
              in
              if not owner_current
              then return (Or_error.error_string "Export daemon/project changed")
              else (
                match response with
                | Error error -> return (Error error)
                | Ok (snapshot : Asic.Snapshot.t) ->
                  if not
                       (List.exists
                          snapshot.artifacts
                          ~f:(Artifact_export.same_reference reference))
                  then
                    return
                      (Or_error.error_string
                         "Export artifact reference changed or expired")
                  else (
                    match Plain_rpc.progress ~wait:true [ key ] snapshot with
                    | Failed error -> return (Or_error.error_string error)
                    | Complete ->
                      return
                        (List.find snapshot.artifact_pages ~f:(fun page ->
                           Run_ref.equal page.run reference.run
                           && String.equal page.artifact_id reference.id
                           && String.equal
                                page.terminal_attempt
                                reference.terminal_attempt
                           && String.equal page.sha256 reference.sha256
                           && page.offset = offset
                           && page.limit = limit)
                         |> Or_error.of_option
                              ~error:
                                (Error.of_string
                                   "Export page expired or identity changed; retry \
                                    explicitly"))
                    | Pending ->
                      if remaining = 0
                      then
                        return
                          (Or_error.error_string
                             "Export read observation budget exhausted")
                      else (
                        let%bind () = Clock.after (Time_float.Span.of_ms 100.) in
                        check ();
                        let%bind response = call Get in
                        poll (remaining - 1) response)))
            in
            check ();
            let%bind response =
              call
                (Read_artifact
                   { run = reference.run; artifact_id = reference.id; offset; limit })
            in
            poll 1200 response
          in
          let publish payload =
            let%map result = Artifact_export.publish_private payload in
            Result.iter result ~f:(fun path ->
              notice
                ("Sanitized text saved: " ^ path ^ " (retained; metadata.sexp alongside)"));
            result
          in
          let%map result =
            Artifact_export.run
              ~viewer
              ~reference
              ~fetch
              ~publish
              ~launch:Artifact_export.launch_viewer
          in
          match result with
          | Ok path ->
            notice ("Sanitized text: " ^ path ^ " (retained; metadata.sexp alongside)")
          | Error error ->
            notice
              ("External text export failed: "
               ^ Artifact_view.safe (Error.to_string_hum error))))
;;

let export_artifact_binary session tile_id ~viewer (reference : Asic_artifact.Reference.t)
  =
  let notice = artifact_export_notice session tile_id in
  if session.artifact_export_busy
  then (
    notice "Another artifact export is in progress";
    return ())
  else (
    match current_project session with
    | None ->
      notice "Binary export requires an open project";
      return ()
    | Some project ->
      session.artifact_export_busy <- true;
      let instance_id = session.hello.instance_id in
      let client = session.client in
      let owner_current () =
        phys_equal client session.client
        && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
        && Option.value_map (current_project session) ~default:false ~f:(fun p ->
          Project_id.equal p.id project.id)
      in
      Monitor.protect
        ~finally:(fun () ->
          session.artifact_export_busy <- false;
          return ())
        (fun () ->
          let scope = launch_context session in
          let call operation =
            let%map result =
              request session.diagnostics_file (fun () ->
                Http.Client.asic client { instance_id; project = project.id; operation = scoped_operation scope operation })
            in
            Result.map_error result ~f:Error.of_string
          in
          let fetch ~(reference : Asic_artifact.Reference.t) ~offset ~limit ~check =
            let key =
              Asic_artifact.byte_read_key
                ~run:reference.run
                ~artifact_id:reference.id
                ~offset
                ~limit
            in
            let rec poll remaining response =
              check ();
              if not (owner_current ())
              then return (Or_error.error_string "Binary export owner changed")
              else (
                match response with
                | Error e -> return (Error e)
                | Ok (snapshot : Asic.Snapshot.t) ->
                  if not
                       (List.exists
                          snapshot.artifacts
                          ~f:(Artifact_export.same_reference reference))
                  then
                    return
                      (Or_error.error_string "Binary export reference changed or expired")
                  else (
                    match Plain_rpc.progress ~wait:true [ key ] snapshot with
                    | Failed e -> return (Or_error.error_string e)
                    | Complete ->
                      return
                        (List.find snapshot.artifact_byte_pages ~f:(fun p ->
                           Run_ref.equal p.run reference.run
                           && String.equal p.artifact_id reference.id
                           && String.equal p.terminal_attempt reference.terminal_attempt
                           && String.equal p.sha256 reference.sha256
                           && p.offset = offset
                           && p.limit = limit)
                         |> Or_error.of_option
                              ~error:
                                (Error.of_string
                                   "Exact binary page expired; retry explicitly"))
                    | Pending ->
                      if remaining = 0
                      then
                        return
                          (Or_error.error_string
                             "Binary page observation budget exhausted")
                      else (
                        let%bind () = Clock.after (Time_float.Span.of_ms 100.) in
                        check ();
                        let%bind response = call Get in
                        poll (remaining - 1) response)))
            in
            check ();
            let%bind response =
              call
                (Read_artifact_bytes
                   { run = reference.run; artifact_id = reference.id; offset; limit })
            in
            poll 1200 response
          in
          notice "Exporting exact binary (≤16 MiB); verifying SHA256 before launch";
          let%map result =
            Artifact_binary_export.run
              ~viewer
              ~reference
              ~fetch
              ~current:owner_current
              ~launch:(fun ~prog ~args ->
                if owner_current ()
                then Artifact_export.launch_viewer ~prog ~args
                else
                  return
                    (Or_error.error_string "Binary export owner changed before launch"))
          in
          match result with
          | Ok path ->
            notice ("Verified binary retained: " ^ path ^ " (metadata.sexp alongside)")
          | Error e -> notice ("Binary export failed: " ^ Error.to_string_hum e)))
;;

let add_default_tiles session (registry : Workspace.Snapshot.t) workspace =
  ignore (registry : Workspace.Snapshot.t);
  match Host.definition workspace with
  | None -> return ()
  | Some definition ->
    mutate_workspace
      session
      (Silver_workspaces.Definition.apply definition ~workspace:workspace.id)
;;

let reconcile_primary_fpga_overview session =
  let fpga = session.fpga in
  match session.host.registry, fpga_target fpga with
  | Some snapshot, Some target when not fpga.overview_checked ->
     if session.registry_busy
     then return ()
     else (
       fpga.overview_checked <- true;
       if not (fpga_layout_editable session)
       then return ()
       else (
         let apply plan =
           match session.host.registry with
           | Some registry when phys_equal session.fpga fpga ->
             (match plan registry with
              | None -> return ()
              | Some mutation ->
                mutate_workspace session ~expected_revision:registry.revision
                  ~current:(fun () ->
                    phys_equal session.fpga fpga && fpga_layout_editable session
                    && Option.exists session.host.registry ~f:(fun current ->
                      Workspace.Session_id.equal current.session_id snapshot.session_id
                      && current.revision = registry.revision
                      && Option.exists (plan current) ~f:(Workspace.Mutation.equal mutation)))
                  mutation)
           | _ -> return ()
         in
         let in_main_window plan registry =
           Option.bind (List.hd registry.Workspace.Snapshot.windows) ~f:(fun window ->
             plan registry ~window:window.id)
         in
         let%bind () =
           apply (in_main_window (fun registry ~window ->
             Presets.Primary_fpga_overview.duplicate registry ~window
               ~kind:(fpga_layout_kind target.kind)
               ~personalized:(fpga_workspace_personalized session registry)
             |> Option.map ~f:fst))
         in
         if List.mem session.hello.capabilities
              Workspace.Mutation.fpga_layout_definition_capability ~equal:String.equal
         then
           apply (in_main_window (fun registry ~window ->
             Presets.Primary_fpga_overview.clock_upgrade registry ~window ~replacement:(fun preset ->
               Option.value_or_thunk (fpga_repository_overview session preset) ~default:(fun () ->
                 Presets.builtins preset |> Or_error.ok_exn))))
         else return ()))
  | _ -> return ()
;;

let initialize_host_layout session =
  let layout_checked = session.fpga.layout_checked in
  let%bind () = load_fpga_layout session in
  let operation =
    Option.bind session.host.registry ~f:(fun snapshot ->
      if not snapshot.configuration_pending
      then Presets.startup_operation snapshot
      else (
        let asic =
          Option.exists (fpga_root session) ~f:(fun root -> asic_configured session ~root)
        in
        let context : Presets.Project.context =
          match fpga_target ~allow_fallback:(not asic) session.fpga with
          | Some target ->
            let kind = fpga_layout_kind target.kind in
            if asic then Mixed_fpga kind else Fpga_only kind
          | None ->
            let has_fpga_targets =
              match session.fpga.catalog with
              | Ok (Some catalog) -> not (List.is_empty (Fpga_ui.targets catalog))
              | _ -> false
            in
            if asic && not has_fpga_targets then Chip else Generic
        in
        let selected =
          Presets.Project.startup_layout
            ~explicit:session.workspace_config ~project:session.fpga.project_layout ~context
        in
        Presets.startup_operation ~selected snapshot))
  in
  let%map () =
    match operation with
    | Some operation -> workspace_request session operation
    | None -> reconcile_primary_fpga_overview session
  in
  if not layout_checked
  then Option.iter session.fpga.layout_notice ~f:(fun notice ->
    session.host <- { session.host with notice = Artifact_view.safe notice })
;;

let simulation_request_unchecked session tile_id (operation : Simulation.Operation.t) =
  match current_project session with
  | None -> return ()
  | Some project ->
    let instance_id = session.hello.instance_id in
    let local = Host.local session.host tile_id in
    let client = session.client in
    let shared =
      Option.exists (Host.simulation_tile session.host tile_id) ~f:(fun tile ->
        Testing_workspace.is_pane tile.kind)
    in
    if shared
    then (
      let scope = Project_id.to_string project.id in
      session.host <- Host.establish_testing_scope session.host tile_id ~scope;
      let identity, _, state = Option.value_exn (Host.testing session.host tile_id) in
      let state =
        match operation with
        | Discover ->
          Testing_workspace.update_catalog state Simulation_catalog.begin_discovery
        | _ -> state
      in
      session.host
      <- Host.set_testing
           session.host
           tile_id
           (identity, scope, Testing_workspace.begin_request state))
    else
      session.host
      <- Host.set_simulation
           session.host
           tile_id
           (Simulation_view.begin_request (Host.simulation session.host tile_id));
    let shared_identity =
      Option.map (Host.testing session.host tile_id) ~f:(fun (identity, _, _) -> identity)
    in
    let view = Host.simulation session.host tile_id in
    let%bind response =
      request session.diagnostics_file (fun () ->
        Http.Client.simulation client { instance_id; project = project.id; operation })
    in
    if phys_equal client session.client
       && (if shared
           then
             Option.equal
               phys_equal
               shared_identity
               (Option.map (Host.testing session.host tile_id) ~f:(fun (identity, _, _) ->
                  identity))
           else phys_equal local.identity (Host.local session.host tile_id).identity)
       && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
       && Option.value_map (current_project session) ~default:false ~f:(fun p ->
         Project_id.equal p.id project.id)
    then (
      let response =
        if shared
        then
          Result.map response ~f:(fun (snapshot : Simulation.Snapshot.t) ->
            { snapshot with
              discovery_job =
                Option.filter snapshot.discovery_job ~f:(fun id ->
                  not
                    (List.exists (project_jobs session) ~f:(fun job ->
                       Job_id.equal job.id id
                       &&
                       match job.state with
                       | Complete | Failed | Cancelled -> true
                       | _ -> false)))
            })
        else response
      in
      session.host
      <- (if shared
          then
            Host.update_testing session.host tile_id (fun state ->
              Testing_workspace.receive
                state
                ~ticket:view.request
                ~selected:view.attempt
                operation
                response)
          else
            Host.set_simulation
              session.host
              tile_id
              (Simulation_view.receive
                 (Host.simulation session.host tile_id)
                 ~ticket:view.request
                 ~selected:view.attempt
                 operation
                 response));
      let simulation = Host.simulation session.host tile_id in
      match Simulation_view.detail simulation with
      | Some d when simulation.logs || shared ->
        (match List.find (project_jobs session) ~f:(fun j -> Job_id.equal j.id d.job) with
         | Some job ->
           don't_wait_for (read_job_log session (Some job));
           return ()
         | None ->
           (log_state session d.job).fetch
           <- Presentation.Log_fetch.Error
                "Job logs unavailable in this daemon; normalized historical results \
                 remain readable";
           return ())
      | _ -> return ())
    else return ()
;;

let simulation_request session tile (operation : Simulation.Operation.t) =
  match operation, current_project session with
  | Launch { discovery_digest; selection; _ }, Some project ->
    (* Form confirmation and quick run share this guard. The view's busy flag is
       unsuitable: unrelated background observations also set and clear it.
        Parameter bindings are keyed; preserve the requested case order. *)
    let client = session.client in
    let canonical =
      { selection with
        parameters = List.sort selection.parameters ~compare:[%compare: string * string]
      }
    in
    let pending (owner, id, digest, inputs) =
      phys_equal owner client
      && Project_id.equal id project.id
      && String.equal digest discovery_digest
      && Simulation.Selection.equal inputs canonical
    in
    if List.exists session.simulation_launches_pending ~f:pending
    then (
      session.host
      <- { session.host with notice = "Simulation launch already in flight; duplicate ignored" };
      return ())
    else (
      session.simulation_launches_pending
      <- (client, project.id, discovery_digest, canonical)
         :: session.simulation_launches_pending;
      Monitor.protect
        ~run:`Now
        ~finally:(fun () ->
          session.simulation_launches_pending
          <- List.filter session.simulation_launches_pending ~f:(Fn.non pending);
          return ())
        (fun () -> simulation_request_unchecked session tile operation))
  | _ -> simulation_request_unchecked session tile operation
;;

let waveform_target host =
  Option.bind host.Host.registry ~f:(fun registry ->
    let active = Host.active host in
    let stock (workspace : Workspace.Arrangement.t) =
      Option.equal String.equal workspace.preset (Some Waveforms.definition.id)
    in
    match Option.filter active ~f:stock with
    | Some _ as active -> active
    | None ->
      List.find (Workspace.open_workspaces registry) ~f:(fun workspace ->
        stock workspace
        && Option.exists active ~f:(fun active ->
          Workspace.Window_id.equal active.window workspace.window)))
;;

let waveform_testing_tile host =
  Option.bind (waveform_target host) ~f:(fun waveforms ->
    if Option.is_some (Host.waveform_pin host waveforms.id)
    then None
    else
      Option.bind host.registry ~f:(fun registry ->
        List.find_map (Workspace.open_workspaces registry) ~f:(fun workspace ->
          if Option.equal String.equal workspace.preset (Some "testing")
             && Workspace.Window_id.equal waveforms.window workspace.window
          then List.find registry.tiles ~f:(fun tile ->
            Workspace.Workspace_id.equal tile.workspace workspace.id
            && Testing_workspace.is_pane tile.kind)
          else None)))
;;

let refresh_simulation session =
  let reads = session.retained_reads in
  let client = session.client in
  let tiles = Host.tiles session.host in
  let background =
    if session.waveform_preferences_ready
       && not session.waveform_preferences_failed
       && Option.is_none session.waveform_preferences_pending
       && Terminal_presentation.Retained_hydration.Load.ready session.navigation_loaded
       && Option.is_none session.navigation_pending
    then
      Option.bind (waveform_testing_tile session.host) ~f:(fun tile ->
        if List.exists tiles ~f:(fun active ->
          Testing_workspace.is_pane active.kind
          && Workspace.Workspace_id.equal active.workspace tile.workspace)
        then None
        else
          Option.bind (current_project session) ~f:(fun project ->
            session.host <- Host.establish_testing_scope session.host tile.id
                ~scope:(Project_id.to_string project.id);
            let identity = Host.simulation_identity session.host tile.id in
            let sequence = session.snapshot.cursor.sequence in
            let view = Host.simulation session.host tile.id in
            if view.busy
               || Option.exists session.waveform_testing_observed
                    ~f:(fun (owner, token, seen) ->
                      phys_equal client owner && phys_equal identity token && seen = sequence)
            then None
            else (
              session.waveform_testing_observed <- Some (client, identity, sequence);
              Some tile)))
    else None
  in
  let refresh (tile : Workspace.Tile.t) =
    Option.iter (current_project session) ~f:(fun project ->
      session.host
      <- Host.establish_testing_scope
           session.host
           tile.id
           ~scope:(Project_id.to_string project.id));
    let identity = Host.simulation_identity session.host tile.id in
    let project = Option.map (current_project session) ~f:(fun p -> p.id) in
    Terminal_presentation.Retained_hydration.run
      reads
      ~key:
        (Sexp.to_string_mach
           ([%sexp_of: string * string * string * string option]
              ( "simulation"
              , Workspace.Workspace_id.to_string tile.workspace
              , (if Testing_workspace.is_pane tile.kind
                 then ""
                 else Workspace.Tile_id.to_string tile.id)
              , (Host.simulation session.host tile.id).attempt )))
      (fun () ->
        Terminal_presentation.Retained_hydration.refresh_simulation
          ~current:(fun () ->
            if phys_equal client session.client
               && phys_equal identity (Host.simulation_identity session.host tile.id)
               && Option.equal
                    Project_id.equal
                    project
                    (Option.map (current_project session) ~f:(fun p -> p.id))
            then Some (Host.simulation session.host tile.id)
            else None)
           ~request:(simulation_request session tile.id))
  in
  Option.iter background ~f:(fun tile -> don't_wait_for (refresh tile));
  tiles
  |> List.filter ~f:(fun tile -> Host.simulation_kind tile.kind)
  |> List.fold ~init:[] ~f:(fun acc tile ->
    if Testing_workspace.is_pane tile.kind
       && List.exists acc ~f:(fun old ->
         Testing_workspace.is_pane old.Workspace.Tile.kind
         && Workspace.Workspace_id.equal old.workspace tile.workspace)
    then acc
    else acc @ [ tile ])
  |> Deferred.List.iter ~how:`Parallel ~f:refresh
;;

(** This retained-state lane never waits on Updates, waveform or log I/O. *)
let preparation_request
  ?(accept = fun () -> true)
  ?(on_snapshot = fun _ -> Deferred.unit)
  session
  operation
  =
  if (not (accept ()))
     || not
          (List.mem session.hello.capabilities Preparation.capability ~equal:String.equal)
  then return ()
  else (
    match current_project session with
    | None -> return ()
    | Some project ->
      let client = session.client in
      session.preparation_request_id <- session.preparation_request_id + 1;
      let request_id = session.preparation_request_id in
      let instance_id = session.hello.instance_id in
      let%bind result =
        request session.diagnostics_file (fun () ->
          Http.Client.preparation
            client
            { Preparation.Request.instance_id; project = project.id; operation })
      in
      if (not (accept ()))
         || (not (phys_equal client session.client))
         || (not (V1.Daemon_instance_id.equal instance_id session.hello.instance_id))
         || not
              (Option.exists (current_project session) ~f:(fun p ->
                 Project_id.equal p.id project.id))
      then return ()
      else (
        match result with
        | Error message ->
          session.host
          <- { session.host with
               notice = message
             ; stage_preparation =
                 (match operation with
                  | Stage _ | Launch_staged _ ->
                    Some ("PREPARATION stage/launch unavailable: " ^ message)
                  | _ -> session.host.stage_preparation)
             };
          return ()
        | Ok snapshot ->
          if request_id = session.preparation_request_id
          then session.host <- { session.host with preparation = Some snapshot };
          let%bind () = on_snapshot snapshot in
          let jobs =
            Terminal_presentation.Preparation_view.attempts (Some snapshot)
            |> List.concat_map ~f:(fun a ->
              Option.to_list a.build_job @ Option.to_list a.emission_job)
          in
          let jobs =
            jobs
            @ List.filter (project_jobs session) ~f:(fun j ->
              Build_tool.is_job "test" j || Build_tool.is_job "build" j)
          in
          Deferred.List.iter jobs ~how:`Sequential ~f:(fun j ->
            read_job_log_id session (Some j.id))))
;;

let hydrate_retained ?(reschedule = false) session =
  let client = session.client in
  (* Discovery is a project-level background request, not a tile action. In
     particular, do not take a tile's request ticket or await it in hydration;
     the existing Simulation Get lane owns publication to the views. *)
  let discover_simulation_on_idle () =
    Option.iter
      (Terminal_presentation.Retained_hydration.Simulation_discovery.begin_request
         session.simulation_discovery
         ~capabilities:session.hello.capabilities
         ~instance_id:session.hello.instance_id
         ~project:(Option.map (current_project session) ~f:(fun p -> p.id)))
      ~f:(fun payload ->
        don't_wait_for
          (let%map (_ : (Simulation.Snapshot.t, string) Result.t) =
             request session.diagnostics_file (fun () -> Http.Client.simulation client payload)
           in
           ()))
  in
  let discover_on_open () =
    (* Only native hydration opts in. Get stays passive for API consumers and
       the existing snapshot lane delivers completion without a new poller. *)
    if phys_equal client session.client
       && not session.catalog_open_checked
       && List.mem session.hello.capabilities Asic.automatic_discovery_capability
            ~equal:String.equal
    then (
      let configured =
        Option.exists session.asic ~f:(fun s -> s.configured)
        || Option.exists session.host.preparation ~f:(fun s ->
          Preparation.Availability.equal s.availability Available)
      in
      if configured || (Option.is_some session.asic && Option.is_some session.host.preparation)
      then session.catalog_open_checked <- true;
      if configured then asic_request session Ensure_discovered else return ())
    else return ()
  in
  Terminal_presentation.Retained_hydration.Coordinator.request
    session.hydration
    ~reschedule
    ~idle:(fun () ->
      if phys_equal client session.client
      then (
        discover_simulation_on_idle ();
        save_navigation_preferences session)
      else return ())
    (fun () ->
      if not (phys_equal client session.client)
      then return ()
      else
        Deferred.all_unit
          [ Terminal_presentation.Retained_hydration.run
              session.retained_reads
              ~key:"preparation"
              (fun () ->
                 let%bind () = preparation_request session Get in
                 discover_on_open ())
          ; Terminal_presentation.Retained_hydration.run
              session.retained_reads
              ~key:"asic"
              (fun () ->
                 let%bind () = asic_request session Get in
                 discover_on_open ())
          ; (let%bind () = load_preferences session in
             let%bind () = load_presentation_preferences session in
             let%bind () = load_waveform_display_preferences session in
             let%bind () = load_waveform_preferences session in
             let%bind () = load_navigation_preferences session in
             let%bind () =
               if phys_equal client session.client
                then workspace_request ~poll:true session Get
               else return ()
             in
             if not (phys_equal client session.client)
             then return ()
             else (
               apply_navigation_preferences session;
               Option.iter (current_project session) ~f:(reconcile_launch_context session);
               reconcile_synthesis session;
               refresh_simulation session))
          ])
;;

let activate_workspace ?(browse = false) session id =
  if Option.exists session.host.registry ~f:(fun s -> Workspace.is_workspace_open s id)
  then (
    if not (Option.equal Workspace.Workspace_id.equal session.host.active (Some id))
    then (
      hide_terminal session;
      Editor_workspace.cancel session.editor;
      session.painted_editor <- None;
      if Workspace.Workspace_id.equal id Workspace.Editor.workspace_id
      then (
        session.editor.origin <-
          Option.map (Host.capture session.host) ~f:(fun capture ->
            { Editor_workspace.registry = capture.session; workspace = capture.workspace });
        session.show_connection_details <- false;
        session.hierarchy_view <- None;
        session.artifact_view <- None;
        session.browser <- None));
    clear_waveform_transients session;
    session.navigation_revision <- session.navigation_revision + 1;
    session.timing_demand <- None;
    session.waveform_visible <- false;
    session.waveform_generation <- session.waveform_generation + 1;
    if browse then session.editor.companion_focused <- false;
    session.host <- Host.switch ~browse session.host id;
    Option.iter (current_project session) ~f:(reconcile_launch_context session);
     reconcile_synthesis session;
     don't_wait_for (refresh_simulation session);
    don't_wait_for (hydrate_retained ~reschedule:true session))
;;

let new_waveform_runtime ~owner ~registry ~automatic pin token previous =
  let view, restore_navigation =
    match previous with
    | Some old when Waveforms.equal_pin old.pin pin ->
      Waveform_view.remember old.view, true
    | _ ->
      ( Waveform_view.create
          ~project:(Project_id.to_string pin.Waveforms.project)
          pin.artifact
      , false )
  in
  { pin
  ; token
  ; automatic
  ; owner
  ; registry
  ; epoch = ref ()
  ; view
  ; prepared = None
  ; loading = false
  ; restore_navigation
  ; artifacts = []
  ; picker_index = 0
  ; picker_status = "Reading artifacts of pinned attempt"
  ; metadata_loaded = false
  ; metadata_busy = false
  ; logs = { next_offset = 0; records = []; fetch = Presentation.Log_fetch.Not_requested }
  ; log_busy = false
  }
;;

let automatic_waveform_pin session =
  let open Result.Let_syntax in
  let%bind project =
    current_project session |> Result.of_option ~error:"No open project"
  in
  let%bind project_key =
    Or_error.try_with (fun () -> fst (preference_context session))
    |> Result.map_error ~f:Error.to_string_hum
  in
  let%bind tile =
    waveform_testing_tile session.host |> Result.of_option ~error:"No Testing workspace"
  in
  let%bind state =
    Host.testing session.host tile.id
    |> Option.bind ~f:(fun (_, scope, state) ->
      Option.some_if (String.equal scope (Project_id.to_string project.id)) state)
    |> Result.of_option ~error:"No observed Testing attempt"
  in
  let%map detail, artifact = Testing_workspace.intended_waveform state in
  { Waveforms.project_key
  ; project = project.id
  ; artifact
  ; log = Job { instance_id = session.hello.instance_id; job = detail.job }
  }
;;

let reconcile_waveform_workspaces session =
  let automatic =
    if session.waveform_preferences_ready
       && Option.is_none session.waveform_preferences_pending
       && not session.waveform_preferences_failed
       && Terminal_presentation.Retained_hydration.Load.ready session.navigation_loaded
       && Option.is_none session.navigation_pending
    then
      waveform_target session.host
      |> Option.bind ~f:(fun workspace ->
        if Option.is_some (Host.waveform_pin session.host workspace.id)
        then None
        else
          Result.ok (automatic_waveform_pin session)
          |> Option.map ~f:(fun pin ->
            Workspace.Workspace_id.to_string workspace.id, pin))
    else None
  in
  let old = session.waveform_workspaces in
  let registry = Option.map session.host.registry ~f:(fun registry -> registry.session_id) in
  let owned (rt : waveform_runtime) =
    phys_equal rt.owner session.client
    && Option.equal Workspace.Session_id.equal rt.registry registry
  in
  let runtime key ~automatic token pin =
    let previous = List.Assoc.find old key ~equal:String.equal in
    match previous with
    | Some rt
      when owned rt
           && Bool.equal rt.automatic automatic
           && (automatic || phys_equal rt.token token)
           && Waveforms.equal_pin rt.pin pin -> rt
    | Some rt
      when owned rt
           && rt.automatic && not automatic
           && Waveforms.equal_pin rt.pin pin
           && (match rt.view.loaded with Ready _ -> true | _ -> false) ->
      let pinned =
        new_waveform_runtime ~owner:session.client ~registry ~automatic pin token None
      in
      { pinned with view = rt.view; prepared = rt.prepared }
    | _ -> new_waveform_runtime ~owner:session.client ~registry ~automatic pin token previous
  in
  session.waveform_workspaces
  <- List.map session.host.waveforms ~f:(fun (key, (token, pin)) ->
       key, runtime key ~automatic:false token pin)
     @ (Option.to_list automatic
        |> List.map ~f:(fun (key, pin) -> key, runtime key ~automatic:true (ref ()) pin))
;;

let waveform_current session workspace rt =
  let epoch = rt.epoch in
  let client = session.client
  and instance_id = session.hello.instance_id in
  let project = Option.map (current_project session) ~f:(fun p -> p.id) in
  fun () ->
    phys_equal epoch rt.epoch
    && phys_equal client session.client
    && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
    && Option.equal Workspace.Session_id.equal rt.registry
         (Option.map session.host.registry ~f:(fun registry -> registry.session_id))
    && Option.equal
         Project_id.equal
         project
         (Option.map (current_project session) ~f:(fun p -> p.id))
    && (if rt.automatic
        then
          Option.exists
            (waveform_target session.host)
            ~f:(fun target -> Workspace.Workspace_id.equal workspace target.id)
          && Option.exists
               (List.Assoc.find session.waveform_workspaces
                  (Workspace.Workspace_id.to_string workspace) ~equal:String.equal)
               ~f:(phys_equal rt)
          && Option.is_none (Host.waveform_pin session.host workspace)
          && (match automatic_waveform_pin session with
              | Ok pin -> Waveforms.equal_pin rt.pin pin
              | Error _ -> false)
        else
          Option.exists (Host.waveform_identity session.host workspace)
            ~f:(phys_equal rt.token)
          && Option.exists (Host.waveform_pin session.host workspace)
               ~f:(Waveforms.equal_pin rt.pin))
    &&
    match Or_error.try_with (fun () -> fst (preference_context session)) with
    | Ok key -> String.equal key rt.pin.project_key
    | Error _ -> false
;;

let read_waveform_bytes session artifact ~current =
  match current_project session with
  | None -> return (Or_error.error_string "Project unavailable")
  | Some project ->
    let client = session.client
    and instance_id = session.hello.instance_id in
    let parsed = ref None in
    let%map result =
      match Simulation_export.embedded_vcd artifact with
      | Error e -> return (Error e)
      | Ok () ->
        Simulation_export.run_embedded
          ~artifact
          ~current
          ~viewer:None
          ~fetch:(fun ~offset ~limit ->
            let%map r =
              request session.diagnostics_file (fun () ->
                Http.Client.simulation
                  client
                  { instance_id
                  ; project = project.id
                  ; operation =
                      Read_artifact_bytes
                        { attempt_id = artifact.attempt_id
                        ; artifact_id = artifact.id
                        ; sha256 = Option.value artifact.sha256 ~default:""
                        ; offset
                        ; limit
                        }
                  })
            in
            match r with
            | Error e -> Or_error.error_string e
            | Ok s ->
              Or_error.of_option
                s.byte_page
                ~error:(Error.of_string "Missing waveform byte page"))
          ~publish:(fun _ chunks ->
            In_thread.run (fun () ->
              let open Or_error.Let_syntax in
              let%map data = Waveform_data.parse (String.concat chunks) in
              parsed := Some data;
              "verified embedded VCD"))
          ~launch:(fun ~prog:_ ~args:_ -> return (Ok ()))
    in
    Result.bind result ~f:(fun _ ->
      Or_error.of_option !parsed ~error:(Error.of_string "No parsed waveform"))
;;

let trace_waveform_preparation =
  Option.equal String.equal (Sys.getenv "SILVER_TRACE_WAVEFORM_PREPARATION") (Some "1")
;;

let waveform_preparation_trace session message rt =
  if trace_waveform_preparation
  then append_diagnostic session.diagnostics_file
      (message ^ " " ^ rt.pin.artifact.id ^ " "
       ^ Option.value rt.pin.artifact.sha256 ~default:"no-digest")
;;

let refresh_waveform_runtime ?(background = false) session workspace rt =
  let current = waveform_current session workspace rt in
  if not (current ())
  then (
    rt.view
    <- Waveform_view.receive
         rt.view
         (Or_error.error_string
            "Pinned project context unavailable; reopen from its project");
    rt.logs.fetch <- Error "Pinned project context unavailable")
  else (
    (match rt.view.loaded with
     | Loading when not rt.loading && not session.waveform_read_busy ->
        rt.loading <- true;
        session.waveform_read_busy <- true;
        waveform_preparation_trace session "waveform read" rt;
        don't_wait_for
          (let%bind result = read_waveform_bytes session rt.pin.artifact ~current in
           let%map hydrated =
             if not (current ())
             then return None
             else (
               let view = rt.view in
               let restore_navigation = rt.restore_navigation in
               let%map received = In_thread.run (fun () ->
                 Waveform_view.receive ~restore_navigation view result)
               in
               Some received)
           in
           session.waveform_read_busy <- false;
           rt.loading <- false;
           Option.iter (Option.filter hydrated ~f:(fun _ -> current ())) ~f:(fun view ->
             rt.view <- view;
            (* At most four parsed workspace models. Keep navigation for evicted runtime
               models; returning verifies bytes again. *)
            let count = ref 0 in
            List.iter session.waveform_workspaces ~f:(fun (_, other) ->
              if not (phys_equal other rt)
              then (
                match other.view.loaded with
                | Ready _ ->
                  incr count;
                  if !count > 3
                    then (
                      other.view <- Waveform_view.remember other.view;
                      other.prepared <- None;
                      other.restore_navigation <- true)
                 | _ -> ()))))
     | _ -> ());
     if (not background) && (not rt.metadata_loaded) && not rt.metadata_busy
    then (
      rt.metadata_busy <- true;
      Option.iter (current_project session) ~f:(fun project ->
        let client = session.client
        and instance_id = session.hello.instance_id in
        don't_wait_for
          (let%map result =
             request session.diagnostics_file (fun () ->
               Http.Client.simulation
                 client
                 { instance_id
                 ; project = project.id
                 ; operation = Observe rt.pin.artifact.attempt_id
                 })
           in
           if current ()
           then (
             rt.metadata_busy <- false;
             rt.metadata_loaded <- true;
             match result with
             | Ok snapshot ->
               (match snapshot.detail with
                | Some detail when String.equal detail.id rt.pin.artifact.attempt_id ->
                  let case_valid =
                    Option.value_map rt.pin.artifact.case_id ~default:true ~f:(fun case ->
                      List.mem detail.captured.selection.cases case ~equal:String.equal
                      && List.exists detail.cases ~f:(fun row ->
                        String.equal row.case_id case))
                  in
                  rt.artifacts
                  <- (if not case_valid
                      then []
                      else
                        Waveform_view.picker_candidates
                          ~attempt:detail.id
                          ~case_id:rt.pin.artifact.case_id
                          detail.artifacts);
                  rt.picker_index
                  <- Waveform_view.picker_initial_index
                       ~pinned:rt.pin.artifact
                       rt.artifacts;
                  rt.picker_status
                  <- (if List.is_empty rt.artifacts
                      then "No VCD artifacts in the pinned attempt"
                      else "")
                | _ ->
                  rt.picker_status
                  <- "Pinned attempt detail unavailable; artifact pin retained")
             | Error e -> rt.picker_status <- "Pinned attempt artifacts unavailable: " ^ e))));
     if (not background) && not rt.log_busy
    then (
      match Waveforms.log_job rt.pin ~instance_id:session.hello.instance_id with
      | Error e -> rt.logs.fetch <- Error ("Logs unavailable: " ^ Error.to_string_hum e)
      | Ok job ->
        if not (List.exists session.snapshot.jobs ~f:(fun j -> Job_id.equal j.id job))
        then
          rt.logs.fetch
          <- Error "Pinned attempt job/log has expired; no current-job substitution"
        else (
          match rt.logs.fetch with
          | Received { eof = true } | Error _ -> ()
          | _ ->
            rt.log_busy <- true;
            rt.logs.fetch <- Fetching;
            let client = session.client
            and instance_id = session.hello.instance_id in
            let offset = rt.logs.next_offset in
            don't_wait_for
              (let%map result =
                 request session.diagnostics_file (fun () ->
                   Http.Client.read_log
                     client
                     { instance_id
                     ; job
                     ; offset
                     ; max_records = 128
                     ; max_bytes = V1.max_log_bytes
                     })
               in
               if current ()
               then (
                 rt.log_busy <- false;
                 match result with
                 | Error e ->
                   rt.logs.fetch <- Error ("Pinned attempt logs unavailable: " ^ e)
                 | Ok page when page.next_offset < offset ->
                   rt.logs.fetch <- Error "Invalid pinned log page offset"
                 | Ok page ->
                   rt.logs.next_offset <- page.next_offset;
                   rt.logs.records
                   <- bounded_waveform_logs (rt.logs.records @ page.records);
                   rt.logs.fetch <- Received { eof = page.eof })))))
;;

let waveform_pane_spec host tile pane ~width ~height =
  let policy = Host.policy host tile in
  { pane
  ; width
  ; height
  ; hints = policy.hints
  ; string_compression = policy.string_compression
  }
;;

let displayed_host_of session (host : Host.t) =
  match session.presentation_preference_notice with
  | None -> host
  | Some notice ->
    { host with
      Host.chrome = true
    ; notice =
        String.concat
          ~sep:" | "
          (List.filter [ notice; host.notice ] ~f:(Fn.non String.is_empty))
    }
;;

let render_waveform_viewport_pane view pin ~appearance ~value_layout spec =
  let { pane; width; height; hints; string_compression } = spec in
  match pane with
  | Waveforms.Session ->
    let project_label =
      match Or_error.try_with (fun () -> Sexp.of_string pin.Waveforms.project_key) with
      | Ok (List (Atom root :: _)) -> Filename.basename root
      | _ -> Project_id.to_string pin.project
    in
    Waveform_view.render_session
      ~appearance
      ~hints
      ~string_compression
      view
      ~project_label
      ~width
      ~height
  | Signals ->
    Waveform_view.render_signals ~appearance ~hints ~value_layout view ~width ~height
  | Waves -> Waveform_view.render_waves ~appearance ~hints view ~width ~height
  | Picker | Logs -> Bonsai_term.View.none
;;

let waveform_viewport session workspace dimensions =
  let host =
    if Option.equal Workspace.Workspace_id.equal session.host.active (Some workspace)
    then session.host
    else Host.switch session.host workspace
  in
  let host = displayed_host_of session host in
  let _, _, tiles = Host_view.tile_layout host dimensions in
  let panes =
    List.filter_map tiles ~f:(fun (tile, geometry) ->
      match Waveforms.pane tile.kind with
      | Some (Session | Signals | Waves as pane) ->
        let _, _, _, width, height =
          Host_view.body_geometry host tile ~width:geometry.width ~height:geometry.height
        in
        Option.some_if (width > 0 && height > 0)
          (waveform_pane_spec host tile pane ~width ~height)
      | _ -> None)
  in
  { appearance = Host.effective_appearance host
  ; value_layout = session.waveform_value_layout
  ; panes
  }
;;

let prepare_waveform_workspace session workspace rt =
  match rt.view.loaded, rt.view.identity_scroll, session.last_dimensions with
  | Ready _, None, Some dimensions
    when not session.waveform_prepare_busy
         && dimensions.width <= 512 && dimensions.height <= 256 ->
    let viewport = waveform_viewport session workspace dimensions in
    let view = rt.view in
     if not (List.is_empty viewport.panes)
        && List.length viewport.panes <= 12
        && not
             (Option.exists rt.prepared ~f:(fun (source, prepared, _) ->
                phys_equal view source && equal_waveform_viewport viewport prepared))
    then (
      session.waveform_prepare_busy <- true;
      let current = waveform_current session workspace rt in
      (* Fresh record: the graph memo is mutable and belongs to this worker
         until publication. Navigation on the display keeps using its own. *)
      let worker_view = { view with cache = view.cache } in
      don't_wait_for
        (let%map result =
           In_thread.run (fun () ->
             Or_error.try_with (fun () ->
               let view =
                 List.fold viewport.panes ~init:worker_view
                   ~f:(fun view spec ->
                     match spec.pane with
                     | Signals ->
                       Waveform_view.prepare_signals
                         ~value_layout:viewport.value_layout view ~width:spec.width
                     | Waves -> Waveform_view.prepare_waves view ~width:spec.width
                     | _ -> view)
               in
               let panes =
                 List.map viewport.panes ~f:(fun spec ->
                    ( spec
                    , render_waveform_viewport_pane
                        view
                        rt.pin
                        ~appearance:viewport.appearance
                        ~value_layout:viewport.value_layout
                        spec ))
               in
               view, panes))
         in
         session.waveform_prepare_busy <- false;
         if current ()
            && phys_equal rt.view view
            && Option.exists session.last_dimensions ~f:(fun dimensions ->
              equal_waveform_viewport viewport (waveform_viewport session workspace dimensions))
         then
            match result with
            | Error error ->
              (* Memoize failure for this exact key as well; the foreground
                 fallback stays available without retrying on every idle tick. *)
              rt.prepared <- Some (view, viewport, []);
              append_diagnostic session.diagnostics_file
               ("waveform preparation failed: " ^ Error.to_string_hum error)
           | Ok (view, panes) ->
             rt.view <- view;
             rt.prepared <- Some (view, viewport, panes);
             waveform_preparation_trace session "waveform viewport prepared" rt))
  | _ -> ()
;;

let waveform_workspace_runtime session (workspace : Workspace.Arrangement.t) =
  List.Assoc.find
    session.waveform_workspaces
    (Workspace.Workspace_id.to_string workspace.id)
    ~equal:String.equal
;;

let prepare_idle_waveforms session =
  Option.iter (waveform_target session.host) ~f:(fun workspace ->
    if not
         (Option.equal Workspace.Workspace_id.equal session.host.active (Some workspace.id))
    then (
      reconcile_waveform_workspaces session;
      Option.iter (waveform_workspace_runtime session workspace) ~f:(fun rt ->
        refresh_waveform_runtime ~background:true session workspace.id rt;
        prepare_waveform_workspace session workspace.id rt)))
;;

let refresh_waveforms session =
  reconcile_waveform_workspaces session;
  Option.iter (Host.active session.host) ~f:(fun workspace ->
    Option.iter (waveform_workspace_runtime session workspace)
      ~f:(refresh_waveform_runtime session workspace.id));
  save_waveform_preferences session
;;

let verify_selected_summary_on_open session =
  if not !background_evidence_verification
     || session.background_summary_attempted
     || session.selecting_chip
     || not (List.mem session.hello.capabilities Asic.cached_summary_validation_capability
               ~equal:String.equal)
  then return ()
  else (
    let selected = Terminal_presentation.Stage_launch_commands.workspace_run session.host in
    match Option.bind session.asic ~f:(Asic_intents.validate_cached_summary ~selected) with
    | None -> return ()
    | Some operation ->
      (* Spend the single startup slot before issuing the request: a lost reply or
         automatic reconnect must not cause a retry, nor can another run use it. *)
      session.background_summary_attempted <- true;
      asic_request session operation)
;;

let refresh_host session =
  let%bind () = hydrate_retained session in
  let%bind () = initialize_host_layout session in
  don't_wait_for (refresh_fpga session);
  let%bind () = refresh_waveforms session in
  let%bind () = save_navigation_preferences session in
  let%bind () =
    match session.view_on_allocation, session.host.registry, session.asic with
    | Some (key, target), Some registry, Some asic ->
      (match Asic_intents.allocation ~key asic with
       | Allocated run ->
         session.view_on_allocation <- None;
         (match Host.selection_after_allocation registry target run with
          | Some mutation -> mutate_workspace session mutation
          | _ ->
            session.host
            <- { session.host with
                 notice = "Run allocated; launch-and-view skipped because context changed"
               };
            return ())
       | Allocation_failed error ->
         session.view_on_allocation <- None;
         let notice =
           match List.find asic.workflows ~f:(fun w -> String.equal key w.key) with
           | Some { phase = Cancelled; id; _ } ->
             "Workflow " ^ id ^ " cancelled before physical allocation"
           | _ -> error
         in
         session.host <- { session.host with notice };
         return ()
       | Awaiting -> return ())
    | _ -> return ()
  in
  let%bind () = verify_selected_summary_on_open session in
  drive_timing_preload session;
  (* Visible evidence and active runs share the same bounded read-intent scheduler. *)
  let runs =
    Host.evidence_runs session.host
    @ Option.value_map session.asic ~default:[] ~f:(fun snapshot ->
      List.filter_map snapshot.runs ~f:(fun run ->
        if Asic_intents.live_status run.status then Some run.run else None))
  in
  match session.asic with
  | None -> return ()
  | Some snapshot ->
    let timing_summary_runs =
      if session.selecting_chip
      then []
      else
        Option.to_list (Option.map (Host.visible_timing session.host) ~f:snd)
        @ (if timing_background_enabled session
           then List.map (Host.builtin_timing_paths session.host) ~f:snd
           else [])
    in
    let state, intents =
      Asic_intents.plan
        session.asic_reads
        ~timing_summary_runs
        ~now:(Time_ns.now ())
        snapshot
        ~visible:(timing_summary_runs @ runs)
    in
    session.asic_reads <- state;
    Deferred.List.iter intents ~how:`Sequential ~f:(asic_request session)
;;

let apply_updates session ~instance_id updates =
  if not (V1.Daemon_instance_id.equal instance_id session.hello.instance_id)
  then Ok `Stale
  else (
    let selected_job_id = Option.map (selected_job session) ~f:(fun job -> job.id) in
    State.apply_updates session.snapshot updates
    |> Result.map ~f:(fun snapshot ->
      session.snapshot <- snapshot;
      sync_sharing session;
      reconcile_selection session;
      preserve_selected_job session selected_job_id;
      `Applied))
;;

let resync session ~instance_id =
  let selected_job_id = Option.map (selected_job session) ~f:(fun job -> job.id) in
  let%map snapshot = snapshot_request session ~instance_id in
  match snapshot with
  | _ when not (V1.Daemon_instance_id.equal instance_id session.hello.instance_id) ->
    Ok ()
  | Error _ as error -> error
  | Ok snapshot ->
    session.snapshot <- snapshot;
    sync_sharing session;
    reconcile_selection session;
    preserve_selected_job session selected_job_id;
    Ok ()
;;

let poll_updates session ~timeout_ms =
  let instance_id = session.hello.instance_id in
  let request : V1.Updates.Request.t =
    { instance_id
    ; cursor = session.snapshot.cursor
    ; max_events = V1.max_update_events
    ; timeout_ms
    }
  in
  let%bind response =
    updates_request session.diagnostics_file (fun () ->
      Http.Client.updates session.client request)
  in
  match response with
  | Ok updates ->
    (match apply_updates session ~instance_id updates with
     | Ok result -> return (Ok result)
     | Error error ->
       let%map resynced = resync session ~instance_id in
       Result.map resynced ~f:(fun () -> `Resynced)
       |> Result.map_error ~f:(fun message ->
         sprintf "%s; snapshot resync failed: %s" (Error.to_string_hum error) message))
  | Error (`Protocol error) when V1.Error.Kind.equal error.kind Resync_required ->
    let%map resynced = resync session ~instance_id in
    Result.map resynced ~f:(fun () -> `Resynced)
  | Error (`Protocol error) when V1.Error.Kind.equal error.kind Instance_changed ->
    return (Error (protocol_error error))
  | Error (`Protocol error) -> return (Error (protocol_error error))
  | Error (`Transport message) -> return (Error message)
;;

let rec refresh session =
  if session.polling
  then return ()
  else (
    session.polling <- true;
    Monitor.protect
      ~finally:(fun () ->
        session.polling <- false;
        return ())
      (fun () ->
        don't_wait_for (hydrate_retained session);
        let sequence_before = session.snapshot.cursor.sequence in
        let%bind updates = poll_updates session ~timeout_ms:200 in
        match updates with
        | Error message ->
          Project_sharing.sync session.sharing None;
          session.status <- "disconnected: " ^ message ^ "; reconnecting...";
          session.timing_demand <- None;
          let%bind () =
            Clock.after (Time_float.Span.of_ms (Float.of_int session.reconnect_delay_ms))
          in
          reconnect session
        | Ok update ->
          let%bind () =
            if Option.is_none session.host.preparation
               || session.snapshot.cursor.sequence <> sequence_before
               || Option.exists session.host.preparation ~f:(fun s ->
                 Option.exists s.latest ~f:Terminal_presentation.Preparation_view.active)
            then preparation_request session Get
            else return ()
          in
          session.status
          <- (match update with
              | `Resynced -> "connected; update cursor recovered from snapshot"
              | `Applied | `Stale -> "connected");
          let%bind () = refresh_host session in
          let%bind () = read_selected_log session in
          let%bind () = read_job_log session (current_generation session) in
          Host.tiles session.host
          |> List.filter ~f:(fun tile ->
            String.equal tile.kind "logs" || String.equal tile.kind "project-tests")
          |> List.filter_map ~f:(fun tile -> (Host.local session.host tile.id).cursor)
          |> List.dedup_and_sort ~compare:String.compare
          |> Deferred.List.iter ~how:`Sequential ~f:(fun id ->
            read_job_log
              session
              (List.find (project_jobs session) ~f:(fun job ->
                 String.equal (Job_id.to_string job.id) id)))))

and reconnect session =
  Project_sharing.sync session.sharing None;
  session.timing_demand <- None;
  let selected_job_id = Option.map (selected_job session) ~f:(fun job -> job.id) in
  session.status <- "reconnecting...";
  let%map loaded =
    load_state
      ~endpoint:session.requested_endpoint
      ~project_root:session.project_root
      ~environment_selection:session.environment_selection
      ~diagnostics:session.diagnostics_file
  in
  match loaded with
  | Error message ->
    session.status <- "reconnect failed: " ^ message ^ "; retrying automatically (F8 details)";
    session.reconnect_delay_ms <- Int.min 5_000 (session.reconnect_delay_ms * 2)
  | Ok (client, hello, opened, snapshot) ->
    let instance_changed =
      not
        (String.equal
           (V1.Daemon_instance_id.to_string session.hello.instance_id)
           (V1.Daemon_instance_id.to_string hello.instance_id))
    in
    let project_changed =
      not
        (Option.equal
           Project_id.equal
           (Option.map session.opened ~f:(fun opened -> opened.project.id))
           (Option.map opened ~f:(fun opened -> opened.project.id)))
    in
    session.client <- client;
    if Option.exists session.artifact_view ~f:(fun view -> Option.is_some view.bundle)
    then session.artifact_view <- None;
    Hashtbl.clear session.staged_contexts;
    session.context_epoch <- session.context_epoch + 1;
    session.selecting_chip <- false;
    session.catalog_open_checked <- false;
    session.hello <- hello;
    session.opened <- opened;
    session.snapshot <- snapshot;
    sync_sharing session;
    session.host
    <- Host.reconnect session.host ~replacement:(instance_changed || project_changed);
    sync_terminal_workspace session;
    session.hydration <- Terminal_presentation.Retained_hydration.Coordinator.create ();
    Terminal_presentation.Retained_hydration.Load.reconnect
      session.navigation_loaded
      ~replacement:(instance_changed || project_changed);
    session.retained_reads <- Terminal_presentation.Retained_hydration.create ();
    session.simulation_discovery
    <- Terminal_presentation.Retained_hydration.Simulation_discovery.create ();
    (* The same project's authoritative evidence remains valid while the first new
       transport poll is pending; dropping it would reset stage/result browsing. *)
    if instance_changed || project_changed
    then (
      session.asic <- None;
      session.host <- { session.host with preparation = None });
    if project_changed then session.fpga <- new_fpga_ui ();
    if instance_changed || project_changed
    then (
      session.navigation_restore_revision <- session.navigation_revision;
      session.navigation_touched <- [];
      session.navigation_focus_touched <- [];
      session.navigation_pending <- None;
      session.navigation_saved <- None;
       session.waveform_preferences_loaded <- None;
       session.waveform_preferences_ready <- false;
      session.waveform_preferences_pending <- None;
      session.waveform_preferences_saved <- None;
      session.view_on_allocation <- None;
      session.asic_reads <- Asic_intents.empty);
    if instance_changed || project_changed
    then (
      session.hierarchy_view <- None;
      Hashtbl.clear session.hierarchy_errors);
    reconcile_selection session;
    if instance_changed
    then session.selected <- 0
    else preserve_selected_job session selected_job_id;
    Hashtbl.clear session.logs;
    session.reconnect_delay_ms <- 250;
    session.status
    <- (if instance_changed
        then "reconnected to new daemon instance; no jobs were resubmitted"
        else "reconnected; no jobs were resubmitted");
    don't_wait_for (hydrate_retained session)
;;

let submission_key action =
  sprintf
    "terminal-%s-%s-%06x"
    action
    (Time_ns.now () |> Time_ns.to_int63_ns_since_epoch |> Int63.to_string)
    (Random.bits ())
;;

let submit session action =
  match session.opened with
  | None ->
    session.status
    <- "No project open; restart client with --project-root ROOT or --discover-project";
    return ()
  | Some opened ->
    let action_name, protocol_action =
      match action with
      | `Build -> "build", V1.Dune_action.Build
      | `Test -> "test", V1.Dune_action.Test
    in
    let key = submission_key action_name in
    session.status <- sprintf "submitting %s..." action_name;
    let%map response =
      request session.diagnostics_file (fun () ->
        Http.Client.submit_job
          session.client
          { instance_id = session.hello.instance_id
          ; project = opened.project.id
          ; action = protocol_action
          ; submission_key = key
          })
    in
    (match response with
     | Error message ->
       session.status <- sprintf "%s submission failed: %s" action_name message
     | Ok payload ->
       session.snapshot <- State.add_job_if_absent session.snapshot payload.job;
       session.selected <- 0;
       session.status
       <- sprintf "submitted %s as %s" action_name (Job_id.to_string payload.job.id))
;;

let refresh_integration session =
  match current_project session with
  | None ->
    session.status
    <- "No project open; restart client with --project-root ROOT or --discover-project";
    return ()
  | Some project ->
    session.status <- "requesting integration refresh...";
    let%bind response =
      request session.diagnostics_file (fun () ->
        Http.Client.refresh_integration
          session.client
          { instance_id = session.hello.instance_id; project = project.id })
    in
    (match response with
     | Error message ->
       session.status <- "integration refresh failed: " ^ message;
       return ()
     | Ok { job = None } ->
       let%map result = resync session ~instance_id:session.hello.instance_id in
       session.status
       <- (match result with
           | Ok () -> "integration manifest reloaded (no driver declared)"
           | Error message -> "integration refresh resync failed: " ^ message)
     | Ok { job = Some job } ->
       session.snapshot <- State.add_job_if_absent session.snapshot job;
       session.selected <- 0;
       session.status <- "integration refresh queued as " ^ Job_id.to_string job.id;
       return ())
;;

let next_after values current ~equal =
  match values with
  | [] -> None
  | first :: _ ->
    (match current with
     | None -> Some first
     | Some current ->
       (match List.findi values ~f:(fun _ value -> equal current value) with
        | None -> Some first
        | Some (index, _) ->
          Some (List.nth_exn values ((index + 1) mod List.length values))))
;;

let cycle_target session =
  match current_project session with
  | None -> session.status <- "no project target is available"
  | Some project ->
    let current = selected_target session in
    let next = next_after project.targets current ~equal:Target.equal in
    session.selected_target <- Option.map next ~f:(fun target -> target.id);
    session.selected_configuration <- None;
    reconcile_selection session;
    session.status
    <- Option.value_map next ~default:"no project target is available" ~f:(fun target ->
         "selected target " ^ target.name)
;;

let cycle_configuration session =
  match current_project session, selected_target session with
  | Some project, Some target ->
    let configurations =
      List.filter project.configurations ~f:(fun configuration ->
        Target_id.equal configuration.target target.id)
    in
    let current = selected_configuration session in
    let next = next_after configurations current ~equal:Configuration.equal in
    session.selected_configuration
    <- Option.map next ~f:(fun configuration -> configuration.id);
    session.status
    <- Option.value_map
         next
         ~default:"selected target has no configuration"
         ~f:(fun config -> "selected configuration " ^ config.name)
  | None, _ | _, None -> session.status <- "no target is selected"
;;

let cycle_artifact session =
  let artifacts = project_artifacts session in
  let current = selected_artifact session in
  let next = next_after artifacts current ~equal:Artifact.equal in
  session.selected_artifact <- Option.map next ~f:(fun artifact -> artifact.id);
  session.artifact_view <- None;
  session.status
  <- Option.value_map
       next
       ~default:"no generated artifact is available"
       ~f:(fun artifact -> "selected artifact " ^ artifact.metadata.display_name)
;;

let generate_rtl session =
  match
    current_project session, selected_target session, selected_configuration session
  with
  | Some project, Some target, Some configuration ->
    let key = submission_key "generate-rtl" in
    session.status
    <- sprintf "generating RTL for %s / %s..." target.name configuration.name;
    let%map response =
      request session.diagnostics_file (fun () ->
        Http.Client.generate_rtl
          session.client
          { instance_id = session.hello.instance_id
          ; project = project.id
          ; target = target.id
          ; configuration = configuration.id
          ; submission_key = key
          })
    in
    (match response with
     | Error message -> session.status <- "RTL generation failed: " ^ message
     | Ok payload ->
       session.snapshot <- State.add_job_if_absent session.snapshot payload.job;
       session.selected <- 0;
       session.status
       <- sprintf
            "submitted RTL for %s / %s as %s"
            target.name
            configuration.name
            (Job_id.to_string payload.job.id))
  | None, _, _ ->
    session.status <- "RTL generation requires an open project";
    return ()
  | _, None, _ ->
    session.status <- "RTL generation requires a discovered target";
    return ()
  | _, _, None ->
    session.status <- "RTL generation requires a configuration for the selected target";
    return ()
;;

let read_path_artifact session ~requested_instance ~requested_client artifact_id =
  let limit = 1024 * 1024 in
  let rec read offset parts bytes =
    if bytes >= limit
    then return (Ok (String.concat (List.rev parts), true))
    else (
      let max_bytes = Int.min V1.max_artifact_bytes (limit - bytes) in
      let%bind page =
        request session.diagnostics_file (fun () ->
          Http.Client.read_artifact
            requested_client
            { instance_id = requested_instance; artifact = artifact_id; offset; max_bytes })
      in
      match page with
      | Error message -> return (Error message)
      | Ok page when page.eof ->
        return (Ok (String.concat (List.rev (page.data :: parts)), false))
      | Ok page ->
        read page.next_offset (page.data :: parts) (bytes + String.length page.data))
  in
  read 0 [] 0
;;

let load_bundle_artifact session view (bundle : Artifact_view.Bundle.t) =
  let artifact_id = Artifact_view.Bundle.selected bundle in
  bundle.generation <- bundle.generation + 1;
  let generation = bundle.generation in
  let requested_instance = session.hello.instance_id in
  let requested_client = session.client in
  let epoch = session.context_epoch in
  view.artifact <- artifact_id;
  view.content <- "";
  view.truncated <- false;
  view.viewport <- Artifact_view.Path_text.create "";
  bundle.loading <- true;
  bundle.error <- None;
  let%map result =
    read_path_artifact session ~requested_instance ~requested_client artifact_id
  in
  if Option.exists session.artifact_view ~f:(phys_equal view)
     && bundle.generation = generation
     && session.context_epoch = epoch
     && phys_equal requested_client session.client
     && V1.Daemon_instance_id.equal requested_instance session.hello.instance_id
  then (
    bundle.loading <- false;
    match result with
    | Error message -> bundle.error <- Some message
    | Ok (content, truncated) ->
      view.content <- content;
      view.truncated <- truncated;
      view.viewport
      <- Artifact_view.Path_text.create ?name:(artifact_name session artifact_id) content)
;;

let open_preparation_bundle session (attempt : Preparation.Attempt.t) id =
  match current_project session, attempt.bundle with
  | Some project, Some published ->
    let artifacts = Array.of_list published.artifacts in
    (match Array.findi artifacts ~f:(fun _ candidate -> Artifact_id.equal candidate id) with
     | None -> return ()
     | Some (index, _) ->
       let bundle : Artifact_view.Bundle.t =
         { attempt = attempt.id; identity = published.bundle_identity; project = project.id
         ; artifacts; index; files_top = 0; focus = Files; loading = true; error = None
         ; generation = 0; awaiting_g = false
         ; search_edit = None; search_query = ""; search_notice = None; search_match = None }
       in
       let view = { (create_artifact_view ~artifact:id ~content:"" ~truncated:false ())
                    with bundle = Some bundle } in
       session.artifact_view <- Some view;
       load_bundle_artifact session view bundle)
  | _ -> return ()
;;

let inspect_artifact session =
  match session.selected_artifact with
  | None ->
    session.status <- "no artifact is selected";
    return ()
  | Some artifact_id ->
    (match session.artifact_view with
     | Some view when Artifact_id.equal view.artifact artifact_id ->
       session.artifact_view <- None;
       session.status <- "closed artifact view";
       return ()
     | _ ->
       let requested_instance = session.hello.instance_id in
       let requested_client = session.client in
       let previous_view = session.artifact_view in
       let epoch = session.context_epoch in
       session.status <- "fetching artifact " ^ Artifact_id.to_string artifact_id ^ "...";
       let%map result =
         read_path_artifact session ~requested_instance ~requested_client artifact_id
       in
       if V1.Daemon_instance_id.equal requested_instance session.hello.instance_id
          && phys_equal requested_client session.client
          && epoch = session.context_epoch
          && Option.equal phys_equal previous_view session.artifact_view
          && Option.value_map session.selected_artifact ~default:false ~f:(fun id ->
            Artifact_id.equal id artifact_id)
       then (
         match result with
         | Error message -> session.status <- "artifact retrieval failed: " ^ message
         | Ok (content, truncated) ->
           session.artifact_view
           <- Some
                (create_artifact_view
                   ?name:(artifact_name session artifact_id)
                   ~artifact:artifact_id
                   ~content
                   ~truncated
                   ());
           session.status
           <- (if truncated then "artifact view truncated at 1 MiB" else "artifact loaded")))
;;

let hierarchy_candidate session =
  match selected_job session with
  | Some job when State.is_generation_job job -> Some job
  | Some _ | None -> current_generation session
;;

let index_hierarchy (hierarchy : Hierarchy.t) =
  let nodes = Hashtbl.create (module String) in
  let children = Hashtbl.create (module String) in
  List.iter hierarchy.nodes ~f:(fun node ->
    Hashtbl.set nodes ~key:node.key ~data:node;
    Option.iter node.parent ~f:(fun parent ->
      Hashtbl.add_multi children ~key:parent ~data:node));
  Hashtbl.to_alist children
  |> List.iter ~f:(fun (parent, entries) ->
    Hashtbl.set
      children
      ~key:parent
      ~data:
        (List.sort entries ~compare:(fun a b ->
           Option.compare String.compare a.instance_name b.instance_name)));
  nodes, children
;;

let hierarchy_children children parent =
  Hashtbl.find children parent |> Option.value ~default:[]
;;

(* One transport owner for both inspector and tile consumers. Keep all in-flight reads and
   at most sixteen completed immutable evidence values. Errors retry. *)
let read_hierarchy_shared session (job : Job.t) (artifact : Artifact.t) =
  let instance_id = session.hello.instance_id in
  let key =
    Sexp.to_string_mach
      [%sexp
        (instance_id : V1.Daemon_instance_id.t)
        , (artifact.project : Project_id.t)
        , (artifact.id : Artifact_id.t)]
  in
  match List.Assoc.find !(session.hierarchy_reads) key ~equal:String.equal with
  | Some response -> response
  | None
    when List.count !(session.hierarchy_reads) ~f:(fun (_, d) ->
           not (Deferred.is_determined d))
         >= 16 ->
    return (Error "Hierarchy reader busy (16 in-flight artifacts); retry with r")
  | None ->
    let response =
      let%map response =
        request session.diagnostics_file (fun () ->
          Http.Client.read_hierarchy
            session.client
            { instance_id; artifact = artifact.id })
      in
      Result.bind response ~f:(fun payload ->
        let h = payload.V1.Read_hierarchy.Payload.hierarchy in
        if Artifact_id.equal h.artifact artifact.id
           && Project_id.equal h.project artifact.project
           && Job_id.equal h.generating_job job.id
        then Ok (Terminal_presentation.Hierarchy_view.evidence h)
        else Error "Hierarchy response identity did not match request")
    in
    let pending, completed =
      List.partition_tf !(session.hierarchy_reads) ~f:(fun (_, d) ->
        not (Deferred.is_determined d))
    in
    session.hierarchy_reads := ((key, response) :: pending) @ List.take completed 15;
    upon response (fun result ->
      (match result with
       | Ok _ -> ()
       | Error _ ->
         session.hierarchy_reads
         := List.Assoc.remove !(session.hierarchy_reads) key ~equal:String.equal);
      let pending, completed =
        List.partition_tf !(session.hierarchy_reads) ~f:(fun (_, d) ->
          not (Deferred.is_determined d))
      in
      session.hierarchy_reads := pending @ List.take completed 16);
    response
;;

let missing_hierarchy_guidance session =
  Host.missing_hierarchy_guidance
    ~project:(current_project session)
    ~target:session.selected_target
    ~configuration:session.selected_configuration
;;

let load_tile_hierarchy session id =
  let local = Host.local session.host id in
  let ticket = ref () in
  let instance = session.hello.instance_id in
  let client = session.client in
  let project = Option.map (current_project session) ~f:(fun p -> p.Project.id) in
  let finish hierarchy status =
    let now = Host.local session.host id in
    if Host.hierarchy_request_current
         session.host
         id
         ~identity:local.identity
         ~request:ticket
       && V1.Daemon_instance_id.equal instance session.hello.instance_id
       && phys_equal client session.client
       && Option.equal
            Project_id.equal
            project
            (Option.map (current_project session) ~f:(fun p -> p.Project.id))
    then
      session.host
      <- Host.set_local
           session.host
           id
           { now with
             hierarchy = Option.first_some hierarchy now.hierarchy
           ; hierarchy_status = status
           }
  in
  session.host
  <- Host.set_local
       session.host
       id
       { local with
         hierarchy_request = ticket
       ; hierarchy_status = "Loading current hierarchy…"
       };
  match current_generation session with
  | None ->
    finish None ("Missing hierarchy: " ^ missing_hierarchy_guidance session);
    return ()
  | Some job when not (Job.State.equal job.state Complete) ->
    finish
      None
      ("Hierarchy "
       ^ Job.State.to_string job.state
       ^ " in "
       ^ Job_id.to_string job.id
       ^ "; "
       ^
       if Job.is_terminal job
       then missing_hierarchy_guidance session
       else "wait for generation to finish, then r");
    return ()
  | Some job ->
    (match hierarchy_artifact_for_job session job with
     | None ->
       finish
         None
         "Unsupported: completed generation has no structured hierarchy; generate with a \
          supporting provider, then r";
       return ()
     | Some artifact ->
       let%map response = read_hierarchy_shared session job artifact in
       (match response with
        | Error message -> finish None ("Hierarchy read error: " ^ message ^ "; r retries")
        | Ok evidence ->
          let module V = Terminal_presentation.Hierarchy_view in
          let view = V.create evidence in
          let view =
            match (Host.local session.host id).hierarchy with
            | Some previous
              when Artifact_id.equal
                     (V.hierarchy previous).artifact
                     (V.hierarchy view).artifact -> previous
            | _ -> view
          in
          finish (Some view) "Loaded hierarchy; r loads current selection"))
;;

let detail_tile_hierarchy session id =
  session.hierarchy_intent <- ref ();
  Option.iter (Host.local session.host id).hierarchy ~f:(fun view ->
    let module V = Terminal_presentation.Hierarchy_view in
    let hierarchy = V.hierarchy view in
    let nodes, children = index_hierarchy hierarchy in
    let expanded =
      List.fold
        (V.visible view)
        ~init:(String.Set.singleton hierarchy.root)
        ~f:(fun expanded (_, node) ->
          Option.value_map
            node.Hierarchy.Node.parent
            ~default:expanded
            ~f:(Set.add expanded))
    in
    session.hierarchy_view
    <- Some
         { hierarchy
         ; nodes
         ; children
         ; selected_key = V.selected_key view
         ; expanded
         ; scroll = 0
         ; pane_scroll = 0
         });
  return ()
;;

let inspect_hierarchy session =
  let intent = ref () in
  session.hierarchy_intent <- intent;
  match hierarchy_candidate session with
  | None ->
    session.status <- "no RTL generation result is available for hierarchy inspection";
    return ()
  | Some job when not (Job.State.equal job.state Complete) ->
    session.status
    <- (match job.state with
        | Queued | Starting | Running -> "hierarchy pending in " ^ Job_id.to_string job.id
        | Failed ->
          "hierarchy unavailable because generation failed in " ^ Job_id.to_string job.id
        | Cancelled ->
          "hierarchy unavailable because generation was cancelled in "
          ^ Job_id.to_string job.id
        | Complete -> assert false);
    return ()
  | Some job ->
    (match hierarchy_artifact_for_job session job with
     | None ->
       session.status
       <- "structured hierarchy unsupported for generation " ^ Job_id.to_string job.id;
       return ()
     | Some artifact ->
       (match session.hierarchy_view with
        | Some view when Artifact_id.equal view.hierarchy.artifact artifact.id ->
          session.hierarchy_view <- None;
          session.status <- "closed hierarchy view";
          return ()
        | _ ->
          let requested_instance = session.hello.instance_id in
          session.status <- "fetching hierarchy for " ^ Job_id.to_string job.id ^ "...";
          let requested_project =
            Option.map (current_project session) ~f:(fun p -> p.Project.id)
          in
          let%map response = read_hierarchy_shared session job artifact in
          if not
               (V1.Daemon_instance_id.equal requested_instance session.hello.instance_id
                && phys_equal intent session.hierarchy_intent
                && Option.equal
                     Project_id.equal
                     requested_project
                     (Option.map (current_project session) ~f:(fun p -> p.Project.id)))
          then ()
          else (
            match response with
            | Error message ->
              Hashtbl.set session.hierarchy_errors ~key:artifact.id ~data:message;
              session.status <- "hierarchy retrieval failed: " ^ message
            | Ok evidence ->
              let hierarchy =
                Terminal_presentation.Hierarchy_view.hierarchy
                  (Terminal_presentation.Hierarchy_view.create evidence)
              in
              if not
                   (Artifact_id.equal hierarchy.artifact artifact.id
                    && Job_id.equal hierarchy.generating_job job.id)
              then
                session.status <- "hierarchy response identity did not match the request"
              else (
                Hashtbl.remove session.hierarchy_errors artifact.id;
                let nodes, children = index_hierarchy hierarchy in
                session.hierarchy_view
                <- Some
                     { hierarchy
                     ; nodes
                     ; children
                     ; selected_key = hierarchy.root
                     ; expanded = String.Set.singleton hierarchy.root
                     ; scroll = 0
                     ; pane_scroll = 0
                     };
                session.status <- "hierarchy loaded"))))
;;

let visible_hierarchy_nodes view =
  let rec visit depth key =
    match Hashtbl.find view.nodes key with
    | None -> []
    | Some node ->
      let children =
        if Set.mem view.expanded key
        then
          hierarchy_children view.children key
          |> List.concat_map ~f:(fun child -> visit (depth + 1) child.key)
        else []
      in
      (depth, node) :: children
  in
  visit 0 view.hierarchy.root
;;

let move_hierarchy_selection session delta =
  Option.iter session.hierarchy_view ~f:(fun view ->
    let nodes = visible_hierarchy_nodes view in
    let current =
      List.findi nodes ~f:(fun _ (_, node) -> String.equal node.key view.selected_key)
      |> Option.value_map ~default:0 ~f:fst
    in
    let next = Int.max 0 (Int.min (List.length nodes - 1) (current + delta)) in
    Option.iter (List.nth nodes next) ~f:(fun (_, node) ->
      view.selected_key <- node.key;
      view.pane_scroll <- 0))
;;

let toggle_hierarchy_expansion session =
  Option.iter session.hierarchy_view ~f:(fun view ->
    if not (List.is_empty (hierarchy_children view.children view.selected_key))
    then
      view.expanded
      <- (if Set.mem view.expanded view.selected_key
          then Set.remove view.expanded view.selected_key
          else Set.add view.expanded view.selected_key))
;;

let cancel_selected session =
  match selected_job session with
  | None ->
    session.status <- "no selected job to cancel";
    return ()
  | Some job when Job.is_terminal job ->
    session.status <- "selected job is already terminal";
    return ()
  | Some job ->
    session.status <- "cancelling " ^ Job_id.to_string job.id ^ "...";
    let%map response =
      request session.diagnostics_file (fun () ->
        Http.Client.cancel_job
          session.client
          { instance_id = session.hello.instance_id; job = job.id })
    in
    (match response with
     | Error message -> session.status <- "cancel failed: " ^ message
     | Ok payload ->
       session.snapshot <- State.add_job_if_absent session.snapshot payload.job;
       session.status <- "cancellation requested")
;;

let fit width text =
  if width <= 0
  then ""
  else if String.length text <= width
  then text
  else if width <= 3
  then String.prefix text width
  else String.prefix text (width - 3) ^ "..."
;;

let environment_lines session =
  match session.opened with
  | None ->
    [ "Project: none (use --project-root ROOT)"
    ; "Environment request: " ^ session.environment_label
    ]
  | Some opened when not (V1.Environment_summary.uses_dune opened.environment) ->
    [ sprintf
        "Project: %s  root=%s"
        opened.project.name
        (Project_root.to_absolute_path opened.project.root)
    ; sprintf
        "Environment request: %s  resolved=%s"
        session.environment_label
        opened.environment.provenance
    ; "Build tool: Bazel"
    ]
  | Some opened ->
    let environment = opened.environment in
    let contexts =
      match opened.workspace.contexts with
      | [] -> "none reported"
      | contexts -> String.concat contexts ~sep:", "
    in
    let item_summary =
      if List.is_empty opened.workspace.items
      then "no workspace items reported"
      else
        sprintf
          "%d inspected item%s"
          (List.length opened.workspace.items)
          (if List.length opened.workspace.items = 1 then "" else "s")
    in
    [ sprintf
        "Project: %s  root=%s"
        opened.project.name
        (Project_root.to_absolute_path opened.project.root)
    ; sprintf
        "Environment request: %s  resolved=%s  dune=%s"
        session.environment_label
        environment.provenance
        environment.dune_version
    ; sprintf "Generic Dune workspace: contexts=%s; %s" contexts item_summary
    ]
;;

let project_lines session ~width =
  match session.opened, current_project session with
  | None, _ ->
    [ "Project: none"
    ; "Restart client: --project-root ROOT or --discover-project"
    ]
  | Some opened, Some project ->
    let root_label = "Root: " in
    [ "Project: " ^ project.name
    ; root_label
      ^ Presentation.middle_truncate
          ~width:(width - String.length root_label)
          (Project_root.to_absolute_path opened.project.root)
    ]
    @ (if V1.Environment_summary.uses_dune opened.environment
       then
         [ sprintf
             "Environment: %s (Dune %s)"
             session.environment_label
             opened.environment.dune_version
         ; "Contexts: "
           ^ (match opened.workspace.contexts with
              | [] -> "none reported"
              | contexts -> String.concat contexts ~sep:", ")
         ]
       else [ "Environment: " ^ session.environment_label; "Build tool: Bazel" ])
  | Some _, None -> [ "Project state unavailable; reconnect to resync" ]
;;

let integration_lines session =
  match current_project session with
  | None -> [ "Integration: unavailable" ]
  | Some project ->
    let component = function
      | Project_integration.Component_status.Absent -> "absent"
      | Available { version = None } -> "available"
      | Available { version = Some version } -> sprintf "available v%d" version
      | Unusable { reason } -> "unusable: " ^ reason
    in
    let discovery =
      project_jobs session
      |> List.find ~f:(fun job ->
        String.equal job.Job.kind.namespace "project-driver"
        && String.equal job.kind.name "describe")
      |> Option.value_map ~default:"not requested" ~f:(fun job ->
        Job.State.to_string job.state ^ " (" ^ Job_id.to_string job.id ^ ")")
    in
    let targets =
      if List.is_empty project.targets
      then [ "  Targets: none" ]
      else
        List.map project.targets ~f:(fun target ->
          sprintf
            "%s Target: %s (top %s) [%s]"
            (if Option.value_map session.selected_target ~default:false ~f:(fun id ->
                  Target_id.equal id target.id)
             then ">"
             else " ")
            target.name
            target.top
            (Target_id.to_string target.id))
    in
    let configurations =
      if List.is_empty project.configurations
      then [ "  Configurations: none" ]
      else
        List.map project.configurations ~f:(fun config ->
          sprintf
            "%s Configuration: %s [%s]"
            (if Option.value_map
                  session.selected_configuration
                  ~default:false
                  ~f:(fun id -> Configuration_id.equal id config.id)
             then ">"
             else " ")
            config.name
            (Configuration_id.to_string config.id))
    in
    [ sprintf
        "Integration: %s  manifest=%s  driver=%s"
        (Project_integration.Level.to_string project.integration.level)
        (component project.integration.manifest)
        (component project.integration.driver)
    ; "Discovery: " ^ discovery
    ]
    @ targets
    @ configurations
;;

let hierarchy_status_lines session =
  match current_generation session with
  | None -> [ "Hardware hierarchy: unavailable; " ^ missing_hierarchy_guidance session ]
  | Some job ->
    (match job.state with
     | Queued | Starting | Running ->
       [ sprintf
           "Hardware hierarchy: pending (%s, %s)"
           (Job_id.to_string job.id)
           (Job.State.to_string job.state)
       ]
     | Failed ->
       [ "Hardware hierarchy: latest generation failed (" ^ Job_id.to_string job.id ^ ")"
       ]
     | Cancelled ->
       [ "Hardware hierarchy: latest generation was cancelled ("
         ^ Job_id.to_string job.id
         ^ ")"
       ]
     | Complete ->
       (match hierarchy_artifact_for_job session job with
        | None -> [ "Hardware hierarchy: unsupported for this completed result" ]
        | Some artifact ->
          (match Hashtbl.find session.hierarchy_errors artifact.id with
           | Some message -> [ "Hardware hierarchy: unavailable: " ^ message ]
           | None ->
             [ "Hardware hierarchy output from "
               ^ Job_id.to_string job.id
               ^ " (h inspect)"
             ])))
;;

let hierarchy_view_lines session view ~height =
  let hierarchy = view.hierarchy in
  let current =
    Option.exists (current_project session) ~f:(fun p ->
      Project_id.equal p.id hierarchy.project)
    && State.hierarchy_is_current
         hierarchy
         ~latest:(current_generation session)
         ~target:session.selected_target
         ~configuration:session.selected_configuration
  in
  let project = current_project session in
  let target =
    Option.bind project ~f:(fun project ->
      List.find project.targets ~f:(fun target ->
        Target_id.equal target.id hierarchy.target))
    |> Option.value_map ~default:(Target_id.to_string hierarchy.target) ~f:(fun target ->
      target.name)
  in
  let configuration =
    Option.bind project ~f:(fun project ->
      List.find project.configurations ~f:(fun configuration ->
        Configuration_id.equal configuration.id hierarchy.configuration))
    |> Option.value_map
         ~default:(Configuration_id.to_string hierarchy.configuration)
         ~f:(fun configuration -> configuration.name)
  in
  let visible = visible_hierarchy_nodes view in
  let selected_index =
    List.findi visible ~f:(fun _ (_, node) -> String.equal node.key view.selected_key)
    |> Option.value_map ~default:0 ~f:fst
  in
  let tree ~tree_height =
    if selected_index < view.scroll
    then view.scroll <- selected_index
    else if selected_index >= view.scroll + tree_height
    then view.scroll <- selected_index - tree_height + 1;
    visible
    |> Fn.flip List.drop view.scroll
    |> Fn.flip List.take tree_height
    |> List.map ~f:(fun (depth, node) ->
      let children = hierarchy_children view.children node.key in
      let marker =
        if List.is_empty children
        then " "
        else if Set.mem view.expanded node.key
        then "-"
        else "+"
      in
      let name = Option.value node.instance_name ~default:"<root>" in
      sprintf
        "%s%s%s %s : %s"
        (if String.equal node.key view.selected_key then ">" else " ")
        (String.make (depth * 2) ' ')
        marker
        name
        node.circuit_name)
  in
  let inspector =
    match Hashtbl.find view.nodes view.selected_key with
    | None -> [ "Node: unavailable" ]
    | Some node ->
      let ports ports =
        match ports with
        | [] -> "none"
        | ports ->
          List.map ports ~f:(fun port ->
            sprintf "%s[%d]" port.Hierarchy.Port.name port.width)
          |> String.concat ~sep:", "
      in
      let metadata =
        match node.metadata with
        | [] -> "none"
        | metadata ->
          List.map metadata ~f:(fun item -> item.name ^ "=" ^ item.value)
          |> String.concat ~sep:", "
      in
      [ "Node instance: " ^ Option.value node.instance_name ~default:"<root>"
      ; "Circuit: " ^ node.circuit_name
      ; "Key: " ^ node.key
      ; "Inputs: " ^ ports node.input_ports
      ; "Outputs: " ^ ports node.output_ports
      ; "Metadata: " ^ metadata
      ; "Signals/source: unavailable in structural hierarchy"
      ]
  in
  let header =
    [ sprintf "HARDWARE HIERARCHY [%s]" (if current then "current" else "historical")
    ; sprintf "Result: job %s" (Job_id.to_string hierarchy.generating_job)
    ; sprintf "Target: %s" target
    ; sprintf "Configuration: %s" configuration
    ; "Artifact: " ^ Artifact_id.to_string hierarchy.artifact
    ; "Project: " ^ Project_id.to_string hierarchy.project
    ; "Exact target/configuration: "
      ^ Target_id.to_string hierarchy.target
      ^ " / "
      ^ Configuration_id.to_string hierarchy.configuration
    ; "Tested top / DUT: unknown (no provider association)"
    ; "Provenance: " ^ Sexp.to_string_mach (Provenance.sexp_of_t hierarchy.provenance)
    ; "RTL artifacts: "
      ^ String.concat
          ~sep:", "
          (List.map hierarchy.rtl_artifacts ~f:Artifact_id.to_string)
    ]
  in
  (* Reserve the actual provenance and selected-node rows. On short screens retain one
     tree row; existing pane scrolling reaches every remaining detail row. *)
  let tree_height = Int.max 1 (height - List.length header - 1 - List.length inspector) in
  let tree = tree ~tree_height in
  let lines =
    header
    @ [ sprintf "Tree [%d/%d]" view.scroll (Int.max 0 (List.length visible - tree_height))
      ]
    @ tree
    @ inspector
  in
  view.pane_scroll <- Int.min view.pane_scroll (Int.max 0 (List.length lines - height));
  List.drop lines view.pane_scroll
;;

let artifact_lines session =
  let artifacts = project_artifacts session in
  match current_project session, artifacts with
  | _, [] -> [ "Artifacts: none" ]
  | None, _ -> [ "Artifacts: unavailable" ]
  | Some project, artifacts ->
    "ARTIFACTS"
    :: List.map artifacts ~f:(fun artifact ->
      let target =
        Option.bind artifact.target ~f:(fun id ->
          List.find project.targets ~f:(fun target -> Target_id.equal target.id id))
        |> Option.value_map ~default:"no target" ~f:(fun target -> target.name)
      in
      let configuration =
        Option.bind artifact.configuration ~f:(fun id ->
          List.find project.configurations ~f:(fun config ->
            Configuration_id.equal config.id id))
        |> Option.value_map ~default:"no configuration" ~f:(fun config -> config.name)
      in
      sprintf
        "%s %s (%s) | %s / %s | job %s | [%s]"
        (if Option.value_map session.selected_artifact ~default:false ~f:(fun id ->
              Artifact_id.equal id artifact.id)
         then ">"
         else " ")
        artifact.metadata.display_name
        (Artifact.Kind.to_string artifact.kind)
        target
        configuration
        (Job_id.to_string artifact.generating_job)
        (Artifact_id.to_string artifact.id))
;;

let connection_detail_lines session ~width =
  let field label value = label :: Presentation.wrap_value ~width ~indent:"  " value in
  let root value = "Root:" :: Presentation.wrap_path ~width ~indent:"  " value in
  (* Help is prose, unlike exact endpoint/identity/path values. Prefer word boundaries,
     with a hard split only when a single word exceeds the available width. *)
  let guidance label value =
    let content_width = Int.max 1 (width - 2) in
    let rec wrap remaining =
      if String.length remaining <= content_width
      then [ "  " ^ remaining ]
      else (
        let length =
          String.rfindi (String.prefix remaining (content_width + 1)) ~f:(fun _ c ->
            Char.equal c ' ')
          |> Option.filter ~f:(fun index -> index > 0)
          |> Option.value ~default:content_width
        in
        ("  " ^ String.prefix remaining length)
        :: wrap (String.lstrip (String.drop_prefix remaining length)))
    in
    label :: wrap value
  in
  guidance "Details controls:" "F8 return; [/] scroll; r reconnect; Ctrl-C exit."
  @ Option.value_map
    (Export_clipboard.details session.export_clipboard)
    ~default:[]
    ~f:(fun path ->
      [ "Last simulation export:" ]
      @ field "Exact path (OCaml string):" path
      @ field
          "Clipboard:"
          "F9 retries OSC 52; terminal acceptance cannot be detected. F8 returns; [/] \
           scroll.")
  @ field "Endpoint:" (Http.Client.endpoint session.client)
  @ field "Daemon instance:" (V1.Daemon_instance_id.to_string session.hello.instance_id)
  @ field "Protocol:" (sprintf "v%d" V1.version)
  @ field "Connection:" session.status
  @ (match session.opened with
     | None ->
       field "Project:" "none" @ field "Requested environment:" session.environment_label
     | Some opened ->
       let project = Option.value (current_project session) ~default:opened.project in
       let component = function
         | Project_integration.Component_status.Absent -> "absent"
         | Available { version = None } -> "available"
         | Available { version = Some version } -> sprintf "available v%d" version
         | Unusable { reason } -> "unusable: " ^ reason
       in
       field "Project:" project.name
       @ root (Project_root.to_absolute_path opened.project.root)
       @ field "Requested environment:" session.environment_label
       @ field "Resolved environment:" opened.environment.provenance
       @ (if V1.Environment_summary.uses_dune opened.environment
          then field "Dune version:" opened.environment.dune_version
          else field "Build tool:" "Bazel")
       @ field "Manifest integration:" (component project.integration.manifest)
       @ field "Driver integration:" (component project.integration.driver))
  @ guidance
      "Attachment:"
      (match session.requested_endpoint with
       | Some _ ->
         "Explicit --connect: attach only; reconnect never starts a daemon. Check the \
          daemon and any SSH port forward if attachment fails."
       | None ->
         "Automatic local daemon connection/startup. Use --connect URL to attach to a \
          specific loopback endpoint without automatic startup.")
  @ guidance
      "Root / environment:"
      "Restart the client with --project-root ROOT or --discover-project (nearest \
       project from the client's current directory). \
       For a remote daemon, an absolute root on the daemon host is safest; discovery \
       searches the client host, not the daemon host. \
       --environment inherited uses the daemon's environment, not this client's shell; \
       opam:SWITCH selects a switch on the daemon host. Reconnect keeps these selections."
  @ guidance
      "Reconnect / reopen:"
      "Transport failures retry automatically; reconnect reopens the same project and \
       resyncs state without resubmitting jobs or reloading configuration. In workspace \
       panes, r is contextual; use F8 then r to reconnect. Reopening a client against the same \
       daemon does not reload its cached ASIC provider configuration."
  @ guidance
      "Explicit discovery / refresh:"
      "Space c c: Refresh hardware integration reloads the manifest/project driver; \
       Discover ASIC flows and runs queries the loaded ASIC provider. Inspector r \
       refreshes current evidence. None installs or rebuilds a provider. After changing \
       ASIC provider configuration, use a fresh daemon session to load it."
  @ guidance
      "Host / viewer locality:"
      "Project/provider paths are interpreted on the daemon host; root discovery and \
       --workspace-config read on the client host. External viewers and private exports \
       run on the terminal-client host. A client running over SSH launches its viewer \
       there, not on your laptop; use an absolute executable path on that host."
  @ guidance
      "Inspector exits:"
      "Esc backs out one level (filter, detail, then explorer). After finishing text \
       input, Space c x closes the focused evidence inspector directly. Timing detail \
       returns to paths when available. In the waveform, finish any edit/identity view \
       first, then Esc/q returns to Testing. Ctrl-C exits the client."
  @ guidance
      "tmux Escape delay:"
      "If standalone Esc is slow, inspect tmux escape-time. You may explicitly set \
       set -sg escape-time 10 in your tmux configuration; a lower delay can split slow \
       key sequences over SSH. Workbench does not change this setting."
;;

let render_legacy session ({ Bonsai_term.Dimensions.width; height } as dimensions) =
  let open Bonsai_term in
  if not (Option.equal Dimensions.equal session.last_dimensions (Some dimensions))
  then (
    session.last_dimensions <- Some dimensions;
    append_diagnostic
      session.diagnostics_file
      (sprintf "dimensions width=%d height=%d" width height));
  let background = View.rectangle ~width ~height () in
  let content =
    if width < minimum_width || height < minimum_height
    then
      View.center
        (View.vcat
           [ View.text ~attrs:[ Attr.bold ] "Silver"
           ; View.text
               (sprintf
                  "Terminal too small (%dx%d); need at least %dx%d"
                  width
                  height
                  minimum_width
                  minimum_height)
           ; View.text "Resize to continue. q exits."
           ])
        ~within:dimensions
    else (
      let jobs = project_jobs session in
      let header =
        [ sprintf
            "Silver | %s | %s"
            session.status
            (Http.Client.endpoint session.client)
        ]
      in
      let workspace_rows =
        match session.opened with
        | None -> []
        | Some opened when V1.Environment_summary.uses_dune opened.environment ->
          [ ""; "DUNE ITEMS" ]
          @ (if List.is_empty opened.workspace.items
             then [ "  (no local items reported)" ]
             else
               List.map opened.workspace.items ~f:(fun item ->
                 sprintf
                   "  %-12s %s%s"
                   item.kind
                   (if List.is_empty item.names
                    then "(unnamed)"
                    else String.concat item.names ~sep:",")
                   (Option.value_map item.source_path ~default:"" ~f:(fun path ->
                      "  " ^ path))))
        | Some _ -> []
      in
      let job_rows =
        if List.is_empty jobs
        then [ "  (no jobs)" ]
        else
          List.mapi jobs ~f:(fun index job ->
            sprintf
              "%s %-24s %-12s %-16s %s"
              (if index = session.selected then ">" else " ")
              (Job_id.to_string job.id)
              (Job.State.to_string job.state)
              (Job.Kind.to_string job.kind)
              (Option.value job.phase ~default:""))
      in
      let detail =
        match selected_job session with
        | None -> [ ""; "SELECTED JOB"; "  none" ]
        | Some job ->
          [ ""; "SELECTED JOB"; "  " ^ Job_id.to_string job.id ]
          @ List.map (Presentation.job_outcome_lines job) ~f:(fun line -> "  " ^ line)
      in
      let controls =
        if Option.is_none session.opened
        then "F2 Share with Cobalt… | d details | r reconnect | q exit"
        else if session.show_connection_details
        then
          "d project | [/] details | b/t jobs | n/m select | g RTL | a/v artifact | h \
           hierarchy | i refresh | j/k job | c cancel | r reconnect | q exit"
        else
          "b/t jobs | n/m select | g RTL | a/v artifact | h hierarchy | u/o node | e \
           expand | [/] pane | i refresh | j/k job | c cancel | d details | r reconnect \
           | q exit"
      in
      let top_height = Int.max 8 ((height - List.length header - 3) / 2) in
      let console_height = Int.max 1 (height - List.length header - top_height - 3) in
      let left_width = width / 3 in
      let right_width = width - left_width - 1 in
      let pane ~width ~height lines =
        let lines = List.take lines height in
        let lines = lines @ List.init (height - List.length lines) ~f:(fun _ -> "") in
        lines
        |> List.map ~f:(fun line ->
          let line = fit width line in
          View.text (line ^ String.make (width - String.length line) ' '))
        |> View.vcat
      in
      let project_pane =
        let lines =
          if session.show_connection_details
          then (
            let lines = connection_detail_lines session ~width:left_width in
            let visible_lines = Int.max 1 (top_height - 1) in
            let maximum_scroll = Int.max 0 (List.length lines - visible_lines) in
            session.connection_details_scroll
            <- Int.min maximum_scroll session.connection_details_scroll;
            [ sprintf
                "CONNECTION DETAILS [%d/%d]"
                session.connection_details_scroll
                maximum_scroll
            ]
            @ (lines
               |> Fn.flip List.drop session.connection_details_scroll
               |> Fn.flip List.take visible_lines))
          else (
            match session.hierarchy_view with
            | Some view -> hierarchy_view_lines session view ~height:top_height
            | None ->
              [ (match project_build_tool session with
                 | Some Dune -> "PROJECT / GENERIC DUNE WORKSPACE"
                 | Some Bazel -> "PROJECT / BAZEL"
                 | None -> "PROJECT")
              ]
              @ project_lines session ~width:left_width
              @ [ ""; "WORKBENCH INTEGRATION" ]
              @ integration_lines session
              @ [ "" ]
              @ hierarchy_status_lines session
              @ [ "" ]
              @ artifact_lines session
              @ workspace_rows)
        in
        pane ~width:left_width ~height:top_height lines
      in
      let jobs_pane =
        pane
          ~width:right_width
          ~height:top_height
          ([ "JOBS" ] @ detail @ [ "" ] @ job_rows)
      in
      let upper =
        View.hcat
          [ project_pane
          ; View.rectangle ~fill:'|' ~width:1 ~height:top_height ()
          ; jobs_pane
          ]
      in
      let console_title, console =
        match session.artifact_view with
        | Some view ->
          let label =
            selected_artifact session
            |> Option.value_map
                 ~default:(Artifact_id.to_string view.artifact)
                 ~f:(fun artifact -> artifact.metadata.display_name)
          in
          let preparation_artifact =
            Terminal_presentation.Preparation_view.attempts session.host.preparation
            |> List.exists ~f:(fun a ->
              Option.exists a.bundle ~f:(fun b ->
                List.mem b.artifacts view.artifact ~equal:Artifact_id.equal))
          in
          ( (if preparation_artifact
             then "PREPARATION BUNDLE ARTIFACT (Esc returns): "
             else "RTL ARTIFACT: ")
            ^ label
          , (String.split_lines view.content
             @ if view.truncated then [ "[artifact view truncated at 1 MiB]" ] else [])
            |> Fn.flip List.take console_height )
        | None ->
          ( "LIVE STDOUT / STDERR"
          , (match selected_job session with
             | None -> [ "  (select a job to read logs)" ]
             | Some job ->
               let state = log_state session job.id in
               let records =
                 List.concat_map state.records ~f:(fun record ->
                   let tag =
                     match record.stream with
                     | V1.Read_log.Stream.Stdout -> "[stdout] "
                     | Stderr -> "[stderr] "
                   in
                   String.split_lines record.data |> List.map ~f:(fun line -> tag ^ line))
               in
               (match state.fetch with
                | Presentation.Log_fetch.Error message when not (List.is_empty records) ->
                  records @ [ "[log retrieval failed] " ^ message ]
                | _ when not (List.is_empty records) -> records
                | fetch ->
                  Presentation.empty_log_notice ~job_state:job.state ~fetch
                  |> Option.to_list
                  |> List.map ~f:(fun line -> "  " ^ line))
               |> Fn.flip take_end console_height) )
      in
      View.vcat
        [ View.vcat (List.map header ~f:(fun line -> View.text (fit width line)))
        ; upper
        ; View.text (String.make width '-')
        ; View.text console_title
        ; pane ~width ~height:console_height console
        ; View.text (fit width controls)
        ])
  in
  View.zcat [ content; background ]
;;

let host_data session : Host_view.data =
  let runs =
    Option.value_map session.asic ~default:[] ~f:(fun asic ->
      List.map asic.runs ~f:(fun run -> run.run, run.status))
  in
  let log_lines id =
    let state = log_state session id in
    let rows =
      List.concat_map state.records ~f:(fun record ->
        let tag =
          match record.stream with
          | V1.Read_log.Stream.Stdout -> "[stdout] "
          | Stderr -> "[stderr] "
        in
        String.split_lines record.data |> List.map ~f:(fun line -> tag ^ line))
    in
    if not (List.is_empty rows)
    then (
      match state.fetch with
      | Presentation.Log_fetch.Error error -> rows @ [ "[log retrieval failed] " ^ error ]
      | _ -> rows)
    else (
      let job_state =
        List.find (project_jobs session) ~f:(fun job -> Job_id.equal job.id id)
        |> Option.value_map ~default:Job.State.Queued ~f:(fun job -> job.state)
      in
      Presentation.empty_log_notice ~job_state ~fetch:state.fetch |> Option.to_list)
  in
  let run_lines = Host_view.run_lines session.asic in
  let setup_hint =
    if session.local_project_files
    then "Space c c → Set up project…"
    else "Configure the project provider on the daemon host."
  in
  let asic_lines =
    match session.asic with
    | _ when adopted_here session
             && not (Option.exists session.asic ~f:(fun asic -> asic.configured)) ->
      [ adoption_complete ]
    | None -> [ "ASIC provider not loaded — Discover ASIC, or " ^ setup_hint ]
    | Some asic ->
      [ (if asic.configured
         then "Project-owned ASIC flows (Space c c: discover / describe / plan / launch)"
          else
             "No ASIC provider configured. " ^ setup_hint)
      ]
      @ List.map asic.operations ~f:(fun op ->
        sprintf
          "%s: %s %s%s"
          op.kind
          op.state
          (Option.value_map
             op.run
             ~default:
               (if String.equal op.kind "run"
                then
                  if String.equal op.state "executing" || String.equal op.state "queued"
                  then "(awaiting allocation — no run ID yet)"
                  else "(no allocated run reference)"
                else "(project/read operation)")
             ~f:Host_view.run_label)
          (Option.value_map op.error ~default:"" ~f:(fun e -> " — " ^ e)))
      @ List.concat_map asic.finalizations ~f:Host_view.finalization_lines
      @ Option.value_map asic.preview ~default:[] ~f:(fun p ->
        [ "PREVIEW " ^ p.plan_identity
        ; "Selection: " ^ Sexp.to_string_hum (Asic.Selection.sexp_of_t p.selection)
        ]
        @ String.split_lines p.plan_json)
      @ Option.value_map asic.description_json ~default:[] ~f:(fun json ->
        "FLOW CAPABILITIES" :: String.split_lines json)
      @ Option.to_list asic.cache_error
  in
  { project = current_project session
  ; jobs = project_jobs session
  ; runs
  ; log_lines
  ; run_lines
  ; run_context = Host_view.request_context session.asic
  ; summary =
      (fun run ->
        Option.bind session.asic ~f:(fun asic ->
          List.find asic.summaries ~f:(fun summary ->
            Run_ref.equal summary.Asic.Summary.run run)))
  ; status = session.status
  ; environment = session.environment_label
  ; build_tool = Option.value (project_build_tool session) ~default:Dune
  ; asic_lines
  ; asic = session.asic
  }
;;

let hierarchy_tree_height height = Int.max 1 (height - 5)
let hierarchy_header_height height = if height <= 3 then 1 else 4

let hierarchy_pane session (tile : Workspace.Tile.t) ~width ~height =
  if not (String.equal tile.kind "hierarchy")
  then None
  else
    let module V = Terminal_presentation.Hierarchy_view in
    let local = Host.local session.host tile.id in
    let header, tree =
      match local.hierarchy with
      | None ->
        ( [ "HIERARCHY — not loaded"; local.hierarchy_status; "Tested top / DUT: unknown" ]
        , [] )
      | Some view ->
        let h = V.hierarchy view in
        let current =
          Option.exists (current_project session) ~f:(fun p ->
            Project_id.equal p.id h.project)
          && State.hierarchy_is_current
               h
               ~latest:(current_generation session)
               ~target:session.selected_target
               ~configuration:session.selected_configuration
        in
        let top =
          List.find h.nodes ~f:(fun n -> String.equal n.key h.root)
          |> Option.value_map ~default:"unknown" ~f:(fun n -> n.circuit_name)
        in
        ( [ "HIERARCHY [" ^ (if current then "current" else "historical") ^ "] Top: " ^ top
          ; "Job: "
            ^ Host_view.fit_label
                ~width:(Int.max 4 ((width - 17) / 2))
                (Job_id.to_string h.generating_job)
            ^ " Artifact: "
            ^ Host_view.fit_label
                ~width:(Int.max 4 ((width - 17) / 2))
                (Artifact_id.to_string h.artifact)
          ; "Target/config: "
            ^ Target_id.to_string h.target
            ^ " / "
            ^ Configuration_id.to_string h.configuration
          ; "DUT: unknown | " ^ local.hierarchy_status
          ]
        , V.rows view ~height:(hierarchy_tree_height height) )
    in
    let hints =
      if (Host.policy session.host tile).hints
      then [ "j/k ↑↓ browse | Enter expand | i detail | r load current" ]
      else []
    in
    let rows =
      if height <= 3
      then List.take header 1 @ if List.is_empty tree then List.drop header 1 else tree
      else header @ tree @ hints
    in
    Some
      (Host_view.lines
         ~appearance:(Host.effective_appearance session.host)
         ~width
         ~height
         (List.map rows ~f:Terminal_presentation.Artifact_view.safe))
;;

let picker_page rt ~height =
  let visible = Int.max 1 (height - 2) in
  let first = Int.max 0 (rt.picker_index - visible + 1) in
  List.take (List.drop rt.artifacts first) visible
  |> List.mapi ~f:(fun i artifact -> first + i, artifact)
;;

let waveform_pane session (tile : Workspace.Tile.t) ~width ~height =
  Option.map (Waveforms.pane tile.kind) ~f:(fun pane ->
    let host = session.host in
    let appearance = Host.effective_appearance host in
    let spec = waveform_pane_spec host tile pane ~width ~height in
    let hints = spec.hints in
    let value_layout = session.waveform_value_layout in
    let lines ?(role = Host_view.Role.Foreground) rows =
      Host_view.lines ~appearance ~role ~width ~height rows
    in
    match
      List.Assoc.find
        session.waveform_workspaces
        (Workspace.Workspace_id.to_string tile.workspace)
        ~equal:String.equal
    with
    | None ->
      let reason =
        if Option.is_none (current_project session)
        then "Open a project with a retained Testing VCD"
        else if not session.waveform_preferences_ready
           || Option.is_some session.waveform_preferences_pending
           || Option.is_some session.navigation_pending
        then "Restoring waveform context"
        else if session.waveform_preferences_failed
        then "Saved waveform bindings could not be loaded; choose a VCD explicitly"
        else
          match automatic_waveform_pin session with
          | Error reason -> reason
          | Ok _ -> "No waveform bound to this workspace"
      in
      lines [ "No retained waveform source"; reason; "Testing: capture a VCD or press W on one" ]
    | Some rt ->
      let render_viewport_pane () =
        let cached =
          Option.bind rt.prepared ~f:(fun (source, viewport, panes) ->
            if phys_equal source rt.view
               && Appearance.equal appearance viewport.appearance
               && Waveform_view.equal_value_layout value_layout viewport.value_layout
            then List.Assoc.find panes spec ~equal:equal_waveform_pane_spec
            else None)
        in
        match cached with
        | Some pane -> pane
        | None ->
          (match rt.view.loaded, pane with
           | Ready _, (Waves | Signals) ->
             waveform_preparation_trace session "waveform viewport foreground" rt
           | _ -> ());
          rt.view
          <- (match pane with
              | Signals -> Waveform_view.prepare_signals ~value_layout rt.view ~width
              | Waves -> Waveform_view.prepare_waves rt.view ~width
              | _ -> rt.view);
          render_waveform_viewport_pane rt.view rt.pin ~appearance ~value_layout spec
      in
      (match pane with
       | Session | Signals -> render_viewport_pane ()
       | Waves ->
         (match rt.view.identity_scroll with
          | Some scroll ->
            let rows =
              Waveform_view.identity_lines rt.view ~width:(Int.max 1 width)
              @ Artifact_view.wrap
                  ~width:(Int.max 1 width)
                  (Artifact_view.safe ("Project context " ^ rt.pin.project_key))
              @ Artifact_view.wrap
                  ~width:(Int.max 1 width)
                  (Artifact_view.safe
                     ("Captured logs "
                      ^ Sexp.to_string_hum (Waveforms.sexp_of_log_source rt.pin.log)))
            in
            let visible = Int.max 1 (height - 1) in
            let scroll = Int.min scroll (Int.max 0 (List.length rows - visible)) in
            (if hints
             then "Exact identity · Esc/i return · j/k scroll"
             else "Exact identity · Esc/i return")
            :: (List.drop rows scroll |> Fn.flip List.take visible)
            |> lines
           | None -> render_viewport_pane ())
       | Picker ->
          ([ (if rt.automatic then "Applicable: " else "Pinned: ")
            ^ Waveform_view.shorten ~width:(Int.max 8 (width - 8)) rt.pin.artifact.label
          ]
          @ (picker_page rt ~height
             |> List.map ~f:(fun (i, a) ->
               sprintf
                 "%s%s %s · %s"
                 (if i = rt.picker_index then ">" else " ")
                 (if Waveform_view.picker_matches_pin ~pinned:rt.pin.artifact a
                  then "*"
                  else " ")
                 a.label
                 (Option.value a.case_id ~default:"attempt")))
          @
          if not (String.is_empty rt.picker_status)
          then [ rt.picker_status ]
          else if hints
          then [ "j/k browse · Enter retargets all panes" ]
          else [])
         |> lines
       | Logs ->
         let local = Host.local session.host tile.id in
         let status =
           match rt.logs.fetch with
           | Not_requested -> "Pinned logs not yet requested"
           | Fetching -> "Reading pinned attempt logs"
           | Error e -> e
           | Received { eof } ->
             if List.is_empty rt.logs.records
             then
               if eof
               then "Pinned job produced no stdout/stderr"
               else "Waiting for pinned job output"
             else if eof
             then "End of retained pinned log"
             else "Pinned log continues"
         in
         let rows =
           rt.logs.records
           |> Fn.flip take_end 128
           |> List.concat_map ~f:(fun r -> String.split_lines r.V1.Read_log.Record.data)
           |> List.concat_map ~f:(fun s ->
             Artifact_view.wrap ~width:(Int.max 1 width) (Artifact_view.safe s))
         in
         let visible = Int.max 1 (height - 2) in
         let offset =
           if local.follow
           then Int.max 0 (List.length rows - visible)
           else Int.min local.scroll (Int.max 0 (List.length rows - visible))
         in
         ("Pinned attempt output" :: (List.drop rows offset |> Fn.flip List.take visible))
         @ [ status ]
         |> lines))
;;

let displayed_host session = displayed_host_of session session.host

(** Called on the host that painted the hit, before focus-dependent geometry changes. *)
let select_pointer_row session (tile : Workspace.Tile.t) dimensions ~column ~row =
  let displayed = displayed_host session in
  let _, _, cells = Host_view.tile_layout displayed dimensions in
  List.find cells ~f:(fun (candidate, _) -> Workspace.Tile_id.equal candidate.id tile.id)
  |> Option.iter ~f:(fun (_, geometry) ->
    let _, _, _, width, height =
      Host_view.body_geometry displayed tile ~width:geometry.width ~height:geometry.height
    in
    if column >= 0 && column < width && row >= 0 && row < height
    then
      if String.equal tile.kind "workspace-tabs"
      then
        Host_view.workspace_tab_at displayed (host_data session) tile ~width ~height ~column ~row
        |> Option.iter ~f:(fun id ->
          if not (Option.equal Workspace.Workspace_id.equal session.host.active (Some id))
          then activate_workspace session id)
      else if String.equal tile.kind "hierarchy"
      then (
        let module V = Terminal_presentation.Hierarchy_view in
        let local = Host.local session.host tile.id in
        let index = row - hierarchy_header_height height in
        if index >= 0
        then
          Option.iter local.hierarchy ~f:(fun view ->
            List.nth (V.viewport view ~height:(hierarchy_tree_height height)) index
            |> Option.iter ~f:(fun (_, node) ->
              session.host
              <- Host.set_local
                   session.host
                   tile.id
                   { local with hierarchy = Some (V.select view node.key) })))
      else if Waveforms.is_pane tile.kind
      then
        List.Assoc.find
          session.waveform_workspaces
          (Workspace.Workspace_id.to_string tile.workspace)
          ~equal:String.equal
        |> Option.iter ~f:(fun rt ->
          match Waveforms.pane tile.kind with
          | Some Picker when row > 0 ->
            List.nth (picker_page rt ~height) (row - 1)
            |> Option.iter ~f:(fun (index, _) -> rt.picker_index <- index)
          | Some Signals ->
            rt.view
            <- Waveform_view.select_signal_row
                 rt.view
                 ~width
                 ~height
                 ~row
                 ~hints:(Host.policy displayed tile).hints
                 ~value_layout:session.waveform_value_layout
          | _ -> ())
      else
        session.host
        <- Host_view.select_body_row
             ~column
             session.host
             (host_data session)
             tile
             ~width
             ~height
             ~row)
;;

(* A management window retains its immutable catalog and the original host. A
   child palette is the only surface above it. Never restore a saved host record:
   it contains live provider state as well as the inspection cursor. *)
let browser_current session (b : Browser.t) =
  session.browser_epoch = session.context_epoch && Host.current session.host b.capture
;;

let retire_stale_browser session =
  match session.browser with
  | Some b when not (browser_current session b) ->
    session.browser <- None;
    session.host <- { session.host with palette = None; paste = false };
    true
  | _ -> false
;;

let artifact_viewport session view =
  let dimensions =
    Option.value session.last_dimensions
      ~default:{ Bonsai_term.Dimensions.width = 80; height = 24 }
  in
  let appearance = Host.effective_appearance session.host in
  let { Bonsai_term.Dimensions.width; height } = dimensions in
  let pane =
    match view.bundle with
    | None -> Artifact_view.Path_text.layout ~appearance ~width ~height
    | Some _ -> (Artifact_view.Bundle.layout ~appearance ~width ~height).preview
  in
  Artifact_view.Path_text.pane_viewport view.viewport pane
;;

let render
  ?(now = Time_ns.now ())
  ?indicator_frames
  ?extra_pane
  ?editor_companion
  ?editor_companion_focused
  ?(terminal_overlay = Fn.id)
  session
  dimensions
  =
  ignore (retire_stale_browser session : bool);
  session.host <- Host.dismiss_stale_theme_picker session.host;
  session.painted_palette <- None;
  session.painted_quit <- None;
  session.painted_browser <- None;
  let remember_palette (host : Host.t) =
    session.painted_palette <- Option.some_if (Option.is_some host.palette) host;
    if Option.is_some session.browser then { host with palette = None } else host
  in
  let render_legacy () =
    let background = render_legacy session dimensions in
    if terminal_visible session
    then
      Host_view.render_palette (remember_palette (displayed_host session)) dimensions
        (terminal_overlay background)
    else background
  in
  let render_host () =
    session.last_dimensions <- Some dimensions;
    reconcile_synthesis session;
    let data = host_data session in
    session.host <- Host_view.reconcile_simulation_viewports session.host data dimensions;
    if List.exists (Host.tiles session.host) ~f:(fun tile -> Waveforms.is_pane tile.kind)
    then reconcile_waveform_workspaces session;
    Host_view.render
      ~now
      ?indicator_frames
      ?editor_companion
      ?editor_companion_focused
      ~overlay_background:terminal_overlay
       ~render_pane:(fun tile ~width ~height ->
        match Option.bind extra_pane ~f:(fun render -> render tile ~width ~height) with
         | Some pane -> Some pane
         | None ->
           match Fpga_ui.pane tile.kind with
           | Some pane ->
             let fpga = session.fpga in
             let saved =
               match fpga.catalog with
               | Ok (Some catalog) -> fpga_selection fpga catalog
               | _ -> fpga.saved
             in
             let runs =
               Option.value_map (fpga_target fpga) ~default:(Ok [])
                 ~f:(fun target -> fpga_runs fpga (Fpga_ui.key target))
             in
             let log (run : V1.Fpga_run.snapshot) =
               match run.lifecycle, Hashtbl.find session.logs run.job with
               | Active, Some { records = _ :: _; _ } -> data.log_lines run.job
               | _ ->
                 (match fpga.console with
                  | Some (directory, lines) when String.equal directory run.directory -> lines
                  | _ -> [ "No console output available yet." ])
             in
              let rows =
                Fpga_ui.rows ~pane ~width ~height ~hints:(Host.policy session.host tile).hints
                  ~scroll:(Host.local session.host tile.id).scroll
                  ~saved ~catalog:fpga.catalog ~runs ~log
              in
             let rows =
               if Fpga_ui.equal_pane pane Target
                then rows @ List.map (Option.to_list fpga.layout_notice)
                  ~f:Terminal_presentation.Evidence_style.plain
               else rows
             in
              let appearance = Host.effective_appearance session.host in
              Some (Fpga_ui.render ~attrs:(Host_view.evidence_attrs appearance) ~width ~height rows
                |> Host_view.box ~width ~height
                |> Host_view.colored appearance Foreground)
           | None ->
             match hierarchy_pane session tile ~width ~height with
             | Some pane -> Some pane
             | None -> waveform_pane session tile ~width ~height)
      (remember_palette (displayed_host session))
      data
      dimensions
  in
  let background =
  match session.waveform_visible, session.waveform with
  | _ when session.show_connection_details -> render_legacy ()
  | _ when Option.is_some session.artifact_view && Option.is_some session.host.registry ->
    let view = Option.value_exn session.artifact_view in
    session.last_dimensions <- Some dimensions;
    let viewport = artifact_viewport session view in
    (match view.bundle with
     | Some bundle ->
       let artifacts = project_artifacts session in
       let describe id =
         List.find artifacts ~f:(fun artifact -> Artifact_id.equal artifact.id id)
         |> Option.value_map ~default:(Artifact_id.to_string id, "Artifact")
           ~f:(fun artifact ->
             artifact.metadata.display_name, Artifact.Kind.to_string artifact.kind)
       in
       Host_view.render_bundle_artifact session.host bundle ~describe
         ~width:dimensions.width ~height:dimensions.height ~truncated:view.truncated viewport
     | None ->
    let label =
      List.find (project_artifacts session) ~f:(fun artifact ->
        Artifact_id.equal artifact.id view.artifact)
      |> Option.value_map ~default:(Artifact_id.to_string view.artifact)
        ~f:(fun artifact -> artifact.metadata.display_name)
    in
    let preparation =
      Terminal_presentation.Preparation_view.attempts session.host.preparation
      |> List.exists ~f:(fun a ->
        Option.exists a.bundle ~f:(fun b ->
          List.mem b.artifacts view.artifact ~equal:Artifact_id.equal))
    in
    Host_view.render_path_artifact session.host
      ~width:dimensions.width ~height:dimensions.height ~label ~preparation
      ~truncated:view.truncated viewport)
  | true, Some view ->
    session.last_dimensions <- Some dimensions;
    let appearance = Host.effective_appearance session.host in
    let view =
      Waveform_view.prepare_quick
        ~appearance:session.host.appearance
        ~value_layout:session.waveform_value_layout
        view
        dimensions
    in
    session.waveform <- Some view;
    Host_view.render_palette
      (remember_palette session.host)
      dimensions
      (terminal_overlay (Waveform_view.render
         ~appearance
         ~value_layout:session.waveform_value_layout
         ~string_compression:
           (Option.value_map
              (Host.focused session.host)
              ~default:
                (Option.value session.host.presentation.string_compression ~default:true)
              ~f:(fun tile -> (Host.policy session.host tile).string_compression))
         view
         dimensions))
  | _ ->
    (match session.host.registry with
     | None
       when Option.is_some session.opened
            && List.mem session.hello.capabilities "workspace" ~equal:String.equal ->
       render_host ()
     | None -> render_legacy ()
     | Some _
       when Option.is_some session.hierarchy_view
            || Option.is_some session.artifact_view
            || session.show_connection_details -> render_legacy ()
     | Some _ -> render_host ())
  in
  let appearance = Host.effective_appearance session.host in
  let background =
    match session.browser with
    | None -> background
    | Some browser ->
      let hints = Host.project_browser_hints session.host in
      session.painted_browser <- Some (browser, hints);
      let window = Browser.render ~hints browser appearance dimensions background in
      let host = displayed_host session in
      session.painted_palette <- Option.some_if (Option.is_some host.palette) host;
      Host_view.render_palette host dimensions window
  in
  let background =
    match share_wizard session with
    | None -> background
    | Some (_, _, wizard) ->
      Share_wizard.render wizard ~sharing:(Project_sharing.is_sharing session.sharing)
        appearance dimensions background
  in
  session.painted_quit <- session.host.quit_selection;
  Option.value_map session.painted_quit ~default:background ~f:(fun selection ->
    Host_view.render_quit ~appearance ~hints:session.host.main_hints selection dimensions background)
;;

(* Baseline capture.

   This is a development hook, not a second UI. It builds a [session] directly from a
   deterministic fixture and calls the same [render] the interactive client calls, then
   serialises the resulting [View.t] with Notty. Nothing above this point changes, so the
   captures show the production layout rather than a reimplementation of it. *)

let session_of_baseline_fixture (fixture : Baseline_fixture.t) =
  let session =
    { requested_endpoint = Some fixture.endpoint
    ; local_project_files = false
    ; terminal = None
    ; terminal_workspace = None
    ; terminal_prefix = None
    ; editor = Editor_workspace.create ()
    ; painted_editor = None
    ; project_entry = None
    ; adopted_root = None
    ; project_root = Some (Project_root.to_absolute_path fixture.opened.project.root)
    ; environment_selection = fixture.opened.environment.selection
    ; environment_label = fixture.environment_label
    ; diagnostics_file = None
    ; client = Http.Client.create fixture.endpoint
    ; hello = fixture.hello
    ; opened = Some fixture.opened
    ; snapshot = fixture.snapshot
    ; selected = 0
    ; selected_target = fixture.selected_target
    ; selected_configuration = fixture.selected_configuration
    ; selected_artifact = fixture.selected_artifact
    ; artifact_view = None
    ; hierarchy_view = None
    ; hierarchy_intent = ref ()
    ; hierarchy_errors = Artifact_id.Table.create ()
    ; hierarchy_reads = ref []
    ; logs = Job_id.Table.create ()
    ; status = fixture.status
    ; polling = false
    ; hydration = Terminal_presentation.Retained_hydration.Coordinator.create ()
    ; retained_reads = Terminal_presentation.Retained_hydration.create ()
    ; simulation_discovery =
        Terminal_presentation.Retained_hydration.Simulation_discovery.create ()
    ; simulation_launches_pending = []
    ; navigation_loaded = Terminal_presentation.Retained_hydration.Load.create ()
    ; navigation_pending = None
    ; navigation_saved = None
    ; navigation_failed = false
    ; navigation_revision = 0
    ; navigation_restore_revision = 0
    ; navigation_touched = []
    ; navigation_focus_touched = []
    ; reconnect_delay_ms = 250
    ; last_dimensions = None
     ; painted_palette = None
     ; painted_quit = None
    ; browser = None
    ; sharing = Project_sharing.create Attached
    ; share_wizard = None
    ; browser_epoch = 0
    ; owner_read = ref ()
    ; painted_browser = None
    ; show_connection_details = fixture.show_connection_details
    ; connection_details_scroll = 0
     ; host = Host.empty
     ; fpga = new_fpga_ui ()
    ; workspace_config = None
    ; registry_busy = false
    ; asic = None
    ; asic_request_id = 0
    ; context_epoch = 0
    ; selecting_chip = false
    ; staged_contexts = String.Table.create ()
    ; catalog_open_checked = false
    ; background_summary_attempted = false
    ; resource_navigation_intent = ref ()
    ; preparation_request_id = 0
    ; asic_applied_id = 0
    ; timing_demand = None
     ; timing_preload = Terminal_presentation.Timing_preload.empty
     ; timing_detail_preload = Terminal_presentation.Timing_preload.empty
     ; timing_detail_lane = None
    ; timing_index_inflight = []
    ; timing_preload_receipt = None
    ; view_on_allocation = None
    ; remembered_selection = None
    ; preferences_loaded = true
    ; presentation_preferences_loaded = Some "fixture"
    ; presentation_preferences = None
    ; presentation_preference_notice = None
    ; preference_saves = Deferred.unit
    ; asic_reads = Asic_intents.empty
    ; remembered_acceptance = ""
    ; artifact_viewer = None
    ; artifact_binary_viewer = None
    ; artifact_export_busy = false
    ; export_clipboard = Export_clipboard.create ()
    ; waveform = None
    ; waveform_visible = false
    ; waveform_generation = 0
    ; waveform_history = []
     ; waveform_workspaces = []
     ; waveform_testing_observed = None
     ; waveform_read_busy = false
     ; waveform_prepare_busy = false
     ; waveform_preferences_loaded = None
     ; waveform_preferences_ready = false
    ; waveform_preferences_pending = None
    ; waveform_preferences_saved = None
    ; waveform_preferences_failed = false
    ; waveform_open_generation = 0
    ; waveform_value_layout = Inline
    ; waveform_display_loaded = None
    ; waveform_display_revision = 0
    }
  in
  reconcile_selection session;
  preserve_selected_job session fixture.selected_job;
  List.iter fixture.logs ~f:(fun { job; records; fetch } ->
    let state = log_state session job in
    state.records <- records;
    state.next_offset
    <- List.fold records ~init:0 ~f:(fun offset record ->
         Int.max offset (record.offset + 1));
    state.fetch <- fetch);
  Option.iter fixture.artifact_view ~f:(fun { artifact; content; truncated } ->
    session.artifact_view
    <- Some
         (create_artifact_view
            ?name:(artifact_name session artifact)
            ~artifact
            ~content
            ~truncated
            ()));
  Option.iter fixture.hierarchy ~f:(fun (hierarchy, state) ->
    let nodes, children = index_hierarchy hierarchy in
    session.hierarchy_view
    <- Some
         { hierarchy
         ; nodes
         ; children
         ; selected_key = state.selected_key
         ; expanded = String.Set.of_list state.expanded
         ; scroll = 0
         ; pane_scroll = 0
         });
  session
;;

let capture_dimensions =
  [ { Bonsai_term.Dimensions.width = 80; height = 24 }
  ; { Bonsai_term.Dimensions.width = 120; height = 40 }
  ]
;;

let render_to_string session dimensions ~cap =
  let { Bonsai_term.Dimensions.width; height } = dimensions in
  let buffer = Buffer.create (width * height * 2) in
  Notty.Render.to_buffer
    buffer
    cap
    (0, 0)
    (width, height)
    (Bonsai_term.View.Private.notty_image (render session dimensions));
  Buffer.contents buffer
;;

let capture_baseline_frames ~directory =
  Core_unix.mkdir_p directory;
  let written =
    List.concat_map Baseline_fixture.all ~f:(fun fixture ->
      List.concat_map capture_dimensions ~f:(fun dimensions ->
        let { Bonsai_term.Dimensions.width; height } = dimensions in
        let stem = sprintf "%s.%dx%d" fixture.name width height in
        (* A fresh session per capture: [render] reconciles scroll offsets in place, so a
           reused session would carry the previous size's state into the next capture. *)
        [ ( stem ^ ".txt"
          , render_to_string
              (session_of_baseline_fixture fixture)
              dimensions
              ~cap:Notty.Cap.dumb
            ^ "\n" )
        ; ( stem ^ ".ansi"
          , render_to_string
              (session_of_baseline_fixture fixture)
              dimensions
              ~cap:Notty.Cap.ansi )
        ]))
  in
  List.iter written ~f:(fun (name, contents) ->
    Out_channel.write_all (Filename.concat directory name) ~data:contents);
  List.iter Baseline_fixture.all ~f:(fun fixture ->
    printf "%s: %s\n" fixture.name fixture.summary);
  printf "wrote %d files to %s\n" (List.length written) directory
;;

let key_is char = function
  | Bonsai_term.Event.Key.ASCII value -> Char.equal char value
  | Uchar value -> Uchar.equal value (Uchar.of_char char)
  | _ -> false
;;

let active_waveform_runtime session =
  Option.bind (Host.active session.host) ~f:(fun workspace ->
    Option.map
      (List.Assoc.find
         session.waveform_workspaces
         (Workspace.Workspace_id.to_string workspace.id)
         ~equal:String.equal)
      ~f:(fun rt -> workspace.id, rt))
;;

let waveform_context session =
  if session.waveform_visible
  then
    Option.map session.waveform ~f:(fun v -> v, fun view -> session.waveform <- Some view)
  else
    Option.map (active_waveform_runtime session) ~f:(fun (_, rt) ->
      rt.view, fun view -> rt.view <- view)
;;

let library_commands session ~f =
  Option.value_map session.opened ~default:[] ~f:(fun opened ->
    List.filter_map opened.workspace.items ~f:(fun item ->
       if not (String.equal item.kind "library")
       then None
       else Option.map item.source_path ~f:(fun path ->
         let dir =
           match String.split path ~on:'/' with
           | "_build" :: context :: rest
             when List.mem opened.workspace.contexts context ~equal:String.equal ->
             if List.is_empty rest then "." else String.concat rest ~sep:"/"
           | _ -> path
         in
         let label = String.concat item.names ~sep:", " in
         f label dir)))
;;

let inspected_run session =
  match Host.focused session.host with
  | Some tile when String.equal tile.kind "run-selector"
                   && Option.is_none (Host_view.inspection_explorer session.host tile)
                   && Option.is_none (Host_view.artifact_inspector session.host tile) ->
    Host_view.local_menu_run session.host (host_data session) tile
  | _ -> Terminal_presentation.Stage_launch_commands.inspected_run session.host
;;

let verify_evidence_command session =
  let target =
    match inspected_run session with
    | Some _ as run -> run
    | None -> Terminal_presentation.Stage_launch_commands.workspace_run session.host
  in
  Option.bind target ~f:(fun run ->
    Option.bind session.asic ~f:(fun snapshot ->
      if List.exists snapshot.runs ~f:(fun registered -> Run_ref.equal run registered.run)
      then
        Some
          (Host.command
             Host.verify_evidence_command_id
             "Verify evidence"
             "refresh validate source for the current ASIC run"
             (Asic (Refresh run)))
      else None))
;;

let testing_catalog_tile (tile : Workspace.Tile.t) =
  String.equal tile.kind (Testing_workspace.pane_kind Catalog)
;;

let declaration_command session =
  Option.bind (Host.focused session.host) ~f:(fun tile ->
    if not (testing_catalog_tile tile)
    then None
    else (
      let offer =
        match editor_project session, Host.testing session.host tile.id with
        | None, _ -> Error "Open the project locally to jump to a declaration"
        | Some project, Some (_, scope, state)
          when String.equal scope (Project_id.to_string project.id) ->
          let catalog = Testing_workspace.catalog state in
          (match Simulation_catalog.suite_id catalog, Simulation_catalog.case_id catalog with
           | Some suite_id, Some case_id
             when List.exists (Simulation_catalog.visible_cases catalog) ~f:(fun c ->
               String.equal c.id case_id) ->
             Silver_backend.Testing_declaration.offer
               ~project:project.id ~declarations:(Simulation_catalog.declarations catalog)
               ~suite_id ~case_id
           | _ -> Error "Select a test in the Testing catalog first")
        | _ -> Error "The project's Testing catalog is not available yet"
      in
      let unavailable, action =
        match offer with
        | Ok offer -> None, Host.Module_jump offer
        | Error reason -> Some reason, Host.Unavailable reason
      in
      Some (Host.command ?unavailable "testing.declaration" "Open declaration"
              "gd selected test source" action)))
;;

let share_command =
  Host.command "project.share-cobalt" Share_wizard.title "share project local editor"
    Share_with_cobalt
;;

let authoring_build_tool session = Option.value (project_build_tool session) ~default:Dune

let fpga_groups ~launchable (catalog : Fpga_catalog.t) =
  let target (target : Fpga_catalog.target) =
    let launch stage =
      let action : Fpga_action.t =
        { kind = target.kind; id = target.id; stage; catalog_digest = catalog.digest
        ; profile = None; resume = None }
      in
      let title =
        match stage with
        | Fpga_action.Stage.Rtl -> "Generate RTL"
        | Synth -> "Run synthesis"
        | Implement -> "Run implementation"
        | Bitstream -> "Build bitstream"
      in
      Host.command
        ?unavailable:(Option.some_if (not launchable) "The local daemon does not support FPGA jobs")
        ("fpga.launch." ^ Fpga_action.Stage.name stage)
        title target.part (Launch_fpga action)
    in
    let history =
      Host.command "fpga.history" "Inspect FPGA runs…" "logs reports artifacts history"
        (Fpga_history (Some (target.kind, target.id)))
    in
    let summary =
      Host.command "fpga.target" "Inspect target…" "read declaration"
        (Fpga_summary
           ([ target.id ^ " · " ^ target.part; "Top: " ^ target.top; "Sources: " ^ target.directory ]
            @ List.map target.constraints ~f:(fun path -> "Constraint: " ^ path)
            @ List.map target.uses ~f:(fun ip -> "Uses IP: " ^ ip)))
    in
    let overview = Host.command "fpga.select-target" "Open FPGA target in Overview"
        "select FPGA context" (Open_fpga (Some (Fpga_ui.key target))) in
    target.id, target.directory, overview
      :: List.map (Fpga_ui.endpoints catalog target.kind) ~f:launch @ [ history; summary ]
  in
  List.filter_map catalog.boards ~f:(fun board ->
    let images = List.filter catalog.images ~f:(fun image ->
      Option.equal String.equal image.board (Some board.id)) in
    Option.some_if (not (List.is_empty images))
      ("FPGA Images · " ^ board.id, List.map images ~f:target))
  @ Option.to_list (Option.some_if (not (List.is_empty catalog.synthesis))
      ("Synthesis Targets", List.map catalog.synthesis ~f:target))
  @ Option.to_list (Option.some_if (not (List.is_empty catalog.boards))
      ("Platforms", List.map catalog.boards ~f:(fun board ->
         board.id, board.directory,
         [ Host.command "fpga.platform" "Inspect platform…" "read declaration"
             (Fpga_summary [ board.id; "Part: " ^ board.part; "Sources: " ^ board.directory ]) ])))
;;

let offers_project_authoring (opened : V1.Open_project.Payload.t) =
  V1.Environment_summary.uses_dune opened.environment
  || V1.Dune_workspace.Inspection.supports_bluespec_authoring opened.workspace
;;

let host_catalog_base session =
  let fpga_only = fpga_only session in
  (if session.local_project_files && Option.is_some session.opened
   then Host.project_entry_commands
   else [])
  @
  (match session.opened with
   | None -> []
   | Some _ when not (List.mem session.hello.capabilities Authoring.capability ~equal:String.equal) ->
     []
   | Some opened when not (offers_project_authoring opened) -> []
   | Some _ ->
     (match authoring_build_tool session with
      | Dune ->
         [ Host.command "project.new-ip" "New IP Library…" "new ip" Choose_ip_template
         ; Host.command "project.new-module" "New Module…" "new module" Choose_module_directory
         ]
         @ (if fpga_only then [] else
         [ Host.command "project.new-chip" "New Chip Target…" "new chip" Choose_chip_source
         ; Host.command "project.new-flow" "New Flow…" "new methodology" (New_flow None)
         ; Host.command "project.duplicate-profile" "Duplicate Profile…" "copy settings" (Duplicate_profile None)
         ])
      | Bazel ->
        [ Host.command "project.new-ip" "New IP Library…" "new ip bluespec bazel"
            (Name_starter Bluespec_ip)
        ; Host.command "project.new-module" "New Module…" "new module bluespec bazel"
            Choose_module_directory
        ])
     @ library_commands session ~f:(fun label dir ->
       Host.command ("project.library." ^ label ^ ":" ^ dir)
         (Artifact_view.safe ("Library: " ^ label ^ " · " ^ dir))
         "select library actions" (Library_actions dir)))
   @ (match session.opened with
      | None -> [ share_command ]
      | Some _ ->
        [ Host.command "project.manage" "Manage This Project…" "project browser" Manage_project
        ; share_command
        ])
    @ Option.value_map (fpga_workspace_defaults session) ~default:[] ~f:(fun _ ->
       [ Host.command "fpga.workspace-defaults" "Apply FPGA workspace defaults"
           "upgrade the primary Overview; close exact stock duplicates" Apply_fpga_workspace_defaults ])
  @
   (if session.local_project_files
       && not fpga_only
      && Option.is_some session.opened
      && (match authoring_build_tool session with Dune -> true | Bazel -> false)
      && not (adopted_here session)
      && not (Option.exists session.asic ~f:(fun asic -> asic.configured))
   then
     [ Host.command
         "project.setup"
         "Set up project…"
         "add ASIC starter import existing chip design executable configure provider"
         Setup_project
     ]
   else [])
   @ List.filter
     (Host.catalog
        ?build_tool:(project_build_tool session)
        session.host
        ~project:(current_project session)
        ~jobs:(project_jobs session))
      ~f:(fun command -> not (fpga_only && match command.action with
        | Discover_asic -> true
        | _ -> String.equal command.id "workspace.restore-default-layout.overview"))
   @ Option.value_map (fpga_root session) ~default:[] ~f:(fun root ->
     let available =
       Fpga_catalog.checked (fun () ->
         Fpga_catalog.present ~root || Poly.equal
           (Sys_unix.file_exists (Filename.concat root Fpga_run.base)) `Yes)
       |> Result.ok |> Option.value ~default:false
     in
     if available
       then [ { (Host.command "fpga.open" "Open FPGA Overview"
                  "open Overview choose image IP out-of-context target" (Open_fpga None))
                with exact_queries = if fpga_only then [ "ov" ] else [] }
           ; Host.command "fpga.choose-target" "Choose hardware target…"
               "FPGA image IP out-of-context ASIC chip context"
               (Fpga_input (Target, Pick_target))
           ; Host.command "fpga.project-history" "Inspect all FPGA runs…"
               "job history logs reports artifacts" (Fpga_history None) ]
      else [])
   @ (if fpga_only then
        [ Host.command "workspace.restore-default-layout.overview"
            "Restore default layout: Overview (hide extras)" "restore primary FPGA preset layout"
            Restore_fpga_overview ]
      else [])
  @ Option.to_list (declaration_command session)
  @ Option.to_list (verify_evidence_command session)
  @ Option.value_map (editor_project session) ~default:[] ~f:(fun project ->
    [ Host.command "editor.open" "Open project file…" "editor path line column cobalt"
        (Editor_prompt project.id) ])
  @ (match session.terminal, terminal_project_root session with
     | Some _, Some _ ->
       [ Host.command "terminal.toggle" "Toggle Terminal (Space /, F10)" "shell toggleterm"
           (Toggle_terminal None)
       ; Host.command
           ?unavailable:(Option.some_if (not (terminal_visible session)) "No terminal is open")
           "terminal.close" "Close Terminal" "hide terminal shell toggleterm" Close_terminal
       ; Host.command "terminal.restart" "Restart Exited Terminal (F12)" "shell toggleterm restart"
           Restart_terminal
       ; Host.command "terminal.center" "Terminal: Center" "shell floating center placement"
           (Set_terminal_placement `Center)
       ; Host.command "terminal.bottom" "Terminal: Bottom" "shell dock bottom placement"
           (Set_terminal_placement `Bottom)
       ]
       @ List.init 9 ~f:(fun i ->
         let number = i + 1 in
         Host.command
           (sprintf "terminal.toggle.%d" number)
           (sprintf "Toggle Terminal %d (Alt+%d)" number number)
           (sprintf "shell %d toggleterm %d" number number)
           (Toggle_terminal (Some number)))
     | _ -> [])
  @ Option.value_map (waveform_context session) ~default:[] ~f:(fun (view, _) ->
    List.map
      [ "toggle", "Toggle focused signal (Enter)"
      ; "in", "Zoom in"
      ; "out", "Zoom out"
      ; "fit", "Fit full trace (f)"
      ; "default", "Default extent: eight inferred clock periods (d)"
      ; "first", "First timestamp"
      ; "last", "Last timestamp"
      ; "identity", "Inspect exact identity"
      ; "refresh", "Reload pinned bytes and artifact list"
      ; "values-inline", "Signal values: Inline (aligned columns; default)"
      ; "values-stacked", "Signal values: Stacked (two rows per signal)"
      ; "back", "Return from quick inspection"
      ]
      ~f:(fun (id, title) ->
        Host.command
          ("waveform." ^ id)
          ("Waveform: " ^ title)
          "wave vcd cursor signal"
          (Waveform_control (id, view.artifact)))
    @ [ Host.command
          "waveform.workspace"
          "Waveform: Open dedicated Waveforms workspace"
          "signals waves picker logs"
          (Simulation_waveform_workspace view.artifact)
      ])
  @ Option.value_map (active_waveform_runtime session) ~default:[] ~f:(fun (_, rt) ->
    List.map rt.artifacts ~f:(fun artifact ->
      Host.command
        ?unavailable:
          (Result.error (Simulation_export.embedded_vcd artifact)
           |> Option.map ~f:Error.to_string_hum)
        ("waveform.pick." ^ artifact.id)
        ("Waveform: Select VCD " ^ artifact.label)
        "explicit retarget pinned attempt"
        (Simulation_waveform_workspace artifact)))
  @ (match Host.focused session.host with
     | Some tile when Host.simulation_kind tile.kind ->
       let v = Host.simulation session.host tile.id in
       let cmd id title operation =
         Host.command
           ("simulation." ^ id)
           ("Simulation: " ^ title)
           "suite cases seed history"
           (Host.Simulation (tile.id, operation))
       in
       [ cmd "discover" "Discover suites explicitly" Discover
       ; cmd "history" "Newest history page" (History { before = None; limit = 25 })
       ]
       @ Option.value_map v.snapshot ~default:[] ~f:(fun s ->
         Option.value_map s.next_before ~default:[] ~f:(fun before ->
           [ cmd
               "older"
               "Older history page"
               (History { before = Some before; limit = 25 })
           ])
         @ List.map s.attempts ~f:(fun a ->
           cmd ("open." ^ a.id) ("Reopen " ^ a.id ^ " " ^ a.suite) (Observe a.id))
         @
         if Testing_workspace.is_pane tile.kind
         then []
         else
           Option.value_map s.discovery ~default:[] ~f:(fun d ->
             List.map d.suites ~f:(fun suite ->
               Host.command
                 ("simulation.launch." ^ suite.id)
                 ("Simulation: Launch form " ^ suite.label)
                 "seed parameters cases"
                 (Simulation_form
                    ( tile.id
                    , Option.value s.discovery_digest ~default:""
                    , suite
                    , submission_key "simulation" )))))
       @ (if Testing_workspace.is_pane tile.kind
          then
            [ Host.testing_launch_command session.host tile.id
            ; Host.command
                "simulation.catalog-accept"
                "Simulation: Accept current discovery for selected subset"
                "stale catalog"
                (Testing_accept tile.id)
            ]
          else [])
       @ Option.value_map
           (Host.testing session.host tile.id)
           ~default:[]
           ~f:(fun (_, _, state) ->
             Option.value_map
               (Testing_workspace.workload_artifact state)
               ~default:[]
               ~f:(fun artifact ->
                 [ Host.command
                     "workloads.inspect-result"
                     "Inspect workload result (selected Testing case)"
                     "memory workload retained result reference"
                     (Host.Workload_reference (tile.id, artifact))
                 ]))
       @ Option.value_map (Simulation_view.detail v) ~default:[] ~f:(fun d ->
         [ cmd "cancel" ("Cancel " ^ d.id) (Cancel d.id) ]
         @ Host.simulation_log_commands tile
         @ List.map d.cases ~f:(fun c ->
           Host.command
             ("simulation.case." ^ c.case_id)
             ("Simulation: Select case " ^ c.case_id)
             "detail failure"
             (Simulation_case (tile.id, c.case_id)))
         @ Host.simulation_selection_commands session.host tile ~submission_key)
     | _ -> [])
  @ Option.value_map (current_generation session) ~default:[] ~f:(fun job ->
    List.map job.artifacts ~f:(fun id ->
      Host.command
        ("preparation.generic-rtl-artifact." ^ Artifact_id.to_string id)
        ("Generic RTL "
         ^ Job_id.to_string job.id
         ^ ": artifact "
         ^ Artifact_id.to_string id)
        "generate-rtl current target configuration read-only output"
        (Preparation_open_artifact id)))
  @ (Terminal_presentation.Preparation_view.attempts session.host.preparation
     |> List.concat_map ~f:(fun a ->
       Option.value_map a.bundle ~default:[] ~f:(fun b ->
         List.map b.artifacts ~f:(fun id ->
           Host.command
             ("preparation.artifact." ^ a.id ^ "." ^ Artifact_id.to_string id)
             ("Preparation " ^ a.id ^ ": artifact " ^ Artifact_id.to_string id)
             "bundle published inspect read-only"
             (Preparation_open_bundle_artifact (a.id, id))))))
  @ Option.value_map
      (Launch_preferences.for_target session.asic session.remembered_selection)
      ~default:[]
      ~f:(fun selection ->
        let available =
          Option.value_map session.asic ~default:false ~f:(fun asic ->
            Launch_preferences.available selection asic.flows)
        in
        [ Host.command
            ?unavailable:
              (if available
               then None
               else
                 Some
                   "Remembered flow/profile is not currently discovered; discover it \
                    explicitly")
            "asic.plan-remembered"
            (Artifact_view.safe
               ("Plan remembered inputs: " ^ Launch_preferences.label selection))
            "run synth last used"
            (Asic (Plan selection))
        ])
   @ Terminal_presentation.Stage_launch_commands.commands
       ~inspected:(inspected_run session)
       session.host
       ~asic:session.asic
       ~remembered:session.remembered_selection
   @ Terminal_presentation.Stage_launch_commands.cancellation_commands
       session.host
       ~project:(Option.map (current_project session) ~f:(fun project -> project.id))
       ~asic:session.asic
       ~inspected:(inspected_run session)
  @ Host.launch_commands
      session.host
      ~preview:(Option.bind session.asic ~f:(fun asic -> asic.preview))
      ~view_pending:(Option.is_some session.view_on_allocation)
  @ Option.value_map session.asic ~default:[] ~f:(fun asic ->
    List.filter_opt
      [ Option.some_if (not (List.is_empty asic.flows))
          (Host.command "project.run-flow" "Run Flow…" "existing flow profile endpoint" Run_flow)
      ; Option.some_if (List.exists asic.chips ~f:(fun chip -> not (List.is_empty chip.variants)))
          (Host.command "asic.pick-chip" "Select Launch Target…" "select chip target project launch chip variant" Pick_chip_target) ]
    @ Terminal_presentation.Stage_launch_commands.chip_commands asic
    @ List.concat_map asic.flows ~f:(fun flow ->
      (Host.command
         ("asic.describe." ^ flow.id)
         ("Describe ASIC flow " ^ flow.id)
         "endpoints parameters"
         (Asic (Describe flow.id))
       :: List.map flow.profiles ~f:(fun profile ->
         Host.command
           ("asic.plan." ^ flow.id ^ "." ^ profile)
           (Artifact_view.safe
              ("Plan ASIC "
               ^ flow.id
               ^ " / "
               ^ profile
               ^ " (enter endpoint) — "
               ^ Launch_preferences.chip_label asic.chip_target))
           "run synth preview"
           (Edit_plan (flow.id, profile))))
      @ List.map flow.profiles ~f:(fun profile ->
        Host.command
          ("preparation.inputs." ^ flow.id ^ "." ^ profile)
          (Artifact_view.safe
             ("Preparation inputs: "
              ^ flow.id
              ^ " / "
              ^ profile
              ^ " — "
              ^ Launch_preferences.chip_label asic.chip_target))
          "selected flow endpoint overrides EDA-less no launch"
          (Edit_preparation (flow.id, profile))))
     @ Host.asic_cancel_commands ~include_producers:false asic
    @ List.map asic.finalizations ~f:(fun finalization ->
      Host.command
        ("asic.finalize-observe." ^ finalization.key)
        ("Reconnect finalization " ^ finalization.key ^ " (read-only)")
        "observe phase acceptance status"
        (Asic (Observe_finalization finalization.key)))
    @ List.concat_map asic.runs ~f:(fun run ->
      [ Host.command
          ("asic.refresh." ^ Host_view.run_label run.run)
          ("Refresh evidence " ^ Host_view.run_label run.run)
          "validate source"
          (Asic (Refresh run.run))
      ; Host.command
          ("asic.inspect-finalization." ^ Host_view.run_label run.run)
          ("Inspect finalization for "
           ^ Host_view.run_label run.run
           ^ " (enter exact attempt)")
          "import terminal results timing physical checks read-only"
          (Edit_finalization run.run)
      ; Host.command
          ("asic.artifacts." ^ Host_view.run_label run.run)
          ("Browse reports/artifacts " ^ Host_view.run_label run.run)
          "catalog report bounded text"
          (Browse_artifacts run.run)
      ]
      @ (let stage, analysis =
           Terminal_presentation.Overview_tiles.timing_inspection_target
             ~asic:session.asic
             ~run:run.run
         in
         [ Host.command
             ("asic.inspection.timing." ^ Host_view.run_label run.run)
             ("Inspect timing paths " ^ Host_view.run_label run.run ^ " · " ^ stage)
             "typed rows endpoints corner group producer exact captured analysis"
             (match analysis with
              | Some target -> Browse_analysis (run.run, target)
              | None -> Browse_inspection (run.run, "timing", stage))
         ; Host.command
             ("asic.inspection.separate-timing." ^ Host_view.run_label run.run)
             ("Separate Timing investigation " ^ Host_view.run_label run.run)
             "explicit captured independent workspace exact source"
             (Browse_separate_timing run.run)
         ])
      @ List.map Inspection_view.defaults ~f:(fun (domain, stage) ->
        Host.command
          ("asic.inspection." ^ domain ^ "." ^ Host_view.run_label run.run)
          ("Inspect "
           ^ (if String.equal domain "timing" then "timing paths" else domain)
           ^ " "
           ^ Host_view.run_label run.run
           ^ " · "
           ^ stage)
          "typed rows endpoints corner group producer"
          (Browse_inspection (run.run, domain, stage)))
      @ Option.value_map run.execution_file ~default:[] ~f:(fun execution_file ->
        [ Host.command
            ("asic.finalize." ^ Host_view.run_label run.run)
            ("Finalize (collect) " ^ Host_view.run_label run.run)
            "collect terminal reports"
            (Finalize_collect (run.run, execution_file))
        ; Host.command
            ("asic.finalize-accept." ^ Host_view.run_label run.run)
            ("Finalize and accept " ^ Host_view.run_label run.run)
            "explicit collateral testbench replay"
            (Edit_acceptance (run.run, execution_file))
        ])))
;;

(* Contextual actions for the focused view lead the palette and key dispatch. *)
let host_catalog session =
  let fpga_commands =
    if not (List.exists (Host.tiles session.host) ~f:(fun tile -> Fpga_ui.is_pane tile.kind))
    then []
    else
      List.map
        [ "profile", "Choose FPGA profile…", Fpga_ui.Target, Fpga_ui.Pick_profile
        ; "through", "Choose FPGA through-stage…", Target, Pick_through
        ; "review", "Review FPGA launch…", Target, Review_launch
        ; "details", "Inspect selected FPGA run…", Runs, Open
        ; "follow", "Follow latest FPGA run", Runs, Follow
        ; "baseline", "Set or clear FPGA comparison baseline", Runs, Set_baseline
        ; "compare", "Compare FPGA runs…", Runs, Compare
        ; "continue", "Continue FPGA checkpoint…", Runs, Continue
        ]
        ~f:(fun (id, title, pane, input) ->
          Host.command ("fpga." ^ id) title "FPGA Overview" (Fpga_input (pane, input)))
  in
  let resource_commands =
    Option.value_map session.asic ~default:[] ~f:(fun asic ->
      let source_label label (selection : Asic.Selection.t option) =
        match Option.bind selection ~f:(fun s -> s.chip_target) with
        | Some target -> label ^ " · " ^ Launch_preferences.chip_label (Some target)
        | None -> label
      in
      let select label target =
        Host.command
          ("resources.select."
           ^ Plain_rpc.digest
               (Sexp.to_string_mach (Asic_resources.Target.sexp_of_t target)))
          ("Resources: Select " ^ label)
          "exact source inventory read only"
          (Resource_target (Some target))
      in
      List.map (Resources_view.snapshot session.asic).sources ~f:(fun s ->
        select ("source " ^ s.Asic_resources.Source.label ^ " · " ^ s.id) s.target)
      @ List.map asic.workflows ~f:(fun w ->
        let command =
          select (source_label ("workflow bundle " ^ w.Asic.Fresh.Workflow.id) (Some w.intent.selection))
            (Workflow_bundle w.id)
        in
        if Option.is_some w.prepared
        then command
        else
          { command with
            unavailable = Some ("Workflow has no emitted bundle: " ^ w.elaboration_status)
          })
      @ List.map asic.runs ~f:(fun r ->
         select (source_label ("execution " ^ r.Asic.Run.run.id) r.selection) (Run r.run))
      @ List.filter_map asic.finalizations ~f:(fun f ->
        Option.map f.Asic.Finalization.attempt ~f:(fun attempt ->
          select ("finalization " ^ attempt) (Finalization { run = f.run; attempt }))))
  in
  let workload_commands =
    Workloads_view.results (Workloads_view.snapshot session.asic)
    |> List.map ~f:(fun (result, _) ->
      let view =
        Option.value_map
          (Host.focused session.host)
          ~default:Workloads_view.empty
          ~f:(fun tile -> (Host.local session.host tile.id).workloads)
      in
      let expected_digest =
        match
          Workloads_view.inspection_query
            view
            result
            (Workloads_view.snapshot session.asic)
        with
        | Some (Inspect q) -> q.expected_digest
        | _ -> None
      in
      Host.command
        ("workloads.select." ^ Terminal_presentation.Plain_rpc.digest result)
        ("Workloads: Select " ^ result)
        "retained result source"
        (Workload_result (result, expected_digest)))
  in
  Host.contextual
    session.host
    (fpga_commands @ host_catalog_base session @ resource_commands @ workload_commands)
;;

let timing_prefetch_neighbors = ref 2

let activate_timing_demand ?(automatic = false) session tile view =
  let neighbors =
    if automatic || not session.host.timing_preload then 0 else !timing_prefetch_neighbors
  in
  match session.timing_demand with
  | Some (previous, client, demand)
    when Workspace.Workspace_id.equal previous.workspace tile.Workspace.Tile.workspace
         && phys_equal client session.client ->
     demand := Terminal_presentation.Timing_demand.restart !demand ~view ~automatic ~neighbors;
     session.timing_demand <- Some (tile, client, demand)
  | _ ->
    session.timing_demand
    <- Some
         ( tile
         , session.client
         , ref
             (Terminal_presentation.Timing_demand.create
                 ~automatic
                 ~neighbors
                view) )
;;

let open_timing_workspace ?analysis ?(separate = false) session ~(run : Run_ref.t) ~stage =
  let instance = session.hello.instance_id in
  let client = session.client in
  let project = Option.map (current_project session) ~f:(fun p -> p.Project.id) in
  match session.host.registry, Host.active session.host with
  | Some initial, Some active ->
    let name = "Timing · captured " ^ run.id ^ " · " ^ submission_key "inspect" in
    let valid () =
      V1.Daemon_instance_id.equal instance session.hello.instance_id
      && phys_equal client session.client
      && Option.equal
           Project_id.equal
           project
           (Option.map (current_project session) ~f:(fun p -> p.Project.id))
      && Option.exists session.host.registry ~f:(fun s ->
        Workspace.Session_id.equal initial.session_id s.session_id)
    in
    let%bind workspace =
      match
        if separate
        then
          Host.matching_timing_analysis
            session.host
            { initial with
              workspaces =
                List.filter initial.workspaces ~f:(fun w ->
                  String.is_prefix w.name ~prefix:"Timing · captured ")
            }
            ~run
            ~analysis
        else
          Host.builtin_timing_in_window initial ~window:active.window
          |> Option.bind ~f:(fun w -> Host.matching_timing ~workspace:w.id initial ~run)
      with
      | Some workspace -> return (Some workspace.id)
      | None when not separate ->
        let notice =
          "Built-in Timing has a different selected run / pin, or hidden panes. Fix \
           bindings/visibility; Separate Timing investigation."
        in
        session.host
        <- { session.host with notice; timing_navigation_notice = Some notice };
        return None
      | None ->
        let template =
          (Silver_workspaces.Presets.builtins "timing" |> Or_error.ok_exn)
            .template
        in
        let%bind () =
          mutate_workspace
            session
            (Instantiate_template
               { window = active.window; template = { template with name } })
        in
        if not (valid ())
        then return None
        else (
          match session.host.registry with
          | None -> return None
          | Some current ->
            (match
               List.find (Workspace.open_workspaces current) ~f:(fun w ->
                 String.equal w.name name
                 && not
                      (List.exists initial.workspaces ~f:(fun old ->
                         Workspace.Workspace_id.equal old.id w.id)))
             with
             | None -> return None
             | Some workspace ->
               let%bind () = mutate_workspace session (Make_independent workspace.id) in
               if not (valid ())
               then return None
               else (
                 match session.host.registry with
                 | None -> return None
                  | Some registry ->
                    if not (Workspace.is_workspace_open registry workspace.id)
                   then return None
                   else (
                     let workspace = Workspace.workspace registry workspace.id in
                     let context = Workspace.context registry workspace.context in
                     (* Never select through a shared context if independence was
                        rejected. *)
                     if Workspace.Context_id.equal context.id registry.main_context
                        || List.exists initial.contexts ~f:(fun old ->
                          Workspace.Context_id.equal old.id context.id)
                        || List.count registry.workspaces ~f:(fun w ->
                             Workspace.Context_id.equal w.context context.id)
                           <> 1
                     then return None
                     else (
                       let%map () =
                         mutate_workspace
                           session
                           (Select_run
                              { workspace = workspace.id
                              ; context = context.id
                              ; expected_selection_revision = context.selection_revision
                              ; run = Some run
                              })
                       in
                       Some workspace.id)))))
    in
    (match workspace with
     | None -> return ()
     | Some workspace when valid () ->
       (match session.host.registry with
        | None -> return ()
        | Some registry ->
          (match Host.matching_timing ~workspace registry ~run with
           | Some matching when Workspace.Workspace_id.equal matching.id workspace ->
             (match
                List.find registry.tiles ~f:(fun tile ->
                  Workspace.Workspace_id.equal tile.workspace workspace
                  && String.equal tile.kind "timing-paths"
                  && Option.value_map
                       matching.zoomed_tile
                       ~default:true
                       ~f:(Workspace.Tile_id.equal tile.id)
                  && not tile.hidden)
              with
              | None -> return ()
              | Some tile ->
                let generation =
                  List.Assoc.find
                    session.host.timing
                    (Workspace.Workspace_id.to_string workspace)
                    ~equal:String.equal
                  |> Option.value_map ~default:1 ~f:(fun view ->
                    view.Inspection_view.generation + 1)
                in
                let view =
                  Host.timing session.host tile
                  |> Option.filter ~f:(fun view ->
                    String.equal view.stage stage
                    && Run_ref.equal view.run run
                    && Option.equal
                         Asic_inspection.Analysis_target.equal
                         view.analysis
                         analysis)
                  |> Option.value
                       ~default:
                         (Timing_workspace.with_analysis
                            (Timing_workspace.create ~generation ~run ~stage)
                            analysis)
                in
                let view =
                  { view with
                    Inspection_view.workspace_epoch =
                      Some (Host.timing_epoch registry workspace)
                  }
                in
                let view =
                  Option.value_map
                    session.asic
                    ~default:view
                    ~f:(Inspection_view.reconcile view)
                in
                activate_workspace session workspace;
                session.host <- Host.set_timing session.host tile view;
                session.host
                <- Host.set_local
                     session.host
                     tile.id
                     { (Host.local session.host tile.id) with
                       artifacts = None
                     ; inspection = None
                     };
                session.host
                <- { session.host with
                     focus = Some tile.id
                   ; notice = "Timing investigation · captured run " ^ run.id
                   ; timing_navigation_notice = None
                   };
                activate_timing_demand session tile view;
                drive_timing_demand session;
                if Option.is_some view.index
                then return ()
                else (
                  let operation = Inspection_view.operation ~refresh:false view in
                  asic_request
                    ~inspection_request:(tile.id, Inspection_view.capture view operation)
                    session
                    operation))
           | _ -> return ()))
     | Some _ -> return ())
  | _ -> return ()
;;

let waveform_action_admitted session artifact =
  let open Or_error.Let_syntax in
  let%bind () = Simulation_export.embedded_vcd artifact in
  let quick =
    session.waveform_visible
    && Option.value_map session.waveform ~default:false ~f:(fun v ->
      Simulation.Artifact.equal v.artifact artifact
      && Option.value_map (current_project session) ~default:false ~f:(fun p ->
        String.equal v.project (Project_id.to_string p.id)))
  in
  let pinned =
    Option.value_map (active_waveform_runtime session) ~default:false ~f:(fun (_, rt) ->
      Option.value_map (current_project session) ~default:false ~f:(fun p ->
        Project_id.equal p.id rt.pin.project)
      && Option.equal
           String.equal
           rt.pin.artifact.case_id
           artifact.Simulation.Artifact.case_id
      && List.exists
           (rt.pin.artifact :: rt.artifacts)
           ~f:(Simulation.Artifact.equal artifact))
  in
  let testing =
    Option.value_map (Host.focused session.host) ~default:false ~f:(fun tile ->
      Host.simulation_kind tile.kind
      && Host.waveform_eligible_for_tile session.host tile artifact)
  in
  if quick || pinned || testing
  then Ok ()
  else
    Or_error.error_string
      "Waveform selection unavailable or changed; select an exact captured case/artifact \
       and reopen"
;;

let open_waveform session (artifact : Simulation.Artifact.t) =
  match current_project session, waveform_action_admitted session artifact with
  | _, Error error ->
    session.host <- { session.host with notice = Error.to_string_hum error };
    return ()
  | None, _ -> return ()
  | Some project, Ok () ->
    let project_name = Project_id.to_string project.id in
    (* Retain navigation for eight identities without retaining eight parsed traces. Only
       the current viewer owns a model; revisiting another trace re-verifies its bytes
       before restoring its navigation. *)
    Option.iter session.waveform ~f:(fun view ->
      match view.loaded with
      | Ready _ ->
        let saved = Waveform_view.remember view in
        session.waveform_history
        <- saved
           :: List.filter session.waveform_history ~f:(fun previous ->
             not (Waveform_view.same previous ~project:view.project view.artifact))
           |> Fn.flip List.take 8
      | _ -> ());
    let saved =
      List.find session.waveform_history ~f:(fun view ->
        Waveform_view.same view ~project:project_name artifact)
    in
    let previous =
      Option.filter session.waveform ~f:(fun v ->
        Waveform_view.same v ~project:project_name artifact
        &&
        match v.loaded with
        | Ready _ -> true
        | _ -> false)
    in
    session.waveform_generation <- session.waveform_generation + 1;
    let generation = session.waveform_generation in
    let view =
      Option.first_some previous saved
      |> Option.value ~default:(Waveform_view.create ~project:project_name artifact)
    in
    clear_waveform_transients session;
    session.waveform <- Some (Waveform_routing.clear_view view);
    session.waveform_visible <- true;
    if Option.is_some previous
    then return ()
    else (
      let client = session.client in
      let instance_id = session.hello.instance_id in
      let current () =
        generation = session.waveform_generation
        && session.waveform_visible
        && phys_equal client session.client
        && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
        && Option.value_map (current_project session) ~default:false ~f:(fun p ->
          Project_id.equal p.id project.id)
      in
      let parsed = ref None in
      let%map result =
        match Simulation_export.identity artifact with
        | Error e -> return (Error e)
        | Ok (size, _) when size > Waveform_data.default_limits.max_bytes ->
          return
            (Or_error.error_string
               "Embedded VCD limit: 8 MiB; use export/external viewer")
        | Ok _ when not (String.equal (Simulation_export.suffix artifact) ".vcd") ->
          return
            (Or_error.error_string
               "Embedded viewer supports VCD only; use export/external viewer")
        | Ok _ ->
          Simulation_export.run_embedded
            ~artifact
            ~current
            ~viewer:None
            ~fetch:(fun ~offset ~limit ->
              let%map r =
                request session.diagnostics_file (fun () ->
                  Http.Client.simulation
                    client
                    { instance_id
                    ; project = project.id
                    ; operation =
                        Read_artifact_bytes
                          { attempt_id = artifact.attempt_id
                          ; artifact_id = artifact.id
                          ; sha256 = Option.value artifact.sha256 ~default:""
                          ; offset
                          ; limit
                          }
                    })
              in
              match r with
              | Error e -> Or_error.error_string e
              | Ok s ->
                Or_error.of_option
                  s.byte_page
                  ~error:(Error.of_string "Missing simulation byte page"))
            ~publish:(fun _ chunks ->
              In_thread.run (fun () ->
                let open Or_error.Let_syntax in
                let%map data = Waveform_data.parse (String.concat chunks) in
                parsed := Some data;
                "embedded verified VCD"))
            ~launch:(fun ~prog:_ ~args:_ -> return (Ok ()))
      in
      (* A closed/replaced viewer cannot be resurrected by an old request. The view's
         frozen identity never follows the polling Testing selection. *)
      if current ()
      then (
        let result =
          Result.bind result ~f:(fun _ ->
            Or_error.of_option !parsed ~error:(Error.of_string "No parsed waveform"))
        in
        let view = Option.value session.waveform ~default:view in
        let received =
          Waveform_view.receive ~restore_navigation:(Option.is_some saved) view result
        in
        session.waveform <- Some received)
      else if generation = session.waveform_generation && session.waveform_visible
      then
        session.waveform
        <- Some
             (Waveform_view.receive
                (Option.value session.waveform ~default:view)
                (Or_error.error_string
                   "Waveform load invalidated by project/connection change; return and \
                    reopen")))
;;

let waveform_pin_for_artifact session (artifact : Simulation.Artifact.t) =
  Or_error.bind (waveform_action_admitted session artifact) ~f:(fun () ->
    Or_error.try_with (fun () ->
      let project = Option.value_exn (current_project session) in
      let project_key, _ = preference_context session in
      let existing =
        Option.bind (active_waveform_runtime session) ~f:(fun (_, rt) ->
          if String.equal rt.pin.project_key project_key
             && String.equal rt.pin.artifact.attempt_id artifact.attempt_id
             && Option.equal String.equal rt.pin.artifact.case_id artifact.case_id
             && List.exists
                  (rt.pin.artifact :: rt.artifacts)
                  ~f:(Simulation.Artifact.equal artifact)
          then Some rt.pin.log
          else None)
      in
      let observed =
        Option.bind session.host.registry ~f:(fun registry ->
          List.find_map registry.tiles ~f:(fun tile ->
            if not (Host.simulation_kind tile.kind)
            then None
            else
              Option.bind
                (Simulation_view.detail (Host.simulation session.host tile.id))
                ~f:(fun detail ->
                  if Host.waveform_eligible_for_tile session.host tile artifact
                     && String.equal detail.id artifact.attempt_id
                     && List.exists
                          detail.artifacts
                          ~f:(Simulation.Artifact.equal artifact)
                  then
                    Some
                      (Waveforms.Job
                         { instance_id = session.hello.instance_id; job = detail.job })
                  else None)))
      in
      { Waveforms.project_key
      ; project = project.id
      ; artifact
      ; log =
          Option.first_some existing observed
          |> Option.value
               ~default:
                 (Unavailable
                    "No exact observed attempt job was available when this artifact was \
                     pinned")
      }))
;;

let open_waveform_workspace session artifact =
  session.waveform_open_generation <- session.waveform_open_generation + 1;
  let generation = session.waveform_open_generation in
  (* Capture provenance before preference I/O or registry creation can yield. *)
  match
    ( waveform_pin_for_artifact session artifact
    , session.host.registry
    , Host.active session.host )
  with
  | Ok pin, Some before, Some active ->
    let client = session.client
    and instance_id = session.hello.instance_id in
    let current () =
      generation = session.waveform_open_generation
      && phys_equal client session.client
      && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
      && Option.equal Workspace.Workspace_id.equal session.host.active (Some active.id)
      && (match Or_error.try_with (fun () -> fst (preference_context session)) with
          | Ok key -> String.equal key pin.project_key
          | Error _ -> false)
      && Option.value_map session.host.registry ~default:false ~f:(fun registry ->
        Workspace.Session_id.equal registry.session_id before.session_id)
    in
    let%bind () = load_waveform_preferences session in
    if not (current ())
    then return ()
    else (
      let%bind () =
        if Option.is_some session.waveform_preferences_pending
        then workspace_request session Get
        else return ()
      in
      if not (current ())
      then return ()
      else (
        let before = Option.value session.host.registry ~default:before in
        let%bind target =
          match Waveforms.handoff before with
          | `Existing workspace -> return (`Target (Some workspace))
          | `Closed -> return `Closed
          | `Create ->
            let%map () =
              mutate_workspace session (Waveforms.create ~window:active.window)
            in
            `Target
              (Option.bind session.host.registry ~f:(fun after ->
                 Waveforms.created ~before ~after))
        in
        match target with
        | `Target (Some workspace)
          when current ()
               && Option.exists session.host.registry ~f:(fun s ->
                 Workspace.is_workspace_open s workspace.id) ->
          clear_waveform_transients session;
          session.timing_demand <- None;
          session.host <- Host.set_waveform_pin session.host workspace.id pin;
          session.waveform_preferences_failed <- false;
          session.host <- Host.switch session.host workspace.id;
          Option.iter (current_project session) ~f:(reconcile_launch_context session);
          let has_session =
            Option.value_map session.host.registry ~default:false ~f:(fun registry ->
              List.exists registry.tiles ~f:(fun tile ->
                Workspace.Workspace_id.equal tile.workspace workspace.id
                && String.equal tile.kind (Waveforms.kind Session)))
          in
          if not has_session
          then
            session.host
            <- { session.host with
                 notice =
                   "Session missing: Apply preset: Waveforms, then Layout: Fit tiles to \
                    window (Unzoom if needed); custom layout retained"
               };
          session.waveform_visible <- false;
          session.waveform_generation <- session.waveform_generation + 1;
          reconcile_waveform_workspaces session;
          let%bind () = save_waveform_preferences session in
          refresh_waveforms session
        | `Closed ->
          session.host
          <- { session.host with
               notice = "Waveforms workspace is closed; reopen it from the palette"
             };
          return ()
        | _ ->
          session.host
          <- { session.host with
               notice =
                 "Waveforms workspace creation was not acknowledged for the captured \
                  registry; reopen explicitly"
             };
          return ()))
  | Error error, _, _ ->
    session.host <- { session.host with notice = Error.to_string_hum error };
    return ()
  | _ ->
    session.host <- { session.host with notice = "Workspace registry is not ready" };
    return ()
;;

(* One explorer/Timing inspector input step. The key handler and the contextual
   palette actions share it, so both reach exactly the same routing. *)
let inspection_step_for_tile session tile view action ~diagram_navigation =
  let operation =
    let width, height =
      Option.value_map session.last_dimensions ~default:(80, 24) ~f:(fun dimensions ->
        if Option.is_none (Host.timing_pane session.host tile)
        then Host_view.inspection_viewport dimensions
        else (
          let _, _, layout = Host_view.tile_layout session.host dimensions in
          List.find layout ~f:(fun (candidate, _) ->
            Workspace.Tile_id.equal candidate.id tile.id)
          |> Option.value_map ~default:(80, 24) ~f:(fun (_, geometry) ->
            let _, _, _, width, height =
              Host_view.body_geometry
                session.host
                tile
                ~width:geometry.width
                ~height:geometry.height
            in
            width, height)))
    in
    let inspection, operation =
      match Host.timing_pane session.host tile with
      | None -> Inspection_view.input ~width ~height view action
       | Some pane ->
         let local = Host.local session.host tile.id in
         let previous = view.selected in
         let view, scroll, operation =
          Timing_workspace.input
            ~presentation:(Host.policy session.host tile)
            ~pane
            ~scroll:local.scroll
            ~width
            ~height
            view
            action
        in
         let view =
           Option.value_map session.asic ~default:view ~f:(Inspection_view.reconcile view)
         in
         let changed = not (Option.equal String.equal previous view.selected) in
         let view =
           if changed
           then Option.value_map session.asic ~default:view ~f:(Timing_workspace.attach_selected view)
           else view
         in
         let view =
           if changed && Option.is_none operation
              && session.host.timing_preload && session.host.timing_preload_details > 0
           then (
             let view = Timing_workspace.want_selected_detail view in
             activate_timing_demand ~automatic:true session tile view;
             view)
           else view
         in
        let operation =
          match action, operation with
          | Inspection_view.Back, _ when not diagram_navigation ->
            session.timing_demand <- None;
            operation
          | _, Some (Asic.Operation.Inspect_detail _ | Inspect_analysis_detail _) ->
            (* Enter is an explicit retry, including after a failed finite demand. *)
            activate_timing_demand session tile view;
            None
          | _ -> operation
        in
        session.host <- Host.set_local session.host tile.id { local with scroll };
        Some view, operation
    in
    let local = Host.local session.host tile.id in
    let inspection_generation =
      Option.value_map inspection ~default:local.inspection_generation ~f:(fun v ->
        v.generation)
    in
    session.host <- Host.set_inspection session.host tile.id inspection;
    if diagram_navigation then (
      let kind =
        if Option.exists inspection ~f:(fun view -> view.timing_diagram)
        then "timing-detail"
        else "timing-paths"
      in
      Option.iter
        (List.find (Host.tiles session.host) ~f:(fun candidate ->
           String.equal candidate.kind kind
           && Workspace.Workspace_id.equal candidate.workspace tile.workspace))
        ~f:(fun candidate ->
          session.host <- { session.host with focus = Some candidate.id }));
    drive_timing_demand session;
    if Option.is_none (Host.timing_pane session.host tile)
    then
      session.host
      <- Host.set_local
           session.host
           tile.id
           { (Host.local session.host tile.id) with inspection_generation };
    Option.bind operation ~f:(fun operation ->
      Option.map inspection ~f:(fun view ->
        operation, (tile.id, Inspection_view.capture view operation)))
  in
  Option.value_map
    operation
    ~default:Bonsai_term.Effect.Ignore
    ~f:(fun (operation, inspection_request) ->
      Bonsai_term.Effect.of_deferred_thunk (fun () ->
        asic_request ~inspection_request session operation))
;;

let inspection_step session tile view action =
  let diagram_navigation =
    not view.Inspection_view.editing
    && Option.is_some (Host.timing_pane session.host tile)
    && (match action with
        | Inspection_view.Diagram -> true
        | Back -> view.timing_diagram
        | _ -> false)
  in
  let diagram_target =
    if diagram_navigation
    then
      List.find (Host.tiles session.host) ~f:(fun candidate ->
        String.equal candidate.kind "timing-detail"
        && Workspace.Workspace_id.equal candidate.workspace tile.workspace
        && Option.is_some (Host.timing_pane session.host candidate))
    else Some tile
  in
  match diagram_target with
  | None when not view.timing_diagram ->
    session.host
    <- { session.host with notice = "Show the timing · selected path pane to open a diagram" };
    Bonsai_term.Effect.Ignore
  | target ->
    inspection_step_for_tile session (Option.value target ~default:tile) view action ~diagram_navigation
;;

(* Explicit navigation may instantiate the new builtin, never reset an existing layout.
   Capture client/project/session across that acknowledgement before touching local state. *)
(** Wrappers must retain their live validator when lowering to a preparation action.
    Tile-local selection and provider capabilities can change without a registry edit. *)
let resource_tile ?(kind = "resources") session ~current =
  let tile_kind = if String.equal kind "testing" then "simulation-catalog" else kind in
  let client = session.client in
  let instance = session.hello.instance_id in
  let project = Option.map (current_project session) ~f:(fun p -> p.Project.id) in
  match Host.focused session.host with
  | Some tile when String.equal tile.kind tile_kind -> return (Some tile)
  | Some tile when String.equal tile_kind "resources" && String.equal tile.kind "resource-detail" ->
    return (Host.resource_owner session.host tile)
  | _ ->
    (match session.host.registry, Host.active session.host with
     | Some initial, Some active ->
       let valid () =
         phys_equal client session.client
         && current ()
         && V1.Daemon_instance_id.equal instance session.hello.instance_id
         && Option.equal
              Project_id.equal
              project
              (Option.map (current_project session) ~f:(fun p -> p.Project.id))
         && Option.exists session.host.registry ~f:(fun s ->
           Workspace.Session_id.equal initial.session_id s.session_id)
         && Option.exists (Host.active session.host) ~f:(fun w ->
           Workspace.Workspace_id.equal w.id active.id)
       in
       let existing registry =
          if String.equal kind "testing" && Option.is_some (Host.active_testing_catalog session.host)
          then Some active
          else
            Host.open_preset_in_window registry ~window:active.window ~preset:kind
        in
        let window = Option.some_if (not (String.equal kind "testing")) active.window in
        if Option.is_none (existing initial) && Host.has_closed_preset ?window initial ~preset:kind
        then (
          session.host
          <- { session.host with
               notice = String.capitalize kind ^ " workspace is closed; reopen it from the palette"
             };
          return None)
         else (
           let%bind () =
             if Option.is_some (existing initial)
             then return ()
             else
               mutate_workspace
                 session
                 (Instantiate_template
                    { window = active.window
                    ; template =
                        (Silver_workspaces.Presets.builtins kind
                         |> Or_error.ok_exn)
                          .template
                    })
           in
           if not (valid ())
           then return None
           else (
             match Option.bind session.host.registry ~f:existing with
             | None -> return None
             | Some workspace ->
               let tile =
                 Option.bind session.host.registry ~f:(fun registry ->
                   List.find registry.tiles ~f:(fun tile ->
                     Workspace.Workspace_id.equal tile.workspace workspace.id
                     && String.equal tile.kind tile_kind
                     && (not tile.hidden)
                     && Option.value_map
                          workspace.zoomed_tile
                          ~default:true
                          ~f:(Workspace.Tile_id.equal tile.id)))
               in
               Option.iter tile ~f:(fun tile ->
                 if not (String.equal kind "testing" && Workspace.Workspace_id.equal active.id workspace.id)
                 then activate_workspace session workspace.id;
                 session.host <- { session.host with focus = Some tile.id });
               if Option.is_none tile
               then
                 session.host
                 <- { session.host with
                      notice =
                        String.capitalize kind
                        ^ " tile hidden/zoomed out; restore it explicitly from the palette"
                    };
               return tile))
     | _ -> return None)
;;

let resource_request session tile operation =
  let local = Host.local session.host tile.Workspace.Tile.id in
  let identity = local.identity in
  let view = local.resources in
  let generation = view.generation in
  let resources =
    Resources_view.admit view ~generation ~request_floor:(session.asic_request_id + 1)
  in
  session.host <- Host.set_local session.host tile.id { local with resources };
  let binding =
    Option.bind session.host.registry ~f:(fun s ->
      Result.ok (Workspace.resolve_tile s tile.id))
  in
  asic_request session (Resources operation) ~fresh_receipt:(fun response ->
    let local = Host.local session.host tile.id in
    let binding_current =
      Option.is_some view.explicit
      || Option.equal
           Workspace.View_reference.equal
           binding
           (Option.bind session.host.registry ~f:(fun s ->
              Result.ok (Workspace.resolve_tile s tile.id)))
    in
    if phys_equal identity local.identity
       && binding_current
       && Option.equal Asic_resources.Target.equal view.target local.resources.target
    then
      session.host
      <- Host.set_local
           session.host
           tile.id
           { local with
             resources =
               Resources_view.receipt
                 ~floor:(session.asic_request_id + 1)
                 local.resources
                 ~generation
                 (Result.map response ~f:(fun _ -> ()))
           })
;;

let resource_input session tile input =
  reconcile_synthesis session;
  match Host.route_resource_input session.host tile ~asic:session.asic input with
  | None ->
    session.host <- { session.host with notice = "Add a resources tile in this workspace first" };
    return ()
  | Some (host, owner, operation) ->
    session.host <- host;
    Option.value_map operation ~default:(return ()) ~f:(resource_request session owner)
;;

let workload_request session tile operation =
  let local = Host.local session.host tile.Workspace.Tile.id in
  let identity = local.identity in
  let generation = local.workloads.generation in
  let workloads =
    Workloads_view.admit
      local.workloads
      ~generation
      ~request_floor:(session.asic_request_id + 1)
  in
  session.host <- Host.set_local session.host tile.id { local with workloads };
  asic_request session (Workloads operation) ~fresh_receipt:(fun response ->
    let local = Host.local session.host tile.id in
    if phys_equal identity local.identity
    then
      session.host
      <- Host.set_local
           session.host
           tile.id
           { local with
             workloads =
               Workloads_view.receipt
                 local.workloads
                 ~generation
                 ~floor:(session.asic_request_id + 1)
                 (Result.map response ~f:(fun _ -> ()))
           })
;;

let workload_input session tile input =
  let workspace = Workspace.Workspace_id.to_string tile.Workspace.Tile.workspace in
  session.navigation_touched
  <- List.dedup_and_sort ~compare:String.compare (workspace :: session.navigation_touched);
  reconcile_synthesis session;
  let local = Host.local session.host tile.Workspace.Tile.id in
  let workloads, operation =
    Workloads_view.input local.workloads ~asic:session.asic ~filter:local.filter input
  in
  session.host <- Host.set_local session.host tile.id { local with workloads };
  Option.value_map operation ~default:(return ()) ~f:(workload_request session tile)
;;

let import_workload session ~current result digest =
  let%bind tile = resource_tile ~kind:"workloads" session ~current in
  match tile with
  | None -> return ()
  | Some tile ->
    let workspace = Workspace.Workspace_id.to_string tile.Workspace.Tile.workspace in
    session.navigation_touched
    <- List.dedup_and_sort
         ~compare:String.compare
         (workspace :: session.navigation_touched);
    let local = Host.local session.host tile.id in
    let workloads, operation =
      Workloads_view.inspect local.workloads result digest ~refresh:false
    in
    session.host <- Host.set_local session.host tile.id { local with workloads };
    Option.value_map operation ~default:(return ()) ~f:(workload_request session tile)
;;

let request_quit session ~exit =
  let host, should_exit = Host.begin_quit session.host in
  session.host <- host;
  if should_exit then exit () else Bonsai_term.Effect.Ignore
;;

let quit_input session input ~exit =
  let host, should_exit = Host.quit_input session.host input in
  session.host <- host;
  if should_exit then exit () else Bonsai_term.Effect.Ignore
;;

let open_target_workspace session ~preset ~contains ~on_open =
  match session.host.registry, Host.active session.host with
  | Some before, Some active ->
    let window = active.window in
    let current_client = session.client in
    let navigation_revision = session.navigation_revision in
    let in_window registry =
      List.find (Workspace.open_workspaces registry) ~f:(fun workspace ->
        Workspace.Window_id.equal window workspace.window && contains registry workspace)
    in
    (match in_window before with
     | Some workspace -> activate_workspace session workspace.id; on_open (); return ()
     | None ->
       let current () =
         phys_equal current_client session.client
         && navigation_revision = session.navigation_revision
         && Option.exists session.host.registry ~f:(fun registry ->
           Workspace.Session_id.equal before.session_id registry.session_id)
       in
       let mutation : Workspace.Mutation.t =
         match List.find before.workspaces ~f:(fun workspace ->
           workspace.closed && Workspace.Window_id.equal workspace.window window
           && contains before workspace) with
         | Some closed -> Reopen_workspace closed.id
         | None ->
           Instantiate_template
             { window; template = (Presets.builtins preset |> Or_error.ok_exn).template }
       in
       mutate_workspace ~current session mutation ~on_snapshot:(fun registry ->
         if current () then
           Option.iter (in_window registry) ~f:(fun workspace ->
             activate_workspace session workspace.id;
             on_open ())))
  | _ -> return ()
;;

let fpga_workspace_contains registry workspace =
  List.exists registry.Workspace.Snapshot.tiles ~f:(fun tile ->
    Workspace.Workspace_id.equal tile.workspace workspace.Workspace.Arrangement.id
    && not tile.hidden
    && Fpga_ui.is_pane tile.kind)
;;

let apply_primary_fpga_plan session (captured : Host.capture) ~current (mutation, existing) ~on_open =
  let navigation_revision = session.navigation_revision in
  mutate_workspace session ~expected_revision:captured.revision ~current mutation
    ~on_snapshot:(fun snapshot ->
      if navigation_revision = session.navigation_revision
         && Workspace.Session_id.equal captured.session snapshot.session_id
         && snapshot.revision > captured.revision
      then (
        let destination =
          match existing with
          | Some _ -> existing
          | None ->
            let previous = Workspace.workspace snapshot captured.workspace in
            List.hd (Presets.Primary_fpga_overview.in_window snapshot previous.window)
            |> Option.map ~f:(fun w -> w.id)
        in
        Option.iter destination ~f:(fun id ->
          if Option.exists session.host.registry ~f:(fun current ->
               Workspace.is_workspace_open current id)
          then (
            activate_workspace session id;
            on_open ()))))
;;

let open_primary_fpga_overview ?(primary_only = false) session captured ~kind ~current ~on_open =
  let module Primary = Presets.Primary_fpga_overview in
  match session.host.registry, Host.active session.host with
  | Some registry, Some active when current () ->
    let tabs = Primary.in_window registry active.window in
    let open_tab (w : Workspace.Arrangement.t) =
      activate_workspace session w.id;
      on_open ();
      return ()
    in
    let plan () =
      if fpga_layout_editable session && Option.is_some (fpga_target session.fpga)
      then Option.bind session.host.registry ~f:(fun registry ->
        Primary.explicit ~retire_stock_tabs:false registry ~window:active.window ~kind
          ~personalized:(fpga_workspace_personalized session registry))
      else None
    in
    let perform ((mutation, _) as selected) =
      apply_primary_fpga_plan session captured selected ~on_open
        ~current:(fun () -> current ()
          && Option.exists (plan ()) ~f:(fun (next, _) ->
            Workspace.Mutation.equal mutation next))
    in
    let plan = plan () in
    let first_in_order =
      List.find registry.workspaces ~f:(fun w ->
        Workspace.Window_id.equal w.window active.window)
    in
    (match plan, first_in_order, tabs with
     | _, Some primary, _
       when primary.closed && String.equal primary.name "Overview"
            && Primary.fpga_preset_id primary.preset ->
       apply_primary_fpga_plan session captured ~current
         (Reopen_workspace primary.id, Some primary.id) ~on_open
     | Some ((Workspace.Mutation.Upgrade_fpga_overview _, _) as plan), _, _ -> perform plan
     | _, _, primary :: _ when Primary.fpga_preset_id primary.preset -> open_tab primary
     | _ ->
       let alternative =
         if primary_only then None else List.find tabs ~f:(fpga_workspace_contains registry)
       in
       (match alternative, plan with
        | Some workspace, _ -> open_tab workspace
        | None, Some plan -> perform plan
        | None, None ->
          session.host <- { session.host with
            notice = "No primary FPGA Overview is open; reopen it or restore an FPGA preset on the intended tab" };
          return ()))
  | _ -> return ()
;;

let fpga_palette session captured ?(commands = []) argument =
  session.host <- { session.host with palette = Some
    { capture = captured; commands; query = ""; index = 0; viewport = `Follow 0; argument } }
;;

let fpga_text session captured rows =
  fpga_palette session captured (Some (Fpga_text (List.map rows ~f:Artifact_view.safe)))
;;

let fpga_set_selection session key f =
  let fpga = session.fpga in
  fpga.saved <- Fpga_ui.update { fpga.saved with target = Some key } key f;
  fpga.touched <- true;
  fpga.read_after <- Time_ns.epoch
;;

let fpga_command_reason session action =
  if not (fpga_service session) then Some "The local daemon does not support FPGA jobs"
  else if List.exists session.fpga.submissions ~f:(Fpga_action.equal action)
  then Some "This FPGA request is already being submitted"
  else None
;;

let fpga_launch_label (action : Fpga_action.t) =
  Fpga_ui.target_title (action.kind, action.id)
  ^ " · " ^ Fpga_ui.endpoint_title action.stage
  ^ " · " ^ Option.value action.profile ~default:"default"
;;

let fpga_action catalog ((kind, id) : Fpga_ui.target) ~stage ~profile ~resume : Fpga_action.t =
  { kind; id; stage; catalog_digest = catalog.Fpga_catalog.digest
  ; profile = Option.some_if (Fpga_catalog.supports_profiles catalog) profile
  ; resume }
;;

let rec execute_host ?(validate = fun () -> Ok ()) session captured action ~exit =
  let open Bonsai_term in
  let captured_client = session.client in
  let captured_project = Option.map (current_project session) ~f:(fun p -> p.id) in
  let async ?(on_rejected = ignore) f =
    Effect.of_deferred_thunk (fun () ->
      if Host.current session.host captured
         && phys_equal captured_client session.client
         && Option.equal
              Project_id.equal
              captured_project
              (Option.map (current_project session) ~f:(fun p -> p.id))
         && Result.is_ok (validate ())
      then f ()
      else (
        on_rejected ();
        session.host
        <- { session.host with
             notice =
               Option.value
                 (Result.error (validate ()))
                 ~default:"Command target changed before dispatch; reopen palette"
           };
        return ()))
  in
  let workspace_lifecycle ~intent_current mutation ~on_snapshot =
    let instance = session.hello.instance_id in
    let navigation_revision = session.navigation_revision in
    let current () =
      V1.Daemon_instance_id.equal instance session.hello.instance_id
      && phys_equal captured_client session.client
      && Option.equal Project_id.equal captured_project
           (Option.map (current_project session) ~f:(fun p -> p.id))
      && Host.current session.host captured
      && Result.is_ok (validate ())
      && intent_current ()
    in
    async (fun () ->
      match session.host.registry with
      | None -> return ()
      | Some before ->
         mutate_workspace
           ~expected_revision:captured.revision
           ~current
           session
           mutation
           ~on_snapshot:(fun snapshot ->
             if navigation_revision = session.navigation_revision
                && Workspace.Session_id.equal captured.session snapshot.session_id
                && snapshot.revision > captured.revision
             then on_snapshot ~before snapshot))
  in
  let focus_workspace_fallback ~before snapshot notice =
    (* [receive] has already selected the surviving workspace. Do not override
       navigation the user performed while the RPC was in flight. *)
    let window = Host.workspace_window before captured.workspace in
    Option.iter (Host.fallback_workspace snapshot window) ~f:(fun fallback ->
      if Option.equal Workspace.Workspace_id.equal session.host.active (Some fallback)
      then (
        activate_workspace session fallback;
        session.host <- { session.host with notice }))
  in
  let launch_fresh ~current ~target ~view (intent : Asic.Fresh.Intent.t) =
    if (not (current ()))
       || Option.is_some session.host.stage_preparation
       || not (Planned_run.fresh_launchable session.host.planned_run intent)
    then (
      session.host
      <- { session.host with
           notice = "Fresh input intent changed or launch unresolved; stage again"
         };
      return ())
    else if view
            && (not intent.elaboration_only)
            && Option.is_some session.view_on_allocation
    then (
      session.host
      <- { session.host with notice = "Another launch-and-view is awaiting allocation" };
      return ())
    else (
      let key = submission_key "fresh-run" in
      if view && not intent.elaboration_only
      then
        Option.iter target ~f:(fun target ->
          session.view_on_allocation <- Some (key, target));
      if not intent.elaboration_only
      then
        Option.iter target ~f:(fun target ->
          session.host
          <- Host.start_fresh_launch_view session.host
               { target; key; chip_target = intent.selection.chip_target });
      asic_request session (Launch_fresh { key; intent_id = intent.id }))
  in
  let stage_fresh
    ~remember
    ~expected_plan_identity
    ~current
    ~selection
    ~elaboration_only
    ~quick
    ~view
    =
    let generation = session.host.stage_generation + 1 in
    let target = Host.launch_target session.host in
    session.host
    <- { session.host with
         stage_generation = generation
       ; planned_preparation = false
       ; stage_preparation = Some "Staging fresh source inputs; no processes"
       };
    let instance = session.hello.instance_id in
    let current () =
      current ()
      && Planned_run.current_selection session.host.planned_run selection
      && generation = session.host.stage_generation
      && phys_equal captured_client session.client
      && V1.Daemon_instance_id.equal instance session.hello.instance_id
      && Option.equal
           Project_id.equal
           captured_project
           (Option.map (current_project session) ~f:(fun p -> p.id))
    in
    fun () ->
      let staged = ref None in
      let%bind () =
        if not (current ())
        then return ()
        else
          asic_request
            ~fresh_receipt:(function
              | Ok s -> staged := s.Asic.Snapshot.fresh_intent
              | Error _ -> ())
            session
            (Stage_fresh { selection; elaboration_only; expected_plan_identity })
      in
      let%bind () = if current () then asic_request session Get else return () in
      if not (current ())
      then (
        if generation = session.host.stage_generation
        then session.host <- { session.host with stage_preparation = None;
          notice = "Fresh input request superseded: selection or context changed" };
        return ())
      else (
        session.host <- { session.host with stage_preparation = None };
        match !staged with
        | Some intent when Planned_run.fresh_launchable session.host.planned_run intent ->
          session.host
          <- { session.host with
               notice = "Fresh input intent staged; launch runs Elaboration first"
             };
          let%bind () =
            if quick then launch_fresh ~current ~target ~view intent else return ()
          in
          if remember && current () then save_preferences session selection else return ()
        | _ ->
          session.host
          <- { session.host with
               stage_preparation =
                 Some
                   ("Fresh intent unavailable or superseded; stage again: "
                    ^ (Planned_run.model session.host.planned_run).message)
             };
          return ())
  in
  if (not (Host.current session.host captured)) || Result.is_error (validate ())
  then (
    session.host
    <- { session.host with
         notice =
           Option.value
             (Result.error (validate ()))
             ~default:"Command target changed; reopen palette"
       };
    Effect.Ignore)
  else (
    (* A command that needs the workbench hands it input focus before running,
       even if it opens another Silver surface instead of changing workspace. *)
    if terminal_visible session && not (Host.is_terminal_action action)
    then hide_terminal session;
    match action with
    | Host.Toggle_terminal number ->
      Option.iter session.last_dimensions ~f:(fun dimensions ->
        terminal_action session ~dimensions (`Toggle number));
      Effect.Ignore
    | Close_terminal ->
      hide_terminal session;
      Effect.Ignore
    | Restart_terminal ->
      Option.iter session.last_dimensions ~f:(fun dimensions ->
        terminal_action session ~dimensions `Restart);
      Effect.Ignore
    | Set_terminal_placement placement ->
      Option.iter session.last_dimensions ~f:(fun dimensions ->
        terminal_action session ~dimensions (`Placement placement));
      Effect.Ignore
    | Host.Editor_prompt project ->
      Editor_workspace.cancel session.editor;
      session.host
      <- { session.host with
           notice = ""
         ; palette = Some
             { capture = captured; commands = []; query = ""; index = 0
             ; viewport = `Follow 0; argument = Some (Editor_file project) }
         };
      Effect.Ignore
    | Editor_open location ->
      Editor_workspace.open_location session.editor ~revision:session.navigation_revision location;
      Effect.Ignore
    | Browse_files (project, directory) ->
      (match editor_project session with
       | Some local
         when Project_id.equal local.id project
              && Browser.local_directory ~root:local.root directory ->
         session.browser <- None;
         Editor_workspace.open_directory session.editor ~revision:session.navigation_revision directory
       | _ ->
         session.host <- { session.host with notice = "Local project directory is unavailable" });
      Effect.Ignore
    | Module_jump offer ->
      let jump = Jump.capture offer in
      let token = ref () in
      session.editor.intent <- token;
      let navigation_revision = session.navigation_revision in
      async (fun () ->
        let%map response = Jump.resolve jump in
        if Jump.Response.matches response jump
           && phys_equal token session.editor.intent
           && phys_equal captured_client session.client
           && navigation_revision = session.navigation_revision
           && Host.current session.host captured
           && Option.is_none session.host.palette
           && Option.is_none session.host.menu
           && Option.is_none session.browser
           && Option.is_none session.share_wizard
        then (
          match Jump.Response.resolution response with
          | Direct location ->
            session.editor.pending <- Some (token, navigation_revision, Location location)
          | Unavailable reason -> session.host <- { session.host with notice = reason }
          | Ambiguous candidates ->
            let commands = List.mapi candidates ~f:(fun i (candidate : Jump.Candidate.t) ->
              Host.command ("editor.candidate." ^ Int.to_string i)
                (Artifact_view.safe candidate.label)
                (Artifact_view.safe candidate.location.relative_path)
                (Editor_open candidate.location))
            in
            session.host
            <- { session.host with
                 notice = "Choose a source location"
               ; palette = Some
                   { capture = captured; commands; query = ""; index = 0
                   ; viewport = `Follow 0; argument = None }
               }))
    | Host.Launch_elaboration_bundle selection ->
      let validate () =
        Result.bind (validate ()) ~f:(fun () ->
          Terminal_presentation.Stage_launch_commands.validate_elaboration
            ~asic:session.asic
            ~remembered:session.remembered_selection
            selection)
      in
      (match validate () with
       | Error notice ->
         session.host <- { session.host with notice };
         Effect.Ignore
       | Ok () -> execute_host ~validate session captured Host.Quick_prepare_project ~exit)
    | Host.Quick_launch_selected (item, run, selection) ->
      let module Commands = Terminal_presentation.Stage_launch_commands in
      let validate () =
        Result.bind (validate ()) ~f:(fun () ->
          Result.bind (Commands.validate_selected session.host ~asic:session.asic ~item ~run)
            ~f:(fun () -> Result.bind
              (Commands.fresh_selection ~asic:session.asic ~remembered:session.remembered_selection item)
              ~f:(fun s -> if Asic.Selection.equal s selection then Ok ()
                else Error "Checklist launch inputs changed; select the stage again")))
      in
      (match validate () with
       | Error notice ->
         session.host <- { session.host with notice };
         Effect.Ignore
       | Ok () ->
         let elaboration_only = match item with Elaboration_preparation -> true | _ -> false in
         async (stage_fresh ~remember:false ~expected_plan_identity:None ~selection ~elaboration_only
           ~current:(fun () -> Host.current session.host captured && Result.is_ok (validate ()))
           ~quick:true ~view:(not elaboration_only && session.host.quick_launch_view)))
    | Host.Simulation (tile, operation) ->
      (match operation with
       | Observe id ->
         session.host
         <- Host.set_simulation
              session.host
              tile
              (Simulation_view.select (Host.simulation session.host tile) id);
         (match Host.simulation_tile session.host tile with
          | Some tile_info when Host_view.simulation_cursor_pane tile_info.kind ->
            let local = Host.local session.host tile in
            session.host <- Host.set_local session.host tile { local with follow = true }
          | _ -> ())
       | _ -> ());
      async (fun () -> simulation_request session tile operation)
    | Simulation_case (tile, case_id) ->
      let view = Host.simulation session.host tile in
      session.host
      <- (match Host.simulation_tile session.host tile with
          | Some tile_info when Testing_workspace.is_pane tile_info.kind ->
            Host.update_testing session.host tile (fun state ->
              Testing_workspace.select_case state case_id)
          | _ ->
            Host.set_simulation session.host tile { view with case_id = Some case_id });
      Effect.Ignore
    | Simulation_logs tile ->
      let view = Host.simulation session.host tile in
      session.host
      <- Host.set_simulation session.host tile { view with logs = not view.logs };
      Effect.Ignore
     | Testing_accept tile ->
      session.host
      <- Host.update_testing session.host tile (fun state ->
           Testing_workspace.update_catalog state Simulation_catalog.accept);
       Effect.Ignore
     | Testing_browse_suites ->
       let intent = ref () in
       let revision = session.navigation_revision in
       let client = session.client in
       let project = Option.map (current_project session) ~f:(fun p -> p.id) in
       let still_browsing () =
         phys_equal client session.client
         && phys_equal intent session.resource_navigation_intent
         && Option.equal Project_id.equal project
              (Option.map (current_project session) ~f:(fun p -> p.id))
         && Option.is_none session.host.palette
         && Option.is_none session.host.menu
       in
       session.resource_navigation_intent <- intent;
       async (fun () ->
         let%bind tile =
           resource_tile ~kind:"testing" session ~current:(fun () ->
             still_browsing () && revision = session.navigation_revision)
         in
         match tile, Host.capture session.host with
         | Some tile, Some target when still_browsing () ->
           let revision = session.navigation_revision in
           let%map () =
             if Option.is_none (Host.simulation session.host tile.id).snapshot
             then refresh_simulation session
             else return ()
           in
           if still_browsing ()
              && revision = session.navigation_revision
              && Host.current session.host target
           then session.host <- Host.open_testing_suite_picker session.host tile
         | _ -> return ())
     | Testing_select_suite (tile, identity, suite_id) ->
       let catalog = Testing_workspace.catalog (Host.testing_state session.host tile) in
       if phys_equal identity (Host.simulation_identity session.host tile)
          && List.exists (Simulation_catalog.suites catalog) ~f:(fun s ->
            String.equal s.id suite_id)
       then session.host <- Host.select_testing_suite session.host tile suite_id
       else
         session.host
         <- { session.host with
              notice = "Suite no longer available; reopen the Testing suite chooser"
            };
       Effect.Ignore
     | Testing_launch_unavailable reason ->
       session.host <- { session.host with notice = reason };
       Effect.Ignore
     | Quick_launch_catalog tile ->
       let focused_catalog () =
         Option.exists (Host.focused session.host) ~f:(fun catalog ->
           Workspace.Tile_id.equal catalog.id tile
           && String.equal catalog.kind "simulation-catalog")
       in
       (if not (focused_catalog ())
        then (
          session.host <- { session.host with notice = "Testing catalog changed; run again" };
          Effect.Ignore)
        else
          (match Host.testing_launch_action session.host tile with
           | Testing_launch (_, launch) ->
             let instance = session.hello.instance_id in
             async (fun () ->
               let validation =
                 let open Or_error.Let_syntax in
                 let%bind () =
                   if focused_catalog ()
                   then Host.validate_testing_launch session.host tile launch
                   else Or_error.error_string "Testing catalog changed; run again"
                 in
                 if V1.Daemon_instance_id.equal instance session.hello.instance_id
                    && Option.exists (current_project session) ~f:(fun project ->
                      String.equal launch.scope (Project_id.to_string project.id))
                 then Ok ()
                 else Or_error.error_string "Testing project or daemon changed; run again"
               in
               match validation with
               | Error error ->
                 session.host <- { session.host with notice = Error.to_string_hum error };
                 return ()
               | Ok () ->
                 let { Host.selection; digest; _ } = launch.inputs in
                 simulation_request
                   session
                   tile
                   (Launch
                      { submission_key = submission_key "simulation"
                      ; discovery_digest = digest
                      ; selection
                      }))
           | Testing_launch_unavailable reason ->
             session.host <- { session.host with notice = reason };
             Effect.Ignore
           | _ -> assert false))
     | Testing_launch (tile, launch) ->
      (match Host.validate_testing_launch session.host tile launch with
       | Error error ->
         session.host <- { session.host with notice = Error.to_string_hum error }
       | Ok () ->
         let { Host.suite; selection; digest } = launch.inputs in
         let form = Simulation_view.Form.create ~selection suite in
         session.host
         <- { session.host with
              palette =
                Some
                  { capture = captured
                  ; commands = []
                  ; query = Simulation_view.Form.query form
                  ; index = 0
                  ; viewport = `Follow 0
                  ; argument =
                      Some
                        (Simulation_selection
                           (tile, digest, submission_key "simulation", form))
                  }
            });
      Effect.Ignore
    | Simulation_form (tile, digest, suite, key) ->
      let form = Simulation_view.Form.create suite in
      session.host
      <- { session.host with
           palette =
             Some
               { capture = captured
               ; commands = []
               ; query = Simulation_view.Form.query form
               ; index = 0
               ; viewport = `Follow 0
               ; argument = Some (Simulation_selection (tile, digest, key, form))
               }
         };
      Effect.Ignore
    | Simulation_edit (tile, digest, key, form) ->
      session.host
      <- { session.host with
           notice = ""
         ; palette =
             Some
               { capture = captured
               ; commands = []
               ; query = Simulation_view.Form.query form
               ; index = 0
               ; viewport = `Follow 0
               ; argument = Some (Simulation_selection (tile, digest, key, form))
               }
         };
      Effect.Ignore
    | Simulation_waveform artifact -> async (fun () -> open_waveform session artifact)
    | Simulation_waveform_workspace artifact ->
      async (fun () -> open_waveform_workspace session artifact)
    | Waveform_control (control, artifact) ->
      (match waveform_context session with
       | Some (view, set) when Simulation.Artifact.equal view.artifact artifact ->
         (match control with
          | "values-inline" | "values-stacked" ->
            session.waveform_value_layout
            <- (if String.equal control "values-inline" then Inline else Stacked);
            session.waveform_display_revision <- session.waveform_display_revision + 1;
            (match Or_error.try_with (fun () -> fst (preference_context session)) with
             | Ok key -> session.waveform_display_loaded <- Some key
             | Error _ -> ());
            don't_wait_for (save_waveform_display_preferences session)
          | "back" ->
            session.waveform_visible <- false;
            session.waveform_generation <- session.waveform_generation + 1
          | "refresh" ->
            if session.waveform_visible
            then (
              session.waveform_history
              <- Waveform_view.remember view :: session.waveform_history
                 |> Fn.flip List.take 8;
              session.waveform <- None;
              don't_wait_for (open_waveform session artifact))
            else
              Option.iter (active_waveform_runtime session) ~f:(fun (workspace, rt) ->
                rt.epoch <- ref ();
                rt.loading <- false;
                rt.metadata_busy <- false;
                 rt.log_busy <- false;
                 rt.view <- Waveform_view.remember rt.view;
                 rt.prepared <- None;
                rt.restore_navigation <- true;
                rt.metadata_loaded <- false;
                rt.logs.fetch <- Not_requested;
                refresh_waveform_runtime session workspace rt)
          | _ ->
            let key =
              match control with
              | "toggle" -> Waveform_view.Enter
              | "in" -> Char '+'
              | "out" -> Char '-'
              | "fit" -> Char 'f'
              | "default" -> Char 'd'
              | "first" -> Char 'g'
              | "last" -> Char 'G'
              | _ -> Char 'i'
            in
            set (Waveform_view.input view key))
       | _ ->
         session.host
         <- { session.host with notice = "Waveform pin changed; reopen palette" });
      Effect.Ignore
    | Simulation_export (artifact, open_viewer) ->
      let tile = Option.map (Host.focused session.host) ~f:(fun t -> t.id) in
      let identity = Option.map tile ~f:(Host.simulation_identity session.host) in
      let owner_current () =
        Option.value_map tile ~default:false ~f:(fun id ->
          Option.equal
            phys_equal
            identity
            (Some (Host.simulation_identity session.host id))
          && Option.equal
               String.equal
               (Host.simulation session.host id).attempt
               (Some artifact.attempt_id))
      in
      let notice ?(context = true) message =
        let message =
          Artifact_view.safe
            (if context
             then sprintf "Simulation %s / %s: %s" artifact.attempt_id artifact.id message
             else message)
        in
        if owner_current ()
        then (
          session.host <- { session.host with notice = message };
          Option.iter tile ~f:(fun id ->
            let view = Host.simulation session.host id in
            session.host
            <- Host.set_simulation session.host id { view with notice = Some message }))
      in
      async (fun () ->
        if session.artifact_export_busy
        then (
          notice "Another artifact export is in progress";
          return ())
        else (
          session.artifact_export_busy <- true;
          Monitor.protect
            ~finally:(fun () ->
              session.artifact_export_busy <- false;
              return ())
            (fun () ->
              match current_project session with
              | None -> return ()
              | Some project ->
                let instance_id = session.hello.instance_id in
                let client = session.client in
                let current () =
                  owner_current ()
                  && phys_equal client session.client
                  && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
                  && Option.value_map
                       (current_project session)
                       ~default:false
                       ~f:(fun p -> Project_id.equal p.id project.id)
                in
                let viewer =
                  if open_viewer then session.artifact_binary_viewer else None
                in
                if open_viewer && Option.is_none viewer
                then (
                  notice
                    "Configure --simulation-viewer /absolute/viewer for simulation traces";
                  return ())
                else (
                  notice
                    "Exporting simulation bytes (<=64 MiB); verifying identity and SHA256";
                  let%map result =
                    Simulation_export.run
                      ~artifact
                      ~current
                      ~viewer
                      ~fetch:(fun ~offset ~limit ->
                        let%map r =
                          request session.diagnostics_file (fun () ->
                            Http.Client.simulation
                              client
                              { instance_id
                              ; project = project.id
                              ; operation =
                                  Read_artifact_bytes
                                    { attempt_id = artifact.attempt_id
                                    ; artifact_id = artifact.id
                                    ; sha256 = Option.value artifact.sha256 ~default:""
                                    ; offset
                                    ; limit
                                    }
                              })
                        in
                        match r with
                        | Error e -> Or_error.error_string e
                        | Ok s ->
                          Or_error.of_option
                            s.byte_page
                            ~error:(Error.of_string "Missing simulation byte page"))
                      ~launch:Artifact_export.launch_viewer
                  in
                  match result with
                  | Ok path ->
                    append_diagnostic
                      session.diagnostics_file
                      (sprintf "Verified simulation export: %S" path);
                    Export_clipboard.completed
                      session.export_clipboard
                      result
                      ~notice:(notice ~context:false)
                  | Error e -> notice ("Simulation export: " ^ Error.to_string_hum e)))))
    | Host.Registry mutation -> async (fun () -> mutate_workspace session mutation)
    | Orient_resources orientation ->
      async (fun () ->
        match session.host.registry, Host.active session.host with
        | Some snapshot, Some ({ preset = Some "resources"; _ } as workspace) ->
          session.host <- Host.invalidate_layout_intent session.host;
          let intent = session.host.layout_intent in
          let rec apply captured = function
            | _ when (not (phys_equal session.host.layout_intent intent))
                     || not (Host.current session.host captured) -> return ()
            | [] ->
              session.host <- Host.set_resource_orientation session.host workspace.id orientation;
              save_presentation_preferences session
            | mutation :: rest ->
              let next = ref None in
              let%bind () =
                mutate_workspace session mutation ~on_snapshot:(fun snapshot ->
                  if Workspace.Session_id.equal snapshot.session_id captured.session
                  then next := Some { captured with revision = snapshot.revision })
              in
              Option.value_map !next ~default:(return ()) ~f:(fun captured -> apply captured rest)
          in
          apply captured (Host.resource_pair_repairs snapshot workspace)
        | _ -> return ())
    | Restore_default_layout (workspace, definition) ->
      let host, ticket = Host.begin_restore session.host captured in
      let instance_id = session.hello.instance_id in
      session.host <- host;
      async (fun () ->
        if V1.Daemon_instance_id.equal instance_id session.hello.instance_id
        then restore_default_layout session captured ticket workspace definition
        else return ())
     | Restore_default_layout_unavailable -> Effect.Ignore
     | Restore_fpga_overview ->
       async (fun () ->
         let current () =
           Host.current session.host captured && phys_equal captured_client session.client
           && fpga_only session
         in
         let kind = Option.value_map (fpga_target session.fpga) ~default:Presets.Image
           ~f:(fun target -> fpga_layout_kind target.kind) in
         let restore = ref None in
         let%bind () =
           open_primary_fpga_overview ~primary_only:true session captured ~kind ~current
             ~on_open:(fun () -> restore := Host.capture session.host)
         in
         match !restore, session.host.registry, Host.active session.host with
         | Some capture, Some registry, Some workspace
           when Host.current session.host capture
                && Presets.Primary_fpga_overview.fpga_preset_id workspace.preset
                && (match Presets.Primary_fpga_overview.in_window registry workspace.window with
                    | first :: _ -> Workspace.Workspace_id.equal first.id workspace.id
                    | [] -> false) ->
           let host, ticket = Host.begin_restore session.host capture in
           session.host <- host;
           let definition = Presets.find (Presets.fpga_preset kind) |> Option.value_exn in
           restore_default_layout session capture ticket workspace.id definition
         | _ -> return ())
     | Request_workspace_deletion ->
       session.host <- Host.open_workspace_deletion session.host captured;
       Effect.Ignore
     | Request_workspace_rename ->
       session.host <- Host.open_workspace_rename session.host captured;
       Effect.Ignore
     | Submit_workspace_rename (name, rename) ->
       workspace_lifecycle
         ~intent_current:(fun () -> Host.workspace_rename_current session.host captured rename)
         (Workspace.Mutation.Rename_workspace { workspace = captured.workspace; name })
             ~on_snapshot:(fun ~before:_ snapshot ->
           if List.exists snapshot.workspaces ~f:(fun w ->
                Workspace.Workspace_id.equal w.id captured.workspace && String.equal w.name name)
           then
             session.host
             <- { session.host with notice = "Renamed workspace: " ^ Artifact_view.safe name })
    | Confirm_workspace_deletion deletion ->
      workspace_lifecycle
        ~intent_current:(fun () -> Host.workspace_deletion_current session.host captured deletion)
        (Workspace.Mutation.Delete_workspace captured.workspace)
        ~on_snapshot:(fun ~before snapshot ->
          if not (List.exists snapshot.workspaces ~f:(fun w ->
                    Workspace.Workspace_id.equal w.id captured.workspace))
          then focus_workspace_fallback ~before snapshot
                 ("Deleted workspace: " ^ Artifact_view.safe deletion.name))
     | Close_workspace id ->
      let intent = session.host.layout_intent in
      workspace_lifecycle
        ~intent_current:(fun () ->
          Workspace.Workspace_id.equal id captured.workspace
          && phys_equal session.host.layout_intent intent)
        (Workspace.Mutation.Close_workspace id)
        ~on_snapshot:(fun ~before snapshot ->
          Option.iter
            (List.find snapshot.workspaces ~f:(fun w ->
               Workspace.Workspace_id.equal w.id id && w.closed))
            ~f:(fun w ->
               focus_workspace_fallback ~before snapshot
                 ("Closed workspace: " ^ Artifact_view.safe w.name)))
      | Apply_fpga_workspace_defaults ->
        (match fpga_workspace_defaults session with
        | None ->
          session.host <- { session.host with notice = "FPGA workspace defaults require an untouched stock layout" };
          Effect.Ignore
         | Some ((mutation, _) as plan) ->
            async (fun () ->
              apply_primary_fpga_plan session captured plan
                ~current:(fun () ->
                  Host.current session.host captured && Result.is_ok (validate ())
                  && Option.exists (fpga_workspace_defaults session) ~f:(fun (next, _) ->
                    Workspace.Mutation.equal mutation next))
                ~on_open:(fun () -> don't_wait_for (refresh_fpga session))))
     | Reopen_workspace id ->
      let intent = session.host.layout_intent in
      workspace_lifecycle
        ~intent_current:(fun () -> phys_equal session.host.layout_intent intent)
        (Workspace.Mutation.Reopen_workspace id)
        ~on_snapshot:(fun ~before:_ snapshot ->
          if Workspace.is_workspace_open snapshot id
             && Option.exists session.host.registry ~f:(fun current ->
                  Workspace.is_workspace_open current id)
           then activate_workspace session id)
    | Switch id ->
      activate_workspace session id;
      Effect.Ignore
    | Browse_workspace id ->
      activate_workspace ~browse:true session id;
      Effect.Ignore
    | Create_blank_workspace ->
      async (fun () ->
        match session.host.registry, Host.active session.host with
        | Some registry, Some active when Host.current session.host captured ->
          mutate_workspace
            session
            (Host.blank_workspace_mutation registry ~window:active.window)
            ~on_snapshot:(fun snapshot ->
              Option.iter
                (Host.created_workspace ~before:registry ~after:snapshot)
                ~f:(activate_workspace session))
        | _ -> return ())
     | Create_testing_workspace ->
       async (fun () ->
         match session.host.registry, Host.active session.host with
         | Some registry, _ when Host.has_closed_preset registry ~preset:"testing" ->
           session.host
           <- { session.host with notice = "Testing workspace is closed; reopen it from the palette" };
           return ()
        | Some registry, Some active
          when not
                 (List.exists registry.tiles ~f:(fun tile ->
                    Testing_workspace.is_pane tile.kind)) ->
          let%bind () =
            mutate_workspace
              session
              (Instantiate_template
                 { window = active.window
                 ; template =
                     (Silver_workspaces.Presets.builtins "testing"
                      |> Or_error.ok_exn)
                       .template
                 })
          in
          (match session.host.registry with
           | Some current
             when Workspace.Session_id.equal current.session_id registry.session_id ->
             (match
                 List.find (Workspace.open_workspaces current) ~f:(fun w ->
                  Option.equal String.equal w.preset (Some "testing")
                  && not
                       (List.exists registry.workspaces ~f:(fun old ->
                          Workspace.Workspace_id.equal old.id w.id)))
              with
              | None -> return ()
              | Some workspace ->
                activate_workspace session workspace.id;
                return ())
           | _ -> return ())
        | _ -> return ())
    | Apply_default_layout ->
      async (fun () ->
        match session.host.registry with
        | None -> return ()
        | Some registry ->
          add_default_tiles
            session
            registry
            (Workspace.workspace registry captured.workspace))
    | Build -> async (fun () -> submit session `Build)
    | Test -> async (fun () -> submit session `Test)
    | Cancel id ->
      async (fun () ->
        let requested_instance = session.hello.instance_id in
        let%map result =
          request session.diagnostics_file (fun () ->
            Http.Client.cancel_job
              session.client
              { instance_id = requested_instance; job = id })
        in
        if V1.Daemon_instance_id.equal requested_instance session.hello.instance_id
        then (
          match result with
          | Error message -> session.host <- { session.host with notice = message }
          | Ok payload ->
            session.snapshot <- State.add_job_if_absent session.snapshot payload.job))
     | Refresh_integration -> async (fun () -> refresh_integration session)
     | Open_fpga requested ->
       async (fun () ->
         match fpga_root session with
         | None -> return ()
         | Some root ->
           let%bind () = load_fpga_layout session in
           let%bind catalog = In_thread.run (fun () -> Fpga_catalog.load ~root) in
           if not (Host.current session.host captured && phys_equal captured_client session.client)
           then return ()
           else (
             let fpga = session.fpga in
             fpga.catalog <- catalog;
             let target =
               match requested, catalog with
               | Some key, Ok (Some catalog) -> List.find (Fpga_ui.targets catalog) ~f:(fun t ->
                   Fpga_ui.equal_target key (Fpga_ui.key t))
               | None, _ -> fpga_target fpga
               | _ -> None
             in
             if Option.is_some requested && Option.is_none target
             then (
               session.host <- { session.host with notice = "FPGA target is no longer declared" };
               return ())
             else
               let kind = Option.value_map target ~default:Presets.Image
                 ~f:(fun target -> fpga_layout_kind target.kind) in
                let on_open () =
                   Option.iter requested ~f:(fun key ->
                     fpga.saved <- { fpga.saved with target = Some key };
                     fpga.touched <- true);
                   fpga.read_after <- Time_ns.epoch;
                   session.browser <- None;
                   Option.iter (List.find (Host.tiles session.host) ~f:(fun tile ->
                     String.equal tile.kind "fpga-target")) ~f:(fun tile ->
                       session.host <- { session.host with focus = Some tile.id });
                    don't_wait_for (refresh_fpga session)
                in
                if fpga_only session
                then open_primary_fpga_overview session captured ~kind
                       ~current:(fun () ->
                         Host.current session.host captured
                         && phys_equal captured_client session.client
                         && fpga_only session)
                       ~on_open
                else open_target_workspace session ~preset:(Presets.fpga_preset kind)
                       ~contains:fpga_workspace_contains ~on_open))
     | Open_asic_context ->
       async (fun () ->
         open_target_workspace session ~preset:"overview"
           ~contains:(fun _ workspace -> Option.equal String.equal workspace.preset (Some "overview"))
           ~on_open:(fun () ->
             session.browser <- None;
             session.host <- Host.open_chip_picker session.host))
     | Fpga_profile (key, profile) ->
       if Option.equal Fpga_ui.equal_target (Some key) (Option.map (fpga_target session.fpga) ~f:Fpga_ui.key)
       then fpga_set_selection session key (fun selected -> { selected with profile });
       Effect.Ignore
     | Fpga_through (key, through) ->
       if Option.equal Fpga_ui.equal_target (Some key) (Option.map (fpga_target session.fpga) ~f:Fpga_ui.key)
       then fpga_set_selection session key (fun selected -> { selected with through });
       Effect.Ignore
     | Review_fpga action ->
       let title = "Confirm FPGA launch · " ^ fpga_launch_label action in
       let description =
         Option.value_map action.resume ~default:"fresh run · no checkpoint"
           ~f:(fun parent -> "continue from " ^ parent ^ " · new run directory")
       in
       fpga_palette session captured None ~commands:
         [ Host.command ?unavailable:(fpga_command_reason session action)
             "fpga.launch-confirm" title description (Launch_fpga action) ];
       Effect.Ignore
     | Fpga_input (pane, input) ->
       let menu commands = fpga_palette session captured ~commands None in
       let text = fpga_text session captured in
       let fpga = session.fpga in
       let scroll f =
         Option.iter (Host.focused session.host) ~f:(fun tile ->
           if Option.equal Fpga_ui.equal_pane (Some pane) (Fpga_ui.pane tile.kind)
           then (
             let local = Host.local session.host tile.id in
             session.host <- Host.set_local session.host tile.id
               { local with scroll = Int.clamp_exn (f local.scroll) ~min:0 ~max:65_536 }))
       in
       let picker () =
         let targets =
           Option.value_map (Result.ok fpga.catalog |> Option.join) ~default:[] ~f:Fpga_ui.targets
         in
         let targets = List.map targets ~f:(fun target ->
           Host.command
             ("fpga.target." ^ Fpga_action.Kind.name target.kind ^ "." ^ target.id)
             ("Select " ^ Fpga_ui.target_title (Fpga_ui.key target)) target.part
             (Open_fpga (Some (Fpga_ui.key target)))) in
         let asic =
           if fpga_only session then []
           else [ Host.command "fpga.select-asic" "Select ASIC chip…"
                    "ASIC Overview and launch context" Open_asic_context ]
         in
         if List.is_empty (targets @ asic) then text [ "No FPGA targets are available." ]
         else menu (targets @ asic)
       in
       (match pane, input, fpga.catalog, fpga_target fpga with
        | _, Pick_target, _, _ | Target, Open, _, _ -> picker (); Effect.Ignore
        | _, _, Ok (Some catalog), Some target ->
          let key = Fpga_ui.key target in
          let selected = Fpga_ui.selection fpga.saved key in
          let runs = Option.value (Result.ok (fpga_runs fpga key)) ~default:[] in
          let run = Fpga_ui.inspected runs selected in
          let set f = fpga_set_selection session key f in
          let pin (run : V1.Fpga_run.snapshot) =
            set (fun selected -> { selected with pinned = Some run.directory; stage = None; artifact = None })
          in
          let with_run f = Option.iter run ~f in
          let effect f = f (); Effect.Ignore in
          (match pane, input with
           | _, Pick_profile ->
             menu (List.map catalog.profiles ~f:(fun profile ->
               Host.command ("fpga.profile." ^ profile.id) ("Profile: " ^ profile.label)
                 profile.id (Fpga_profile (key, profile.id))));
             Effect.Ignore
           | _, Pick_through ->
             menu (List.map (Fpga_ui.endpoints catalog target.kind) ~f:(fun stage ->
               Host.command ("fpga.through." ^ Fpga_action.Stage.name stage)
                 ("Through: " ^ Fpga_ui.endpoint_title stage) "set launch endpoint"
                 (Fpga_through (key, stage))));
             Effect.Ignore
           | _, Review_launch ->
             (match Fpga_ui.profile catalog selected with
              | None -> effect (fun () -> text [ "Saved profile is no longer declared. Choose a profile first." ])
              | Some _ when not (List.mem (Fpga_ui.endpoints catalog target.kind) selected.through
                                   ~equal:Fpga_action.Stage.equal) ->
                effect (fun () -> text [ "Saved endpoint is no longer declared. Choose a through-stage first." ])
              | Some _ ->
                execute_host session captured
                  (Review_fpga (fpga_action catalog key ~stage:selected.through
                     ~profile:selected.profile ~resume:None)) ~exit)
           | Runs, Move delta ->
             effect (fun () ->
               Option.iter (Fpga_ui.move runs
                 ~key:(fun r -> r.V1.Fpga_run.directory)
                 ~current:(Option.map run ~f:(fun r -> r.directory)) delta) ~f:pin)
           | Runs, Follow ->
             effect (fun () -> set (fun s -> { s with pinned = None; stage = None; artifact = None }))
           | Runs, Pin -> effect (fun () -> with_run pin)
           | Runs, Set_baseline ->
             effect (fun () -> with_run (fun run ->
               if Option.equal String.equal selected.baseline (Some run.directory)
               then set (fun s -> { s with baseline = None })
               else if run.validated then set (fun s -> { s with baseline = Some run.directory })
               else text [ "An FPGA baseline requires a validated completed run." ]))
           | _, Compare ->
             effect (fun () ->
               let baseline = Option.bind selected.baseline ~f:(fun directory ->
                 List.find runs ~f:(fun r -> String.equal r.directory directory)) in
               match baseline, run with
               | Some baseline, Some candidate when not (String.equal baseline.directory candidate.directory) ->
                 (match Fpga_run.compare ~baseline ~candidate with
                  | Ok comparison -> text (Fpga_ui.comparison comparison)
                  | Error error -> text [ error ])
               | _ -> text [ "Mark a baseline with b in FPGA runs, then select a different run." ])
           | _, Continue ->
             effect (fun () ->
               match run with
               | None -> text [ "Select a completed image run with a checkpoint." ]
               | Some run ->
                 let commands =
                   if not (Fpga_catalog.supports_profiles catalog) then []
                   else List.filter_map (Fpga_ui.checkpoint_endpoints run) ~f:(fun stage ->
                     let action = fpga_action catalog key ~stage ~profile:run.profile
                       ~resume:(Some run.directory) in
                     let has_checkpoint = Option.exists (Fpga_run.checkpoint action run.action)
                       ~f:(List.mem run.artifacts ~equal:String.equal) in
                     Option.some_if
                       (has_checkpoint
                        && List.mem (Fpga_ui.endpoints catalog target.kind) stage ~equal:Fpga_action.Stage.equal)
                       (Host.command ("fpga.continue." ^ Fpga_action.Stage.name stage)
                          ("Continue checkpoint through " ^ Fpga_ui.endpoint_title stage)
                          (Fpga_ui.run_label run) (Review_fpga action)))
                 in
                 if List.is_empty commands then text [ "No usable checkpoint for a later endpoint." ]
                 else menu commands)
           | Stages, Move delta ->
             effect (fun () -> with_run (fun run ->
               Option.iter (Fpga_ui.move run.stages ~key:Fpga_ui.stage_key
                 ~current:(Option.map (Fpga_ui.selected_stage selected run) ~f:Fpga_ui.stage_key)
                 delta) ~f:(fun row -> set (fun s -> { s with stage = Some (Fpga_ui.stage_key row) }))))
           | Stages, Open ->
             effect (fun () -> with_run (fun run ->
               let stage = Option.value_map (Fpga_ui.selected_stage selected run)
                 ~default:[] ~f:(fun row ->
                   [ row.stage.label ^ " · " ^ (if row.requested then Fpga_ui.progress row.status else "Not requested")
                   ; Option.value_map row.duration_ms ~default:"Duration unavailable"
                       ~f:(fun ms -> sprintf "Stage duration: %.3fs" (ms /. 1000.))
                   ; "Launch endpoint containing stage: " ^ Fpga_ui.endpoint_title row.stage.through
                   ; "" ]) in
               text (stage @ Fpga_ui.details run)))
           | Runs, Open ->
             Option.value_map run ~default:Effect.Ignore ~f:(fun run ->
               execute_host session captured (Fpga_details run.directory) ~exit)
           | Artifacts, Move delta ->
             effect (fun () -> with_run (fun run ->
               Option.iter (Fpga_ui.move run.artifacts ~key:Fn.id
                 ~current:(Fpga_ui.selected_artifact selected run) delta) ~f:(fun artifact ->
                   set (fun s -> { s with artifact = Some artifact }))))
           | Artifacts, Open | Log, Open ->
             Option.value_map run ~default:Effect.Ignore ~f:(fun run ->
               let artifact = Fpga_ui.selected_artifact selected run in
               if Fpga_ui.equal_pane pane Artifacts && Option.is_none artifact
               then Effect.Ignore
               else execute_host session captured (Fpga_preview (run.directory,
                 if Fpga_ui.equal_pane pane Log then None else artifact)) ~exit)
           | Log, Follow -> effect (fun () -> scroll (fun _ -> 0))
           | Log, (Move n | Scroll n) -> effect (fun () -> scroll (fun old -> old - n))
            | (Clocks | Timing | Resources), (Move n | Scroll n) ->
             effect (fun () -> scroll (fun old -> old + n))
           | Target, Details ->
             effect (fun () -> text (
               [ Fpga_ui.target_title key; "Part: " ^ target.part; "Top: " ^ target.top
               ; "Sources: " ^ target.directory
               ]
               @ List.map (Option.to_list target.board) ~f:(fun id -> "Board: " ^ id)
               @ List.map target.constraints ~f:(fun path -> "Constraint: " ^ path)
               @ List.map target.uses ~f:(fun ip -> "Uses IP: " ^ ip)))
           | _, Details -> effect (fun () -> with_run (fun run -> text (Fpga_ui.details run)))
           | _ -> Effect.Ignore)
        | _ -> text [ "No FPGA target is selected." ]; Effect.Ignore)
     | Launch_fpga action ->
       (match fpga_root session, session.opened with
        | Some _, Some opened when Option.is_none (fpga_command_reason session action) ->
           let instance_id = session.hello.instance_id in
           let browser = session.browser in
           let fpga = session.fpga in
          let message text =
            session.host <- { session.host with notice = Artifact_view.safe text };
            (match browser, session.browser with
             | Some before, Some current when phys_equal before.lifetime current.lifetime ->
               session.browser <- Some { current with message = Artifact_view.safe text }
             | _ -> ())
          in
          let label = Fpga_action.label action in
           async (fun () ->
             match fpga_command_reason session action with
             | Some reason -> message reason; return ()
             | None ->
               fpga.submissions <- action :: fpga.submissions;
               message ("Submitting FPGA " ^ label ^ "…");
               let%map response = request session.diagnostics_file (fun () ->
                 Http.Client.submit_job captured_client
                   { instance_id; project = opened.project.id; action = Run_fpga action
                   ; submission_key = submission_key "fpga"
                   }) in
               fpga.submissions <- List.filter fpga.submissions ~f:(Fn.non (Fpga_action.equal action));
               if phys_equal captured_client session.client
                  && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
                  && Option.exists (current_project session) ~f:(fun p -> Project_id.equal p.id opened.project.id)
               then (
                 match response with
                 | Error reason -> message ("FPGA submission failed: " ^ reason)
                 | Ok payload ->
                   session.snapshot <- State.add_job_if_absent session.snapshot payload.job;
                   fpga.read_after <- Time_ns.epoch;
                   message ("Submitted FPGA " ^ label);
                   don't_wait_for (refresh_fpga session)))
        | _ -> Effect.Ignore)
      | (Fpga_history _ | Fpga_details _ | Fpga_preview _ | Fpga_summary _) as action ->
        let form = fpga_palette session captured in
        let text = fpga_text session captured in
        let status (run : V1.Fpga_run.snapshot) =
          match run.lifecycle with
          | Active ->
            Option.value_map (List.find (project_jobs session) ~f:(fun j -> Job_id.equal j.id run.job))
              ~default:"Active" ~f:(fun job -> Job.State.sexp_of_t job.state |> Sexp.to_string)
          | lifecycle -> Fpga_ui.lifecycle lifecycle
       in
       (match fpga_root session, action with
        | Some _, Fpga_summary rows -> text rows; Effect.Ignore
        | Some root, _ ->
          let token = ref () in
          form (Some (Starter_wait token));
          let owns_wait () =
            match session.host.palette with
            | Some { argument = Some (Starter_wait current); _ } -> phys_equal token current
            | _ -> false
          in
          async ~on_rejected:(fun () ->
             if owns_wait () then session.host <- { session.host with palette = None })
             (fun () ->
               let active_jobs = List.filter_map (project_jobs session) ~f:(fun job ->
                 Option.some_if (not (Job.is_terminal job)) job.id) in
               let%map result = In_thread.run (fun () ->
                 let open Result.Let_syntax in
                 match action with
                 | Fpga_history target ->
                   let%map runs = Fpga_run.snapshots ~active_jobs ~root ~target () in `Runs runs
                 | Fpga_details directory ->
                   let%map run = Fpga_run.snapshot ~active_jobs ~root ~directory () in
                   `Details run
                 | Fpga_preview (directory, artifact) ->
                   let name = Option.value_map artifact ~default:Fpga_run.log_name ~f:(fun path ->
                     Filename.concat Fpga_run.output_name path) in
                   let rows =
                     match Fpga_run.preview ~root ~directory ~artifact with
                     | Error reason -> [ reason ]
                     | Ok (contents, truncated) ->
                       String.split_lines contents
                       @ if truncated then [ ""; "Preview capped at 64 KiB; full file retained." ] else []
                   in
                   Ok (`Text (Filename.concat directory name :: "" :: rows))
                | _ -> assert false)
              in
              if owns_wait () && Host.current session.host captured
                 && phys_equal captured_client session.client
              then (
                match result with
                | Error reason -> text [ reason ]
                | Ok (`Text rows) -> text rows
                 | Ok (`Runs []) -> text [ "No matching FPGA runs yet." ]
                 | Ok (`Runs runs) ->
                   form None ~commands:(List.map runs ~f:(fun run ->
                     Host.command run.directory
                       (Fpga_action.label run.action ^ " · " ^ status run
                        ^ " · " ^ run.profile ^ " · " ^ Filename.basename run.directory)
                       run.directory (Fpga_details run.directory)))
                 | Ok (`Details run) ->
                   let summary =
                     Fpga_ui.details run
                     @ List.filter_map (Fpga_ui.metrics_rows run.metrics) ~f:(fun (label, value) ->
                       Option.map value ~f:(sprintf "%s: %.6g" label))
                   in
                   let preview label path =
                     Host.command ("fpga.preview." ^ label) label run.directory
                       (Fpga_preview (run.directory, path))
                   in
                   form None ~commands:(
                     [ Host.command "fpga.summary" ("Run summary · " ^ status run) run.directory
                         (Fpga_summary summary)
                     ; preview "Read console log" None
                     ]
                     @ List.map run.artifacts ~f:(fun name ->
                       let prefix = if run.validated then "Read " else "Read partial " in
                       preview (prefix ^ Artifact_view.safe name) (Some name))
                     @ List.filter_map (project_jobs session) ~f:(fun job ->
                       Option.some_if (Job_id.equal job.id run.job && not (Job.is_terminal job))
                         (Host.command "fpga.cancel" "Cancel FPGA run" run.directory (Cancel job.id))))))
        | _ -> Effect.Ignore)
     | (Manage_project | Share_with_cobalt) as project_action ->
      (* A preference read begun during startup must not replace the inspection
         the user opened this surface from. *)
      let origin = Workspace.Workspace_id.to_string captured.workspace in
      let pin touched =
        if List.mem touched origin ~equal:String.equal then touched else origin :: touched
      in
      session.navigation_revision <- session.navigation_revision + 1;
      session.navigation_focus_touched <- pin session.navigation_focus_touched;
      session.navigation_touched <- pin session.navigation_touched;
      session.host <- Host.cancel_navigation_timing session.host origin;
      (match project_action with
       | Share_with_cobalt -> begin_share_wizard session
       | _ ->
         let build_tool = authoring_build_tool session in
         let commands = host_catalog session in
         let find id = List.find commands ~f:(fun c -> String.equal c.Host.id id) in
         let ip = find "project.new-ip" in
         let new_module =
           match build_tool with Dune -> None | Bazel -> find "project.new-module"
         in
          let libraries = library_commands session ~f:(fun label dir -> label, dir) in
          let asic = match build_tool with Dune -> session.asic | Bazel -> None in
          let catalog =
            match fpga_root session with
            | None -> Ok None
            | Some root -> Fpga_catalog.load ~root
          in
          let fpga_groups, ip_libraries, message =
            match catalog with
            | Ok None -> [], None, ""
            | Error error -> [], None, Artifact_view.safe ("Invalid FPGA catalog: " ^ error)
            | Ok (Some catalog) ->
              ( fpga_groups ~launchable:(fpga_service session) catalog
              , Some (List.map catalog.ip ~f:(fun ip -> ip.id, ip.directory))
              , "" )
          in
         let local_project =
           Option.map (editor_project session) ~f:(fun project -> project.id, project.root)
         in
         let chip_directories =
           if Option.exists asic ~f:(fun snapshot -> not (List.is_empty snapshot.chips))
           then
             Option.value_map local_project ~default:[] ~f:(fun (_, root) ->
               Browser.chip_directories ~root)
           else []
         in
         session.browser_epoch <- session.context_epoch;
         session.browser <-
           Some
              { (Browser.create
                 captured
                 (Browser.catalog ~build_tool ?ip ?new_module ~share:share_command ~libraries
                    ~can_author:(Option.is_some ip) ~fpga_groups ?ip_libraries
                    ~browse_directory:(Browser.browse_directory ~local_project)
                   ~chip_directory:(fun chip ->
                     List.Assoc.find chip_directories chip ~equal:String.equal)
                    asic)) with message };
         Effect.Ignore)
    | Browse_chip_profiles chip ->
      (match session.browser, session.opened with
       | Some browser, Some opened ->
         let selected = Browser.selected browser in
         let intent = session.owner_read in
         let instance_id = session.hello.instance_id in
         session.browser <- Some { browser with message = "Reading " ^ Artifact_view.safe chip ^ "…" };
         async (fun () ->
           let owner : Authoring.Owner.t =
             { project = opened.project.id; destination = Project_root.to_absolute_path opened.project.root; chip } in
           let%map reply = request session.diagnostics_file (fun () ->
             Http.Client.authoring captured_client
               { instance_id; operation = Describe_owner owner }) in
           match session.browser, selected with
           | Some current, Some selected when browser_current session current
              && phys_equal intent session.owner_read
             && phys_equal current.lifetime browser.lifetime ->
             session.browser <- Some (Browser.receive_owner current ~chip ~parent:selected reply)
           | _ -> ())
       | _ -> Effect.Ignore)
    | Project_entry entry ->
      if session.local_project_files && Option.is_some session.opened
      then session.project_entry <- Some entry;
      Effect.Ignore
    | Run_flow ->
      let commands = Option.value_map session.asic ~default:[] ~f:(fun s ->
        List.concat_map s.flows ~f:(fun flow -> List.map flow.profiles ~f:(fun profile ->
          Host.command ("run." ^ flow.id ^ "/" ^ profile)
            (Artifact_view.safe (flow.id ^ "/" ^ profile)) "choose endpoint"
            (Edit_run (flow.id, profile))))) in
      session.host <- { session.host with palette = Some
         { capture = captured; commands; query = ""; index = 0; viewport = `Follow 0
         ; argument = None } };
      Effect.Ignore
    | (Setup_project | Choose_ip_template | Choose_module_directory | Library_actions _
      | New_flow _ | Duplicate_profile _ | Flow_step _
      | Choose_chip_source | Choose_chip_library | Enter_chip_directory | Map_chip _
      | Toggle_chip _ | Select_created_chip _ | Name_starter _ | Preview_starter _ | Finish_starter _
      | Setup_asic | Adopt_asic _) as action ->
      let module Adoption = Silver_setup.Asic_adoption in
      (match session.local_project_files, session.opened with
       | local, Some opened when local || (match action with
           | Setup_project | Setup_asic | Adopt_asic _ -> false
           | _ -> true) ->
         let root = Project_root.to_absolute_path opened.project.root in
         let form ?(commands = []) ?(query = "") ?(notice = "") argument =
           session.host
           <- { session.host with
                notice
              ; palette =
                  Some
                     { capture = captured; commands; query; index = 0; viewport = `Follow 0
                     ; argument }
              }
         in
         let instance_id = session.hello.instance_id in
         let call operation =
           request session.diagnostics_file (fun () ->
             Http.Client.authoring captured_client { instance_id; operation })
         in
         let epoch = session.context_epoch in
         let scope_current () =
           phys_equal captured_client session.client && epoch = session.context_epoch
           && Host.current session.host captured
         in
         let owns_wait token =
           match session.host.palette with
           | Some { argument = Some (Starter_wait active); _ } -> phys_equal token active
           | _ -> false
         in
         (* Install the wait synchronously, before the deferred dispatch. Escape
            may dismiss it even before the service call starts. *)
         let wait f =
           let token = ref () in
           form (Some (Starter_wait token));
           let reject () =
             if owns_wait token then session.host <- { session.host with palette = None }
           in
           async ~on_rejected:reject (fun () ->
             if scope_current () && owns_wait token then f token
             else (reject (); return ()))
         in
         let flow_choices (heading, choices) =
           let commands = List.mapi choices ~f:(fun i (title, step) ->
             Host.command ("flow.choice." ^ Int.to_string i) (Artifact_view.safe title)
               (Artifact_view.safe heading) (Flow_step step)) in
           if List.is_empty commands then
             form (Some (Starter_result ([heading; "No supported choices advertised."], None)))
           else form None ~commands
         in
         (match action with
          | New_flow _ | Duplicate_profile None ->
            let preferred, intent = match action with
              | New_flow chip -> chip, Flow_authoring.Create
              | _ -> None, Copy None in
            let preferred = Option.first_some preferred
                (Option.map captured.chip_target ~f:(fun c -> c.chip)) in
            let chips = Option.value_map session.asic ~default:[] ~f:(fun s ->
              List.map s.chips ~f:(fun c -> c.id)) in
            flow_choices (Flow_authoring.owner_choices ~preferred ~chips intent);
            Effect.Ignore
          | Duplicate_profile (Some (chip, flow, source)) ->
            execute_host ~validate session captured
              (Flow_step (Describe (chip, Copy (Some (flow, source))))) ~exit
          | Flow_step (Describe (chip, intent)) ->
            wait (fun token ->
              let%map response = call (Describe_owner { destination = root; project = opened.project.id; chip }) in
              match session.host.palette with
              | Some { argument = Some (Starter_wait active); _ }
                when phys_equal token active && scope_current () ->
                let step = match response with
                  | Ok (Owner_described d) -> Flow_authoring.after_describe chip intent d
                  | Error msg | Ok (Failed {message = msg; _}) -> Error msg
                  | _ -> Error "Unexpected owner description" in
                (match step with
                 | Ok step -> flow_choices (Flow_authoring.choices step)
                 | Error msg -> form (Some (Starter_result (["Owner chip: " ^ chip; msg], None))))
              | _ -> ())
          | Flow_step (Name draft) -> form (Some (Starter_name (Flow_entry draft))); Effect.Ignore
          | Flow_step (Input field) ->
            form (Some (Flow_field field)) ~query:(match field with Initial _ -> "balanced" | _ -> "");
            Effect.Ignore
          | Flow_step step -> flow_choices (Flow_authoring.choices step); Effect.Ignore
          | Setup_project ->
            form None ~commands:
               [ Host.command "setup.add" "Add ASIC starter…" "preview new files" (Name_starter Asic_starter)
              ; Host.command "setup.import" "Import existing ASIC design…" "register executable by reference" Setup_asic
              ];
            Effect.Ignore
           | Choose_ip_template ->
             form None ~commands:
               [ Host.command "ip.empty" "Empty template" "minimal" (Name_starter Empty_ip)
               ; Host.command "ip.sample" "Sample behavior template" "example" (Name_starter Sample_ip)
               ];
             Effect.Ignore
          | Library_actions dir ->
             form None ~commands:(Host.library_authoring_commands ~build_tool:(authoring_build_tool session) dir);
             Effect.Ignore
           | Choose_chip_source ->
             form None ~commands:
               [ Host.command "chip.ip" "From IP library…" "wrap library" Choose_chip_library
               ; Host.command "chip.example" "From example/template…" "minimal working example"
                   (Name_starter (Chip (Example, true))) ];
             Effect.Ignore
           | Choose_chip_library ->
             form None ~commands:
               (library_commands session ~f:(fun label dir ->
                  Host.command ("chip.library." ^ label ^ ":" ^ dir)
                    (Artifact_view.safe (label ^ " · " ^ dir)) "use library" (Map_chip dir))
                @ [ Host.command "chip.directory" "Enter library directory…" "project relative" Enter_chip_directory ]);
             Effect.Ignore
           | Enter_chip_directory -> form (Some Chip_directory); Effect.Ignore
           | Map_chip dir -> form (Some (Chip_mapping dir)); Effect.Ignore
           | Choose_module_directory ->
             form (Some (Module_directory (authoring_build_tool session)));
             Effect.Ignore
           | Name_starter starter ->
             form (Some (Starter_name starter));
            Effect.Ignore
          | (Preview_starter _ | Toggle_chip _) ->
            let starter, name, old_id = match action with
              | Preview_starter (starter, name) -> starter, name, None
              | Toggle_chip (p, source, register) -> Chip (source, register), p.operation.name, Some p.preview_id
              | _ -> assert false
            in
            wait (fun token ->
              let target : Authoring.Target.t =
                { destination = root; project = Some opened.project.id
                 ; object_id =
                     (match starter with
                      | Module_in dir | Bluespec_module_in dir -> Some dir
                      | _ -> None)
                 }
              in
              let%bind () = match old_id with
                | Some preview_id -> call (Cancel { preview_id }) >>| ignore
                | None -> return ()
              in
              let%bind response = call (match starter with
                | Flow_entry draft -> Flow_authoring.request draft ~project:opened.project.id
                    ~destination:root ~name
                | Chip (source, register) -> Preview_chip { target; name; source; register }
                | _ -> Preview { recipe = Host.starter_recipe starter; name; target })
              in
              let waiting =
                scope_current () && owns_wait token
              in
              match response with
              | Ok (Previewed preview) when not waiting ->
                call (Cancel { preview_id = preview.preview_id }) >>| ignore
              | _ when not waiting -> return ()
              | Ok (Previewed preview) -> form (Some (Starter_preview (preview, starter))); return ()
              | response ->
                let notice = match response with
                  | Error message | Ok (Failed { message; _ }) -> message
                  | _ -> "Unexpected preview response"
                in
                form (Some (Starter_name starter)) ~query:name ~notice;
                return ())
          | Finish_starter (`Cancel, preview) when Option.is_some session.browser ->
            (* The preview is bound to this service/ID. Release it even if the
               user closes the window while cancellation is in flight. *)
            let origin = Option.value_exn session.browser in
            let intent = session.owner_read in
            Effect.of_deferred_thunk (fun () ->
              let%map reply = call (Cancel { preview_id = preview.preview_id }) in
              match session.browser, reply with
              | Some current, (Error message | Ok (Failed { message; _ }))
                when scope_current () && phys_equal current.lifetime origin.lifetime
                     && phys_equal intent session.owner_read ->
                session.browser <- Some { current with message = Artifact_view.safe message }
              | _ -> ())
          | Finish_starter (decision, preview) ->
            wait (fun token ->
              let preview_id = preview.preview_id in
              let%map response =
                call (match decision with `Apply -> Apply { preview_id } | `Cancel -> Cancel { preview_id })
              in
              let rows = match response with
                | Ok (Applied { created_files; registration }) ->
                  let recipe = preview.operation.recipe in
                  let asic = String.equal recipe Authoring.add_to_project_recipe in
                  let for_module = String.equal recipe Authoring.module_recipe in
                  let flow = List.mem [Authoring.new_flow_recipe; Authoring.duplicate_profile_recipe]
                      recipe ~equal:String.equal in
                  if asic && scope_current () then session.adopted_root <- Some root;
                  [ (if asic then "ASIC starter added."
                     else if flow then (if List.is_empty created_files then "Manual registration required."
                                        else "Source created. Build the owner before running.")
                     else if String.equal recipe Authoring.chip_recipe then "Chip target created."
                     else if for_module then "Module created."
                     else "IP library created.")
                  ; "Created files:"
                  ]
                  @ created_files
                  @ (match registration with
                     | Not_requested when String.equal recipe Authoring.chip_recipe ->
                       [ "Catalog registration declined; build the target directly." ]
                     | Not_requested -> []
                     | Registered path when String.equal recipe Authoring.chip_recipe ->
                       [ "Registered: " ^ path
                       ; "Build the chip executable for launch. Discover ASIC flows refreshes the picker." ]
                     | Registered path -> [ "Registered: " ^ path ]
                     | Skipped { path; reason } ->
                        [ (if for_module then
                             match authoring_build_tool session with
                             | Dune -> "Manual Dune edit: "
                             | Bazel -> "Manual Bazel edit: "
                           else "Skipped registration: ") ^ path
                       ; reason ]
                       @ Option.value_map preview.registration ~default:[] ~f:(fun edit ->
                         String.split_lines edit.snippet))
                  @ (if asic then [ "Build the starter executable, then reopen to discover flows." ] else [])
                | Ok Cancelled -> [ "Preview cancelled. No files created." ]
                | Ok (Failed f) ->
                  [ Sexp.to_string (Authoring.Failure.sexp_of_kind f.kind) ^ ": " ^ f.message ]
                  @ List.map f.created_files ~f:(fun path -> "Already created: " ^ path)
                | Error message -> [ message ]
                | _ -> [ "Unexpected authoring response" ]
              in
              match session.host.palette with
              | Some { argument = Some (Starter_wait active); _ }
                when phys_equal token active && scope_current () ->
                let selectable = match response with
                  | Ok (Applied { registration = Registered _; _ })
                    when String.equal preview.operation.recipe Authoring.chip_recipe ->
                    Some preview.operation.name
                  | _ -> None
                in
                form (Some (Starter_result (rows, selectable)))
              | _ -> ())
          | Select_created_chip name ->
            let origin = session.browser in
            wait (fun token ->
              (* Discovery retains the active chip. Only a second explicit selection
                 changes it, using the variant actually advertised by the catalog. *)
              let current () = phys_equal captured_client session.client &&
                V1.Daemon_instance_id.equal instance_id session.hello.instance_id &&
                Option.exists (current_project session) ~f:(fun p -> Project_id.equal p.id opened.project.id) &&
                (* Discover can populate the previously unknown default chip. The
                   result dialog's token, workspace and project still bind this choice. *)
                Option.exists (Host.capture session.host) ~f:(fun now ->
                  Workspace.Session_id.equal captured.session now.session &&
                  Workspace.Workspace_id.equal captured.workspace now.workspace &&
                  captured.revision = now.revision) &&
                (match session.host.palette with
                 | Some { argument = Some (Starter_wait active); _ } -> phys_equal token active
                 | _ -> false)
              in
              let may_select () =
                current () && Option.for_all origin ~f:(browser_current session)
              in
              let rec select remaining =
                if not (may_select ()) then return ()
                else if remaining > 0 && Option.exists session.asic ~f:(fun s ->
                  List.exists s.operations ~f:(fun op ->
                    String.equal op.kind "discover" && Plain_rpc.active op))
                then (
                  let%bind () = Clock.after (Time_float.Span.of_ms 100.) in
                  if not (may_select ()) then return () else
                    let%bind () = asic_request session Get in
                    select (remaining - 1))
                else match Option.bind session.asic ~f:(fun s ->
                  List.find s.chips ~f:(fun chip -> String.equal chip.id name)) with
                | Some chip ->
                  let target : Asic.Chip_target.t = { chip = name; variant = chip.default_variant } in
                  asic_request session (Select_chip target) ~fresh_receipt:(fun response ->
                    if current () then (
                      let message = match response with
                        | Ok snapshot when Option.equal Asic.Chip_target.equal snapshot.chip_target (Some target) ->
                          "Selected launch target: " ^ name ^ " / " ^ target.variant
                        | Ok _ -> "Launch target was not selected: " ^ name
                        | Error message -> message
                      in
                      form (Some (Starter_result ([message], None)))))
                | None ->
                  form (Some (Starter_result
                    ([ "Chip target is registered but not available for launch: " ^ name
                     ; "Build the target, then refresh ASIC discovery and use Select launch target." ], None)));
                  return ()
              in
              let%bind () = asic_request session Discover in
              select 300)
          | Setup_asic ->
            (match Adoption.check ~root with
             | Ok () -> form (Some Design_executable)
             | Error notice -> session.host <- { session.host with notice });
            Effect.Ignore
          | Adopt_asic executable ->
            (match Adoption.adopt ~root ~executable with
             | Error notice -> form (Some Design_executable) ~query:executable ~notice
             | Ok () ->
               session.adopted_root <- Some root;
               session.host <- { session.host with notice = adoption_complete });
            Effect.Ignore
          | _ -> assert false)
       | _ ->
         session.host
         <- { session.host with notice = "Open the project in local Silver to set up the project." };
         Effect.Ignore)
    | Generate_rtl (target, configuration) ->
      (* The captured IDs are revalidated against discovery, never replaced by the
         currently highlighted target or a first-flow fallback. *)
      let valid =
        Option.value_map (current_project session) ~default:false ~f:(fun project ->
          List.exists project.targets ~f:(fun t -> Target_id.equal t.id target)
          && List.exists project.configurations ~f:(fun c ->
            Configuration_id.equal c.id configuration && Target_id.equal c.target target))
      in
      if valid
      then (
        session.selected_target <- Some target;
        session.selected_configuration <- Some configuration;
        async (fun () ->
          match current_project session with
          | None -> return ()
          | Some project ->
            let instance_id = session.hello.instance_id in
            let%map result =
              request session.diagnostics_file (fun () ->
                Http.Client.generate_rtl
                  session.client
                  { instance_id
                  ; project = project.id
                  ; target
                  ; configuration
                  ; submission_key = submission_key "generate-rtl"
                  })
            in
            if V1.Daemon_instance_id.equal instance_id session.hello.instance_id
            then (
              match result with
              | Error message ->
                session.host
                <- { session.host with notice = "RTL generation failed: " ^ message }
              | Ok payload ->
                session.snapshot <- State.add_job_if_absent session.snapshot payload.job;
                session.host
                <- { session.host with
                     notice = "Submitted RTL as " ^ Job_id.to_string payload.job.id
                   })))
      else (
        session.host
        <- { session.host with notice = "Captured RTL target is no longer available" };
        Effect.Ignore)
    | Inspect_artifact -> async (fun () -> inspect_artifact session)
    | Inspect_hierarchy -> async (fun () -> inspect_hierarchy session)
    | Load_hierarchy id -> async (fun () -> load_tile_hierarchy session id)
    | Hierarchy_detail id -> async (fun () -> detail_tile_hierarchy session id)
    | Discover_asic -> async (fun () -> asic_request session Discover)
    | Pick_chip_target ->
      session.host <- Host.open_chip_picker session.host;
      Effect.Ignore
    | Use_run_target (run, target) ->
      let module C = Terminal_presentation.Stage_launch_commands in
      let current () =
        let evidence = inspected_run session in
        Option.equal Run_ref.equal evidence (Some run)
        && Option.exists (C.observed_selection session.asic run) ~f:(fun s ->
          Option.equal Asic.Chip_target.equal s.chip_target (Some target))
      in
      execute_host ~validate:(fun () ->
        if current () then validate () else Error "Inspected run changed; reopen palette")
        session captured (Asic (Select_chip target)) ~exit
    | Open_workloads ->
      let intent = ref () in
      session.resource_navigation_intent <- intent;
      async (fun () ->
        let%bind tile =
          resource_tile ~kind:"workloads" session ~current:(fun () ->
            phys_equal intent session.resource_navigation_intent)
        in
        match tile with
        | None -> return ()
        | Some tile ->
          let local = Host.local session.host tile.id in
          (match local.workloads.query with
           | Some query
             when (not (Workloads_view.equal_mode local.workloads.mode Results))
                  && List.exists
                       (Workloads_view.snapshot session.asic).entries
                       ~f:(fun d ->
                         String.equal
                           d.Asic_workloads.Descriptor.key
                           (Workloads_view.key query)
                         && Option.is_some d.digest) ->
             let workloads, op =
               Workloads_view.begin_query local.workloads query ~refresh:false
             in
             session.host <- Host.set_local session.host tile.id { local with workloads };
             workload_request session tile op
           | _ -> return ()))
    | Workload_capture left ->
      session.resource_navigation_intent <- ref ();
      (match Host.focused session.host with
       | Some tile when String.equal tile.kind "workloads" ->
         let local = Host.local session.host tile.id in
         if not (Workloads_view.capture_ready local.workloads)
         then (
           session.host
           <- { session.host with
                notice = "Open the selected result's validated detail before capture"
              };
           Effect.Ignore)
         else (
           match Workloads_view.verified_bundle local.workloads with
           | Some bundle ->
             let workloads = Workloads_view.capture local.workloads ~left ~bundle in
             session.host <- Host.set_local session.host tile.id { local with workloads };
             session.host
             <- { session.host with
                  notice =
                    (if left then "Captured A" else "Captured B")
                    ^ " from verified bundle locator"
                };
             Effect.Ignore
           | None ->
             session.host
             <- { session.host with
                  palette =
                    Some
                      { capture = captured
                      ; commands = []
                      ; query = ""
                      ; index = 0
                      ; viewport = `Follow 0
                      ; argument =
                          Some
                            (Host.Workload_bundle
                               (left, Workloads_view.capture_token local.workloads))
                      }
                ; notice =
                    "Legacy inspection: enter its exact absolute verified bundle \
                     directory"
                };
             Effect.Ignore)
       | _ -> Effect.Ignore)
    | Workload_import ->
      session.resource_navigation_intent <- ref ();
      let argument, notice =
        ( Host.Workload_path
        , "Enter exact absolute retained result.json; reads evidence only" )
      in
      session.host
      <- { session.host with
           palette =
             Some
               { capture = captured
               ; commands = []
               ; query = ""
               ; index = 0
               ; viewport = `Follow 0
               ; argument = Some argument
               }
         ; notice
         };
      Effect.Ignore
    | Workload_result (result, digest) ->
      let intent = ref () in
      session.resource_navigation_intent <- intent;
      async (fun () ->
        import_workload
          session
          ~current:(fun () -> phys_equal intent session.resource_navigation_intent)
          result
          digest)
    | Workload_input input ->
      (match Host.focused session.host with
       | Some tile when String.equal tile.kind "workloads" ->
         async (fun () -> workload_input session tile input)
       | _ -> Effect.Ignore)
    | Workload_testing ->
      let intent = ref () in
      session.resource_navigation_intent <- intent;
      async (fun () ->
        let%bind tile =
          resource_tile ~kind:"testing" session ~current:(fun () ->
            phys_equal intent session.resource_navigation_intent)
        in
        match tile with
        | None -> return ()
        | Some tile ->
          session.host
          <- { session.host with
               focus = Some tile.id
             ; notice =
                  "Testing: Discover suites; select memory-workloads, then Launch \
                   selected subset form"
             };
          simulation_request session tile.id Discover)
    | Workload_reference (tile_id, artifact) ->
      let intent = ref () in
      session.resource_navigation_intent <- intent;
      let identity = Host.simulation_identity session.host tile_id in
      let client = session.client
      and instance_id = session.hello.instance_id in
      let project = current_project session in
      let current () =
        phys_equal client session.client
        && phys_equal intent session.resource_navigation_intent
        && Option.equal
             Workspace.Workspace_id.equal
             session.host.active
             (Some captured.workspace)
        && Option.exists session.host.registry ~f:(fun registry ->
          Workspace.Session_id.equal registry.session_id captured.session)
        && V1.Daemon_instance_id.equal instance_id session.hello.instance_id
        && Option.equal
             Project_id.equal
             (Option.map project ~f:(fun p -> p.Project.id))
             (Option.map (current_project session) ~f:(fun p -> p.Project.id))
        && phys_equal identity (Host.simulation_identity session.host tile_id)
        && Option.value_map
             (Host.testing session.host tile_id)
             ~default:false
             ~f:(fun (_, _, state) ->
               Option.equal
                 Simulation.Artifact.equal
                 (Testing_workspace.workload_artifact state)
                 (Some artifact))
      in
      async (fun () ->
        match project, artifact.sha256, artifact.size with
        | Some project, Some sha256, Some size when size > 0 && size <= 16384 ->
          let%bind response =
            request session.diagnostics_file (fun () ->
              Http.Client.simulation
                client
                { instance_id
                ; project = project.id
                ; operation =
                    Read_artifact_bytes
                      { attempt_id = artifact.attempt_id
                      ; artifact_id = artifact.id
                      ; sha256
                      ; offset = 0
                      ; limit = 16384
                      }
                })
          in
          if not (current ())
          then return ()
          else (
            let reference =
              Result.bind response ~f:(fun s ->
                Or_error.try_with (fun () ->
                  let page = Option.value_exn s.Simulation.Snapshot.byte_page in
                  if not
                       (String.equal page.attempt_id artifact.attempt_id
                        && String.equal page.artifact_id artifact.id
                        && String.equal page.sha256 sha256
                        && page.offset = 0
                        && page.total_size = size
                        && page.next_offset = size
                        && page.eof)
                  then failwith "Result reference page identity/span mismatch";
                  let bytes =
                    Cryptokit.transform_string (Cryptokit.Hexa.decode ()) page.bytes_hex
                  in
                  if String.length bytes <> size
                     || not
                          (String.equal
                             (Terminal_presentation.Plain_rpc.digest bytes)
                             sha256)
                  then failwith "Result reference bytes changed";
                  Workloads_view.reference bytes |> Or_error.ok_exn)
                |> Result.map_error ~f:Error.to_string_hum)
            in
            match reference with
            | Error error ->
              session.host
              <- { session.host with notice = "Workload reference: " ^ error };
              return ()
            | Ok (result, digest) -> import_workload session ~current result (Some digest))
        | _ ->
          session.host
          <- { session.host with
               notice = "Workload result reference unavailable or exceeds 16KiB"
             };
          return ())
    | Open_resources ->
      let expected_run =
        Option.bind (Host.focused session.host) ~f:(Host.tile_run session.host)
      in
      let intent = ref () in
      session.resource_navigation_intent <- intent;
      async (fun () ->
        let%bind tile =
          resource_tile session ~current:(fun () ->
            phys_equal intent session.resource_navigation_intent)
        in
        match tile with
        | None -> return ()
        | Some tile ->
          reconcile_synthesis session;
          let local = Host.local session.host tile.id in
          if Option.is_none local.resources.explicit
             && not
                  (Option.equal
                     Run_ref.equal
                     expected_run
                     (Host.tile_run session.host tile))
          then (
            session.host
            <- { session.host with
                 notice =
                   "Resources has a different run/pin; use Resources: Select execution \
                    explicitly"
               };
            return ())
          else (
            match local.resources.target with
            | None ->
              session.host
              <- { session.host with
                   notice =
                      "Resources: choose Select execution for a run, or Select workflow \
                       bundle for elaboration (Space c c)"
                 };
              return ()
            | Some target ->
              let resources, operation =
                Resources_view.begin_request
                  local.resources
                  (Load { target; refresh = false })
              in
              session.host <- Host.set_local session.host tile.id { local with resources };
              Option.value_map
                operation
                ~default:(return ())
                ~f:(resource_request session tile)))
    | Resource_target explicit ->
      let intent = ref () in
      session.resource_navigation_intent <- intent;
      async (fun () ->
        let%bind tile =
          resource_tile session ~current:(fun () ->
            phys_equal intent session.resource_navigation_intent)
        in
        match tile with
        | None -> return ()
        | Some tile ->
          let local = Host.local session.host tile.id in
          let resources =
            Resources_view.select_target local.resources explicit
            |> fun view ->
            Resources_view.reconcile
              view
              ~run:(Host.tile_run session.host tile)
              ~filter:local.filter
              session.asic
          in
          session.host <- Host.set_local session.host tile.id { local with resources };
          if List.exists (Host.tiles session.host) ~f:(fun visible ->
               Workspace.Tile_id.equal visible.id tile.id)
          then session.host <- { session.host with focus = Some tile.id };
          (match resources.target with
           | None -> return ()
           | Some target ->
             let resources, operation =
               Resources_view.begin_request resources (Load { target; refresh = false })
             in
             session.host <- Host.set_local session.host tile.id { local with resources };
             Option.value_map
               operation
               ~default:(return ())
               ~f:(resource_request session tile)))
    | Resource_import bundle ->
      session.host
      <- { session.host with
           palette =
             Some
               { capture = captured
               ; commands = []
               ; query = ""
               ; index = 0
               ; viewport = `Follow 0
               ; argument = Some (Host.Resource_path bundle)
               }
         ; notice =
             "Enter exact absolute source directory; import reads retained evidence and \
              creates no run"
         };
      Effect.Ignore
    | Resource_import_path (bundle, path) ->
      if Filename.is_relative path
      then (
        session.host
        <- { session.host with notice = "Resource import requires an absolute directory" };
        Effect.Ignore)
      else
        execute_host
          session
          captured
          (Resource_target (Some (if bundle then Bundle path else Coarse_run path)))
          ~exit
    | Resource_input input ->
      (match Host.focused session.host with
       | Some tile when Host.resource_pane tile.kind ->
         async (fun () -> resource_input session tile input)
       | _ -> Effect.Ignore)
    | Prepare_project | Quick_prepare_project ->
      let quick =
        match action with
        | Quick_prepare_project -> true
        | _ -> false
      in
      let captured_selection = session.remembered_selection in
      let selection =
        Terminal_presentation.Preparation_view.selection
          ~remembered:session.remembered_selection
          ~asic:session.asic
      in
      (match
         Terminal_presentation.Preparation_view.stage
           ~snapshot:session.host.preparation
           ~selection
             (* The ASIC preview belongs to its configured executable. Standalone
                preparation builds current source, so even identical selections do not
                establish ownership of that preview's methodology plan. *)
           ~expected_plan_identity:None
       with
       | Error notice ->
         session.host <- { session.host with notice; stage_preparation = Some notice };
         Effect.Ignore
       | Ok _ ->
         let input_validation () =
           Result.bind selection ~f:(fun selection ->
             Terminal_presentation.Stage_launch_commands.validate_elaboration
               ~asic:session.asic
               ~remembered:session.remembered_selection
               selection)
         in
         let current () =
           Host.current session.host captured
           && phys_equal captured_client session.client
           && Option.equal
                Asic.Selection.equal
                captured_selection
                session.remembered_selection
           && Result.is_ok (validate ())
           && Result.is_ok (input_validation ())
         in
         async
           (stage_fresh
              ~remember:true
              ~expected_plan_identity:None
              ~current
              ~selection:(Result.ok_or_failwith selection)
              ~elaboration_only:true
              ~quick
              ~view:false))
    | Launch_preparation _ ->
      session.host
      <- { session.host with
           notice = "Legacy preparation input plan; press r to stage a fresh workflow"
         };
      Effect.Ignore
    | Set_quick_launch_view view ->
      session.host <- { session.host with quick_launch_view = view };
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Select_preparation selection ->
      async (fun () ->
        let%map () = save_preferences session selection in
        session.host
        <- { session.host with
             notice =
               "Preparation inputs selected; r stages inputs, Quick launch builds and \
                emits (EDA-less)"
           })
    | Edit_preparation (flow, profile) ->
      let query =
        Launch_preferences.endpoint_query
          ~remembered:session.remembered_selection
          ~asic:session.asic
          ~flow
          ~profile
      in
      session.host
      <- { session.host with
           palette =
             Some
               { capture = captured
               ; commands = []
               ; query
               ; index = 0
               ; viewport = `Follow 0
               ; argument = Some (Host.Preparation_inputs (flow, profile))
               }
         ; notice = "Enter ENDPOINT [name=value ...]; captures preparation inputs only"
         };
      Effect.Ignore
     | Cancel_preparation ->
       (match Planned_run.workflow session.host.planned_run with
        | Some w when Planned_run.workflow_active w ->
          if w.cancel_requested then Effect.Ignore
          else async (fun () -> asic_request session (Cancel_workflow w.id))
       | _ ->
         (match Option.bind session.host.preparation ~f:(fun s -> s.latest) with
          | Some a when Terminal_presentation.Preparation_view.active a ->
            async (fun () -> preparation_request session (Cancel a.id))
          | _ ->
            session.host <- { session.host with notice = "No active preparation" };
            Effect.Ignore))
    | Preparation_artifact ->
      let cursor =
        Option.bind (Host.focused session.host) ~f:(fun tile ->
          (Host.local session.host tile.id).cursor)
      in
      let attempt =
        let attempts = Terminal_presentation.Preparation_view.attempts session.host.preparation in
        match cursor with
        | Some id -> List.find attempts ~f:(fun a -> String.equal a.id id)
        | None -> List.hd attempts
      in
      (match attempt with
       | Some a when Option.exists a.bundle ~f:(fun b -> not (List.is_empty b.artifacts)) ->
         let bundle = Option.value_exn a.bundle in
         let id = List.hd_exn bundle.artifacts in
         async (fun () -> open_preparation_bundle session a id)
       | None when Option.is_none cursor && Option.exists (current_generation session) ~f:(fun j ->
           not (List.is_empty j.artifacts)) ->
         let job = Option.value_exn (current_generation session) in
         session.selected_artifact <- List.hd job.artifacts;
         async (fun () -> inspect_artifact session)
       | _ ->
         session.host
         <- { session.host with notice = "No published bundle artifact for this attempt" };
         Effect.Ignore)
    | Preparation_open_bundle_artifact (attempt, id) ->
      (match List.find (Terminal_presentation.Preparation_view.attempts session.host.preparation)
               ~f:(fun a -> String.equal a.id attempt) with
       | Some a -> async (fun () -> open_preparation_bundle session a id)
       | None -> Effect.Ignore)
    | Preparation_open_artifact id ->
      session.selected_artifact <- Some id;
      async (fun () -> inspect_artifact session)
    | ( Prepare_stage _
      | Prepare_endpoint _
      | Quick_prepare_stage _
      | Quick_prepare_endpoint _
      | Launch_stage_and_view _ ) as preparation ->
      let quick =
        match preparation with
        | Quick_prepare_stage _ | Quick_prepare_endpoint _ | Launch_stage_and_view _ ->
          true
        | _ -> false
      in
      let view =
        match preparation with
        | Launch_stage_and_view _ -> true
        | _ -> session.host.quick_launch_view
      in
      let intent, run =
        match preparation with
        | Prepare_stage (stage, run) | Quick_prepare_stage (stage, run) ->
          (* The checklist may derive Timing's action from the fresh catalog. Such an
             action is not an observation-advertised capability: revalidate the fresh
             endpoint instead of requiring it in the raw observed stage. *)
          let catalog_timing =
            String.equal stage.id "timing"
            && not
                 (List.exists
                    (Terminal_presentation.Overview_tiles.observed_stages
                       ~asic:session.asic
                       ~run)
                    ~f:(fun observed ->
                      String.equal observed.id "timing" && Option.is_some observed.action))
          in
          ( (if catalog_timing
             then Stage_action.Fresh_endpoint "timing"
             else Stage_action.Physical_stage stage)
          , Some run )
        | Prepare_endpoint (endpoint, run) | Quick_prepare_endpoint (endpoint, run) ->
          Stage_action.Fresh_endpoint endpoint, Some run
        | Launch_stage_and_view (intent, run, _) -> intent, run
        | _ -> assert false
      in
      let endpoint = Stage_action.endpoint intent in
      let remembered = session.remembered_selection in
      let named_validation () =
        match preparation with
        | Launch_stage_and_view (_, _, selection) ->
           Terminal_presentation.Stage_launch_commands.validate_named_launch
            ~asic:session.asic
            ~remembered:session.remembered_selection
            ~run
            ~intent
            ~selection
        | _ ->
          Stage_action.validate_evidence ~snapshot:session.asic
            ~observed:(Option.bind run ~f:(fun run ->
              Terminal_presentation.Stage_launch_commands.observed_selection session.asic run))
      in
      let observed =
        Option.bind run ~f:(fun run ->
          Option.bind session.asic ~f:(fun snapshot ->
            List.find snapshot.runs ~f:(fun execution -> Run_ref.equal execution.run run)
            |> Option.bind ~f:(fun execution -> execution.selection)))
      in
      let generation = session.host.stage_generation + 1 in
      let instance = session.hello.instance_id in
      let message =
        "Preparing NEW run through "
        ^ endpoint
        ^ "; discovering capabilities if needed; reopen palette when ready"
      in
      session.host
      <- { session.host with
           stage_generation = generation
         ; stage_preparation = Some message
         ; notice = message
         };
      let current () =
        Host.current session.host captured
        && phys_equal captured_client session.client
        && V1.Daemon_instance_id.equal instance session.hello.instance_id
        && Option.equal
             Project_id.equal
             captured_project
             (Option.map (current_project session) ~f:(fun p -> p.id))
        && generation = session.host.stage_generation
        && Option.equal Asic.Selection.equal remembered session.remembered_selection
        && Result.is_ok (named_validation ())
        && Result.is_ok (validate ())
      in
      let fail reason =
        if generation = session.host.stage_generation
        then
          session.host
          <- { session.host with stage_preparation = Some reason; notice = reason }
      in
      async
        ~on_rejected:(fun () ->
          fail (Option.value (Result.error (named_validation ()))
                  ~default:"Stage preparation target changed; press r again"))
        (fun () ->
          let missing () =
            Option.value_map session.asic ~default:true ~f:(fun snapshot ->
              let flow =
                match
                  Option.first_some
                    (Launch_preferences.for_target session.asic remembered)
                    (if Option.is_some snapshot.chip_target then None else observed)
                with
                | Some selection -> Some selection.Asic.Selection.flow
                | None -> Option.map snapshot.catalog_default ~f:(fun pair -> pair.flow)
              in
              not
                (List.exists snapshot.flows ~f:(fun candidate ->
                   Option.equal String.equal flow (Some candidate.id)
                   && List.mem
                        candidate.fresh_stage_endpoints
                        endpoint
                        ~equal:String.equal)))
          in
          let rec discover remaining =
            if (not (current ())) || remaining = 0
            then return ()
            else if (not (missing ()))
                    && not
                         (Option.exists session.asic ~f:(fun snapshot ->
                            List.exists snapshot.operations ~f:(fun op ->
                              String.equal op.kind "discover" && Plain_rpc.active op)))
            then return ()
            else (
              let%bind () = Clock.after (Time_float.Span.of_ms 100.) in
              if not (current ())
              then return ()
              else (
                let%bind () = asic_request session Get in
                discover (remaining - 1)))
          in
          let%bind () =
            if current () && (Option.is_some (Launch_preferences.chip_target session.asic)
                || Option.is_none (Stage_action.advertised_selection intent)) && missing ()
            then (
              let%bind () = asic_request session Discover in
              discover 50)
            else return ()
          in
          if not (current ())
          then (
            fail
              (Result.error (named_validation ())
               |> Option.value
                    ~default:
                      "Stage preparation superseded or context changed; press r again");
            return ())
          else (
            match
              Stage_action.resolve_intent
                ~intent
                ~remembered
                ~observed
                ~snapshot:session.asic
            with
            | Error reason ->
              fail ("Stage preparation failed: " ^ reason ^ "; press r to retry");
              return ()
            | Ok selection ->
              (* Resolution authorizes this exact recipe only while its live action or
                 fresh endpoint remains available. Keep this in addition to the selected
                 checklist validator: tile-local cursor changes do not bump the registry. *)
              let resolved_validation () =
                 let module Stages = Terminal_presentation.Stage_launch_commands in
                 (match preparation with
                  | Launch_stage_and_view _ -> Stages.validate_named_launch
                  | _ -> Stages.validate_named)
                  ~asic:session.asic
                  ~remembered:session.remembered_selection
                  ~run
                  ~intent
                  ~selection
              in
              (* Source execution and physical chaining belong to the daemon. This
                 terminal phase captures only the authorized current input recipe. *)
              stage_fresh
                ~remember:true
                ~expected_plan_identity:None
                ~current:(fun () ->
                  Host.current session.host captured
                  && phys_equal captured_client session.client
                  && Option.equal
                       Asic.Selection.equal
                       remembered
                       session.remembered_selection
                  && Result.is_ok (validate ())
                  && Result.is_ok (resolved_validation ()))
                ~selection
                ~elaboration_only:false
                ~quick
                ~view
                ()))
    | Unavailable_launch ->
      session.host
      <- { session.host with
           notice =
             "Captured launch was unavailable; reopen palette to capture the ready \
              preview"
         };
      Effect.Ignore
     | Asic (Plan selection) ->
      async
        (stage_fresh
           ~remember:true
           ~expected_plan_identity:None
           ~current:(fun () ->
             Host.current session.host captured && Result.is_ok (validate ()))
           ~selection
           ~elaboration_only:false
            ~quick:false
            ~view:false)
     | Cancel_asic_flows { project; bulk_chip; viewed; operations } ->
       let instance = session.hello.instance_id in
       let epoch = session.context_epoch in
       async (fun () ->
         let module C = Terminal_presentation.Stage_launch_commands in
         let same_scope () =
           not session.selecting_chip
           && epoch = session.context_epoch
           && phys_equal captured_client session.client
           && V1.Daemon_instance_id.equal instance session.hello.instance_id
           && Option.exists (current_project session) ~f:(fun p -> Project_id.equal p.id project)
           && Option.for_all bulk_chip ~f:(fun chip ->
             Option.exists session.asic ~f:(fun snapshot ->
               Result.ok (C.selected_cancel_chip snapshot)
               |> Option.equal Asic.Chip_target.equal (Some chip)))
         in
         if not (same_scope ())
         then (
           session.host <- { session.host with notice = "Cancellation target changed; reopen palette" };
           return ())
         else
           (* Only captured IDs are dispatched. Never replace one that finished
              or began cancelling while the palette was open with a newer one. *)
           Deferred.List.iter operations ~how:`Sequential ~f:(fun operation ->
             let still_active =
               Option.exists session.asic ~f:(fun snapshot ->
                 let flows = C.cancellable_flows snapshot in
                 let matches (flow : C.cancellable_flow) =
                   Asic.Operation.equal operation flow.operation
                   && Option.for_all bulk_chip ~f:(fun chip ->
                     Option.equal Asic.Chip_target.equal flow.target (Some chip))
                 in
                 if viewed
                 then
                   Result.ok
                     (C.viewed_flow
                        session.host
                        ~inspected:(inspected_run session)
                        ~asic:(Some snapshot)
                        flows)
                   |> Option.exists ~f:matches
                 else List.exists flows ~f:matches)
             in
             if same_scope () && still_active
             then asic_request session operation
             else (
               if viewed
               then session.host <- { session.host with notice = "Viewed flow changed; reopen palette" };
               return ())))
     | Asic (Cancel key as operation) ->
      async (fun () ->
        if Option.value_map session.asic ~default:false ~f:(fun snapshot ->
             List.exists snapshot.operations ~f:(fun operation ->
               String.equal operation.key key && Asic_intents.cancellable operation))
        then asic_request session operation
        else (
          session.host
          <- { session.host with
               notice = "ASIC operation is no longer active and owned: " ^ key
             };
          return ()))
    | Asic (Finalize { acceptance = Some acceptance; _ } as operation) ->
      session.remembered_acceptance
      <- Sexp.to_string_mach (Asic.Acceptance.sexp_of_t acceptance);
      async (fun () -> asic_request session operation)
    | Asic operation -> async (fun () -> asic_request session operation)
    | Finalize_collect (run, execution_file) ->
      async (fun () ->
        let key = submission_key "finalize" in
        asic_request session (Finalize { key; run; execution_file; acceptance = None }))
    | Browse_artifacts run ->
      (match Host.focused session.host, session.host.registry with
       | Some tile, Some registry ->
         let scope =
           Workspace.resolve_tile registry tile.id
           |> Result.ok
           |> Option.bind ~f:(fun r -> r.run)
         in
         let local = Host.local session.host tile.id in
         let generation = local.artifact_generation + 1 in
         let view =
           Artifact_view.create
             ?scope
             ~generation
             ~viewer_configured:(Option.is_some session.artifact_viewer)
             ~binary_viewer_configured:(Option.is_some session.artifact_binary_viewer)
             run
         in
         let operation = Asic.Operation.List_artifacts run in
         let artifact_request = capture_artifact_request session tile view operation in
         session.host
         <- Host.set_local
              session.host
              tile.id
              { local with
                artifacts = Some view
              ; inspection = None
              ; artifact_generation = generation
              };
         async (fun () -> asic_request ?artifact_request session operation)
       | _ -> Effect.Ignore)
    | Browse_inspection (run, "timing", stage) ->
      async (fun () -> open_timing_workspace session ~run ~stage)
    | Browse_separate_timing run ->
      let stage, analysis =
        Terminal_presentation.Overview_tiles.timing_inspection_target
          ~asic:session.asic
          ~run
      in
      async (fun () -> open_timing_workspace ?analysis ~separate:true session ~run ~stage)
    | Browse_default_timing run ->
      let stage, analysis =
        Terminal_presentation.Overview_tiles.timing_inspection_target
          ~asic:session.asic
          ~run
      in
      async (fun () -> open_timing_workspace ?analysis session ~run ~stage)
    | Browse_analysis (run, target) ->
      async (fun () ->
        open_timing_workspace ~analysis:target session ~run ~stage:target.stage)
    | Inspect_overview_analysis id ->
      let target =
        Option.bind session.host.registry ~f:(fun registry ->
          Workspace.resolve_tile registry id
          |> Result.ok
          |> Option.bind ~f:(fun reference -> reference.run)
          |> Option.bind ~f:(fun run ->
            Terminal_presentation.Overview_tiles.timing_summary ~asic:session.asic ~run
            |> Option.bind ~f:(fun s -> s.Asic.Summary.timing_analysis)
            |> Option.map ~f:(fun a -> run, a.target)))
      in
      (match target with
       | Some (run, target) ->
         async (fun () ->
           open_timing_workspace ~analysis:target session ~run ~stage:target.stage)
       | None ->
         session.host
         <- { session.host with
              notice =
                "Timing analysis unavailable: no authoritative observation; no \
                 replacement selected"
            };
         Effect.Ignore)
    | Browse_inspection (run, domain, stage) ->
      (match Host.focused session.host, session.host.registry with
       | Some tile, Some registry ->
         let scope =
           Workspace.resolve_tile registry tile.id
           |> Result.ok
           |> Option.bind ~f:(fun r -> r.run)
         in
         let local = Host.local session.host tile.id in
         let generation = local.inspection_generation + 1 in
         let view = Inspection_view.create ?scope ~generation ~run ~domain ~stage () in
         session.host
         <- Host.set_local
              session.host
              tile.id
              { local with
                inspection = Some view
              ; inspection_generation = generation
              ; artifacts = None
              };
         let operation = Inspection_view.operation view in
         let inspection_request = tile.id, Inspection_view.capture view operation in
         async (fun () -> asic_request ~inspection_request session operation)
       | _ -> Effect.Ignore)
    | Edit_acceptance (run, execution_file) ->
      let key = submission_key "finalize-accept" in
      session.host
      <- { session.host with
           palette =
             Some
               { capture = captured
               ; commands = []
               ; query = session.remembered_acceptance
               ; index = 0
               ; viewport = `Follow 0
               ; argument = Some (Host.Acceptance (run, execution_file, key))
               }
         ; notice =
             "Explicit collateral required; Enter finalizes and accepts the captured \
              execution"
         };
      Effect.Ignore
    | Run_existing selection ->
      let current () = Host.current session.host captured && Result.is_ok (validate ())
        && Option.exists session.asic ~f:(fun s -> Launch_preferences.available selection s.flows) in
      if current () then async (stage_fresh ~remember:true ~expected_plan_identity:None
        ~current ~selection ~elaboration_only:false ~quick:true ~view:false)
      else (session.host <- { session.host with notice = "Flow selection changed; reopen Run Flow." };
            Effect.Ignore)
    | (Edit_plan (flow, profile) | Edit_run (flow, profile)) ->
      let query =
        Launch_preferences.endpoint_query
          ~remembered:session.remembered_selection
          ~asic:session.asic
          ~flow
          ~profile
      in
      session.host
      <- { session.host with
           palette =
             Some
               { capture = captured
               ; commands = []
               ; query
               ; index = 0
               ; viewport = `Follow 0
               ; argument = Some (match action with Edit_run _ -> Host.Run_endpoint (flow, profile)
                                   | _ -> Host.Plan_endpoint (flow, profile))
               }
         ; notice =
             "Enter ENDPOINT [name=value ...]; Describe flow lists capabilities. No \
              fallback."
         };
      Effect.Ignore
    | Edit_finalization run ->
      session.host
      <- { session.host with
           palette =
             Some
               { capture = captured
               ; commands = []
               ; query = ""
               ; index = 0
               ; viewport = `Follow 0
               ; argument = Some (Host.Finalization_attempt run)
               }
         ; notice =
             "Enter the exact returned finalization operation attempt; no reference is \
              guessed"
         };
      Effect.Ignore
    | Launch_asic (preview, view) ->
      if not (Planned_run.launchable session.host.planned_run preview)
      then (
        session.host <- { session.host with notice = "Plan changed; reopen the palette" };
        Effect.Ignore)
      else
        async
          (stage_fresh
             ~remember:true
             ~expected_plan_identity:(Some preview.plan_identity)
             ~current:(fun () ->
               Host.current session.host captured && Result.is_ok (validate ()))
             ~selection:preview.selection
             ~elaboration_only:false
             ~quick:true
             ~view)
    | Launch_fresh_intent (intent, view) ->
      let target = Host.launch_target session.host in
      async (fun () ->
        launch_fresh
          ~target
          ~view
          ~current:(fun () ->
            Host.current session.host captured && Result.is_ok (validate ()))
          intent)
    | Set_presentation (id, presentation) ->
      let host, save = Host.set_presentation session.host id presentation in
      session.host <- host;
      session.host
      <- { session.host with
           notice =
             (if save
              then "Presentation override saved; reset inherits defaults"
              else "Presentation override applied for this session")
         };
      if save
      then Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
      else Effect.Ignore
    | Local_headers | Resume_log ->
      Option.iter session.host.focus ~f:(fun id ->
        let local = Host.local session.host id in
        let local =
          match action with
          | Local_headers ->
            let tile = Option.value_exn (Host.focused session.host) in
            { local with
              presentation =
                { local.presentation with
                  header = Some (not (Host.policy session.host tile).header)
                }
            }
          | _ -> { local with follow = true; scroll = 0 }
        in
        session.host <- Host.set_local session.host id local);
      (match action with
       | Local_headers ->
         Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
       | _ -> Effect.Ignore)
    | Toggle_chrome ->
      session.host <- { session.host with chrome = not session.host.chrome };
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Toggle_main_hints ->
      let shown = not (Host.main_footer_hints session.host) in
      session.host
      <-
        if Host.fpga_hints_scope session.host
        then { session.host with fpga_main_hints = shown; notice = "" }
        else
          { session.host with
            main_hints = shown
          ; notice =
              (if shown
               then "Main window control hints shown"
               else "Main window control hints hidden; Space c h restores")
          };
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Toggle_browser_hints ->
      session.host <- { session.host with browser_hints = not session.host.browser_hints };
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Toggle_palette_hints ->
      let palette_hints = not session.host.palette_hints in
      session.host
      <- { session.host with
           palette_hints
         ; notice =
             (if palette_hints
              then "Command palette control hints shown"
              else "Command palette control hints hidden; Space c p restores")
         };
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Set_timing_preload timing_preload ->
      session.host
      <- { session.host with
           timing_preload
         ; notice =
             (if timing_preload
              then "Timing preload: Background index"
              else "Timing preload: Explicit only")
         };
       drive_timing_preload session;
       Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Set_timing_preload_details timing_preload_details ->
       session.host
       <- { session.host with
            timing_preload_details
          ; notice = sprintf "Timing preload: Top %d path details" timing_preload_details
          };
       reconcile_synthesis session;
       drive_timing_preload session;
       Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Set_global_compression value ->
      session.host <- Host.set_global_compression session.host value;
      session.host <- { session.host with notice = Host.compression_hint session.host };
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Set_workspace_compression (workspace, value) ->
      session.host <- Host.set_workspace_compression session.host workspace value;
      session.host <- { session.host with notice = Host.compression_hint session.host };
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Set_appearance appearance ->
      session.host <- Host.set_appearance session.host appearance;
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Choose_theme ->
      session.host <- Host.open_theme_picker session.host captured;
      Effect.Ignore
    | Set_scheme scheme ->
      session.host <- Host.set_scheme session.host scheme;
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Set_layout_mode layout_mode ->
      session.host <- Host.set_layout_mode session.host layout_mode;
      Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
    | Synthesis_mode mode ->
      change_synthesis session (fun _ local ->
        { local with synthesis = Synthesis_view.State.set_mode local.synthesis mode });
      Effect.Ignore
    | Synthesis_sort sort ->
      change_synthesis session (fun _ local ->
        { local with synthesis = Synthesis_view.State.set_sort local.synthesis sort });
      Effect.Ignore
    | Synthesis_cycle_sort ->
      change_synthesis session (fun _ local ->
        { local with synthesis = Synthesis_view.State.cycle_sort local.synthesis });
      Effect.Ignore
    | Synthesis_clear_filter ->
      change_synthesis session (fun _ local -> { local with filter = "" });
      reconcile_synthesis session;
      Effect.Ignore
    | Close_inspector ->
      (match Host.close_inspector session.host with
       | Ok (host, notice) -> session.host <- { host with notice }
       | Error reason -> session.host <- { session.host with notice = reason });
      Effect.Ignore
    | Inspector_input (id, input) ->
      (match Host.focused session.host with
       | Some tile when Workspace.Tile_id.equal tile.id id ->
         (match Host.inspection session.host tile.id with
          | Some view -> inspection_step session tile view input
          | None ->
            session.host <- { session.host with notice = Host.no_inspector };
            Effect.Ignore)
       | _ ->
         session.host
         <- { session.host with notice = "Command target changed; reopen palette" };
         Effect.Ignore)
    | Unavailable reason ->
      session.host <- { session.host with notice = reason };
      Effect.Ignore
     | Set_quit_confirm quit_confirm ->
       session.host <-
         { session.host with
           quit_confirm
         ; notice = if quit_confirm then "q asks for quit confirmation" else "q quits immediately"
         };
       Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
     | Set_quit_default_yes quit_default_yes ->
       session.host <-
         { session.host with
           quit_default_yes
         ; notice =
             "Quit confirmation initially selects " ^ if quit_default_yes then "Yes" else "No"
         };
       Effect.of_deferred_thunk (fun () -> save_presentation_preferences session)
     | Exit -> request_quit session ~exit
     | Force_exit -> exit ())
;;

let scroll_host session delta =
  reconcile_synthesis session;
  match Host.focused session.host with
  | Some tile when String.equal tile.kind "planned-run" ->
    let local = Host.local session.host tile.id in
    Option.iter session.last_dimensions ~f:(fun dimensions ->
      let _, _, layout = Host_view.tile_layout session.host dimensions in
      Option.iter
        (List.find layout ~f:(fun (t, _) -> Workspace.Tile_id.equal t.id tile.id))
        ~f:(fun (_, geometry) ->
          let _, _, _, width, height =
            Host_view.body_geometry
              session.host
              tile
              ~width:geometry.width
              ~height:geometry.height
          in
          let count =
            Host_view.rows
              (Host.set_local session.host tile.id { local with scroll = 0 })
              (host_data session)
              tile
              ~width
              ~height
            |> List.length
          in
          let bound = Int.max 0 (count - height) in
          let scroll =
            Int64.(max zero (min (of_int bound) (of_int local.scroll + of_int delta)))
            |> Int64.to_int_exn
          in
          session.host <- Host.set_local session.host tile.id { local with scroll }))
  | _ ->
    Option.iter session.last_dimensions ~f:(fun dimensions ->
      session.host
      <- Host_view.scroll_focused session.host (host_data session) dimensions ~delta)
;;

let browse_host session delta =
  let checklist =
    Option.filter (Host.focused session.host) ~f:(fun tile ->
      String.equal tile.kind "stage-checklist")
  in
  (match checklist with
   | Some tile when not (Host.local session.host tile.id).utility_detail ->
     Option.iter session.host.registry ~f:(fun registry ->
       Workspace.resolve_tile registry tile.id
       |> Result.ok
       |> Option.iter ~f:(fun reference ->
         let run = reference.run in
         let stages =
           Terminal_presentation.Overview_tiles.selectable_checklist ~asic:session.asic
             ~remembered:session.remembered_selection ~run
         in
         session.host
         <- Host.browse_checklist_for session.host tile.id ~run ~items:stages ~delta))
   | _ -> scroll_host session delta);
  change_synthesis session (fun tile local ->
    let synthesis =
      match Synthesis_view.State.mode local.synthesis with
      | Details | Metrics | Evidence -> local.synthesis
      | Summary | Cells ->
        Synthesis_view.State.move
          local.synthesis
          ~summary:(synthesis_summary session tile)
          ~filter:local.filter
          ~delta
        |> fun state -> Synthesis_view.State.set_mode state Cells
    in
    { local with synthesis });
  Option.filter (Host.focused session.host) ~f:(fun tile ->
    String.equal tile.kind "run-selector" || Host.job_attempt_kind tile.kind)
  |> Option.iter ~f:(fun tile ->
    let local = Host.local session.host tile.id in
    let values, cursor =
      if String.equal tile.kind "run-selector"
      then (
        let data = host_data session in
        ( Host_view.selector_candidates data ~filter:local.filter
          |> List.map ~f:Host_view.selector_cursor
        , Host_view.run_cursor ~data session.host tile ))
      else
        ( project_jobs session
          |> Host_view.execution_jobs ~kind:tile.kind
          |> List.map ~f:(fun job -> Job_id.to_string job.id)
        , local.cursor )
    in
    let index = Host_view.browse_index values ~cursor ~delta in
    let cursor = List.nth values index in
    let visible =
      Option.bind session.last_dimensions ~f:(fun dimensions ->
        let _, _, layout = Host_view.tile_layout session.host dimensions in
        List.find layout ~f:(fun (t, _) -> Workspace.Tile_id.equal t.id tile.id)
        |> Option.map ~f:(fun (_, g) ->
          let _, _, _, _, height =
            Host_view.body_geometry session.host tile ~width:g.width ~height:g.height
          in
          if String.equal tile.kind "run-selector"
          then Int.min height (Host.policy session.host tile).run_selector_rows
          else height))
      |> Option.value ~default:(tile.requested_geometry.height - 2)
      |> (fun height ->
           if String.equal tile.kind "run-selector"
           then Int.min height (Host.policy session.host tile).run_selector_rows
           else height)
      |> Int.max 1
    in
    let scroll =
      if String.equal tile.kind "run-selector"
      then
        if index < local.scroll
        then index
        else if index >= local.scroll + visible
        then index - visible + 1
        else local.scroll
      else 0
    in
    session.host <- Host.set_local session.host tile.id { local with cursor; scroll })
;;

let palette_input_capacity session =
  Option.bind session.last_dimensions ~f:(fun dimensions ->
    let host =
      if session.waveform_visible && Option.is_none session.browser
      then session.host
      else displayed_host session
    in
    Host_view.palette_capacity host dimensions)
;;

let host_handler_regular session event ~exit : unit Bonsai_term.Effect.t option =
  let open Bonsai_term in
  let modal =
    Option.is_some session.host.palette
    || session.host.editing_filter
    || session.host.paste
  in
  let input = Host.decode_event event in
  let strip_focused = Host.workspace_tabs_focused session.host in
  let workspace_navigation =
    (strip_focused
     || Option.exists (Host.focused session.host) ~f:(fun tile ->
          String.equal tile.kind "hierarchy"))
    && Option.exists input ~f:(function
      | Host.Character ('j' | 'k') | Next | Previous | Enter -> true
      | _ -> false)
  in
  let prefix = session.host.prefix > 0 in
  let captured = Host.capture session.host in
  let host, effect =
    Option.value_map input ~default:(session.host, Host.No_effect) ~f:(fun input ->
      Host.input ?palette_capacity:(palette_input_capacity session)
        session.host input ~commands:(host_catalog session))
  in
  if strip_focused
     && not modal
     && Poly.equal input (Some Host.Enter)
     && Option.exists (Host.focused host) ~f:(fun tile -> Host.editor_kind tile.kind)
  then session.editor.companion_focused <- false;
  if strip_focused && workspace_navigation then clear_waveform_on_navigation session host;
  session.host <- host;
  if host.editing_filter
  then (
    change_synthesis session (fun _ local ->
      { local with synthesis = Synthesis_view.State.set_mode local.synthesis Cells });
    Option.iter (Host.focused session.host) ~f:(fun tile ->
      if String.equal tile.kind "resources"
      then (
        let local = Host.local session.host tile.id in
        if not (Resources_view.equal_mode local.resources.mode Table)
        then (
          let resources, _ =
            Resources_view.input
              local.resources
              ~filter:local.filter
              ~asic:session.asic
              Show_table
          in
          session.host <- Host.set_local session.host tile.id { local with resources }))));
  reconcile_synthesis session;
  match effect with
  | Host.Execute (capture, action) -> Some (execute_host session capture action ~exit)
  | Host.Activate
    when Option.exists (Host.focused host) ~f:(fun tile ->
           String.equal tile.kind "timing"
           || (String.equal tile.kind "stage-checklist"
               && Option.exists (Host.tile_run host tile) ~f:(fun run ->
                 Host.checklist_cursor
                   (Host.local host tile.id)
                   ~run
                   ~items:
                     (Terminal_presentation.Overview_tiles.checklist_items
                        ~asic:session.asic
                        ~run)
                 |> Option.exists ~f:(function
                   | Timing_analysis _ -> true
                   | Catalog_endpoint _ | Elaboration_preparation -> false
                   | Physical_stage stage -> String.equal stage.id "timing")))) ->
    (match Host.focused host, captured with
     | Some tile, Some capture ->
       Some (execute_host session capture (Inspect_overview_analysis tile.id) ~exit)
     | _ -> Some Effect.Ignore)
  | Host.Activate ->
    Option.iter (Host.focused host) ~f:(fun tile ->
      if List.mem
           [ "preparation"; "stage-checklist"; "live-status"; "planned-run" ]
           tile.kind
           ~equal:String.equal
      then
        session.host
        <- Host.set_local
             session.host
             tile.id
             { (Host.local session.host tile.id) with utility_detail = true; scroll = 0 });
    change_terminal_result session Terminal_result_view.State.inspect;
    change_synthesis session (fun _ local ->
      let mode =
        match Synthesis_view.State.mode local.synthesis with
        | Summary -> Synthesis_view.Mode.Cells
        | Cells -> Details
        | Details -> Details
        | Metrics -> Metrics
        | Evidence -> Evidence
      in
      { local with synthesis = Synthesis_view.State.set_mode local.synthesis mode });
    Option.iter (Host.focused host) ~f:(fun tile ->
      if String.equal tile.kind "run-selector"
      then (
        match Host_view.selected_run_entry host (host_data session) tile with
        | Some (Workflow w) ->
          let local = Host.local host tile.id in
          let host = Host.set_local host tile.id { local with cursor = Some (Host.workflow_cursor w.id) } in
          let next =
            if Planned_run.workflow_active w && not w.cancel_requested
            then "; use Stop to cancel this workflow"
            else ""
          in
          session.host <- { host with notice = "Workflow " ^ w.id ^ " · " ^ Planned_run.workflow_phase w ^ next }
        | Some (Execution (run, _))
          when Option.is_some (Host.local host tile.id).cursor
               || not (Option.equal Run_ref.equal (Host.tile_run host tile) (Some run)) ->
          Option.iter (Host.select_run host (Some run)) ~f:(fun mutation ->
            (* The explicit pick wins immediately, before its registry
               mutation races with the next allocation poll. *)
            session.view_on_allocation <- None;
            session.host <- { host with fresh_launch_origin = None };
            don't_wait_for (mutate_workspace session mutation))
        | Some (Execution _) | None -> ()));
    Some Effect.Ignore
  | Host.No_effect
    when modal
         || prefix
         || Option.is_some host.palette
         || host.editing_filter
         || host.prefix > 0 -> Some Effect.Ignore
  | Host.No_effect when workspace_navigation -> Some Effect.Ignore
  | Host.No_effect
    when Option.exists (Host.focused session.host) ~f:(fun tile ->
           String.equal tile.kind "preparation")
         && Option.exists input ~f:(function
           | Character ('j' | 'k') | Next | Previous | Enter -> true
           | _ -> false) -> Some Effect.Ignore
  | Host.No_effect
    when Option.exists (Host.focused session.host) ~f:(fun tile ->
           Testing_workspace.is_pane tile.kind)
         && Option.exists input ~f:(function
           | Character ('j' | 'k' | 'n' | 'p' | 'x' | 'a') | Next | Previous -> true
           | _ -> false) -> Some Effect.Ignore
  | Host.No_effect ->
    let dispatch id =
      Option.bind captured ~f:(fun capture ->
        List.find (host_catalog session) ~f:(fun command -> String.equal command.id id)
        |> Option.map ~f:(fun command ->
          execute_host session capture command.action ~exit))
    in
    let dispatch_testing key =
      Host.testing_dispatch session.host key ~commands:(host_catalog session)
      |> Option.map ~f:(fun (capture, action) ->
        execute_host session capture action ~exit)
    in
    (match input with
     | Some (Character (('j' | 'k' | 'n' | 'p' | 'l') as key))
       when Option.value_map (Host.focused session.host) ~default:false ~f:(fun t ->
              String.equal t.kind "simulation") ->
       let tile = Option.value_exn (Host.focused session.host) in
       let local = Host.local session.host tile.id in
       let v = local.simulation in
       let choose values selected delta =
         let index =
           Option.bind selected ~f:(fun id ->
             List.findi values ~f:(fun _ s -> String.equal id s) |> Option.map ~f:fst)
           |> Option.value ~default:(if delta > 0 then -1 else 1)
         in
         List.nth values (Int.max 0 (Int.min (List.length values - 1) (index + delta)))
       in
       if Char.equal key 'j' || Char.equal key 'k'
       then (
         let values =
           Option.value_map v.snapshot ~default:[] ~f:(fun s ->
             List.map s.attempts ~f:(fun a -> a.id))
         in
         match
           choose values v.attempt (if Char.equal key 'j' then 1 else -1), captured
         with
         | Some id, Some capture ->
           Some (execute_host session capture (Simulation (tile.id, Observe id)) ~exit)
         | _ -> Some Effect.Ignore)
       else (
         let simulation =
           if Char.equal key 'l'
           then { v with logs = not v.logs }
           else (
             let values =
               Option.value_map (Simulation_view.detail v) ~default:[] ~f:(fun d ->
                 List.map d.cases ~f:(fun c -> c.case_id))
             in
             { v with
               case_id = choose values v.case_id (if Char.equal key 'n' then 1 else -1)
             })
         in
         session.host
         <- Host.set_local session.host tile.id { local with simulation; scroll = 0 };
         Some Effect.Ignore)
     | Some (Character 'b') -> dispatch "project.build"
     | Some (Character (('d' | 'e') as key))
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              String.equal tile.kind "timing"
              || (String.equal tile.kind "stage-checklist" && Char.equal key 'd')) ->
       Option.iter (Host.focused session.host) ~f:(fun tile ->
         session.host
         <- Host.set_local
              session.host
              tile.id
              { (Host.local session.host tile.id) with utility_detail = true; scroll = 0 });
       Some Effect.Ignore
     | Some (Character 'r')
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              String.equal tile.kind "timing") ->
       (match Host.focused session.host, captured with
        | Some tile, Some capture ->
          (match
             session.host.registry
             |> Option.bind ~f:(fun registry ->
               Workspace.resolve_tile registry tile.id
               |> Result.ok
               |> Option.bind ~f:(fun r -> r.run))
           with
           | Some run -> Some (execute_host session capture (Asic (Refresh run)) ~exit)
           | None -> Some Effect.Ignore)
        | _ -> Some Effect.Ignore)
     | Some (Character 'd')
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              Host.simulation_kind tile.kind) -> dispatch "simulation.discover"
     | Some (Character 'r')
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              String.equal tile.kind "simulation-catalog") ->
       dispatch "simulation.catalog-launch"
     | Some (Character 'u')
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              String.equal tile.kind "simulation-catalog") ->
       dispatch "simulation.catalog-accept"
     | Some (Character (('e' | 'v' | 'w' | 'W') as key))
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              String.equal tile.kind "simulation-artifacts") -> dispatch_testing key
     | Some (Character 'r')
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              Testing_workspace.is_pane tile.kind) -> dispatch_testing 'r'
     | Some (Character 'f')
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              Testing_workspace.is_pane tile.kind) -> dispatch_testing 'f'
     | Some (Character 'h')
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              Host.simulation_kind tile.kind) -> dispatch "simulation.history"
     | Some (Character (('r' | 'R') as key))
       when Option.exists (Host.focused session.host) ~f:(fun t ->
              String.equal t.kind "preparation") ->
       dispatch
         (if Char.equal key 'R' then "preparation.quick-launch" else "preparation.prepare")
     | Some (Character 'x')
       when Option.exists (Host.focused session.host) ~f:(fun t ->
              String.equal t.kind "preparation") -> dispatch "preparation.cancel"
     | Some (Character 'a')
       when Option.exists (Host.focused session.host) ~f:(fun t ->
              String.equal t.kind "preparation") -> dispatch "preparation.artifact"
     | Some (Character 't') -> dispatch "project.test"
     | Some (Character 'i') -> dispatch "project.discover"
     | Some (Character 's') -> dispatch "synthesis.cycle-sort"
     | Some (Character 'e')
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              String.equal tile.kind "simulation-catalog") ->
       (* The Catalog reducer owns local configuration, including disabled notices. *)
       Some Effect.Ignore
     | Some (Character 'e') ->
       (match Host.focused session.host with
        | Some tile when Terminal_result_view.supports tile.kind ->
          change_terminal_result session Terminal_result_view.State.inspect;
          Some Effect.Ignore
        | _ -> dispatch "synthesis.evidence")
     | Some (Character 'm') -> dispatch "synthesis.metrics"
     | Some (Character (('r' | 'R') as key))
       when Option.exists (Host.focused session.host) ~f:(fun tile ->
              String.equal tile.kind "stage-checklist") ->
       let module Commands = Terminal_presentation.Stage_launch_commands in
       let asic = session.asic and remembered = session.remembered_selection in
       let action =
         Result.bind (Commands.selected_checklist session.host ~asic) ~f:(fun (item, run) ->
           if Char.equal key 'R'
           then Commands.quick_action session.host ~asic ~remembered (item, run)
           else Commands.manual_action ~asic ~remembered (item, run))
       in
       (match captured, action with
        | Some capture, Ok action -> Some (execute_host session capture action ~exit)
        | _, result ->
          session.host <- { session.host with notice = Option.value (Result.error result)
            ~default:"Stage action unavailable: workspace not loaded" };
          Some Effect.Ignore)
     | Some Escape ->
       Option.iter (Host.focused session.host) ~f:(fun tile ->
         let local = Host.local session.host tile.id in
         if local.utility_detail
         then
           session.host
           <- Host.set_local
                session.host
                tile.id
                { local with utility_detail = false; scroll = 0 });
       change_terminal_result session Terminal_result_view.State.back;
       change_synthesis session (fun _ local ->
         { local with synthesis = Synthesis_view.State.back local.synthesis });
       Some Effect.Ignore
     | Some (Character 'g') ->
       Option.bind session.selected_configuration ~f:(fun id ->
         dispatch ("rtl." ^ Configuration_id.to_string id))
       |> Option.value ~default:Effect.Ignore
       |> Option.some
     | Some (Character 'h') ->
       Option.iter (Host.focused session.host) ~f:(fun tile ->
         Option.iter (Host.local session.host tile.id).cursor ~f:(fun id ->
           Option.iter
             (List.findi (project_jobs session) ~f:(fun _ job ->
                String.equal (Job_id.to_string job.id) id))
             ~f:(fun (index, _) -> session.selected <- index)));
       dispatch "hierarchy.inspect"
     | Some (Character 'c') ->
       (match Host.focused session.host with
        | None -> Some Effect.Ignore
        | Some tile when not (Host.job_attempt_kind tile.kind) -> Some Effect.Ignore
        | Some tile ->
          Option.bind (Host.local session.host tile.id).cursor ~f:(fun id ->
            dispatch ("job.cancel." ^ id))
          |> Option.value ~default:Effect.Ignore
          |> Option.some)
     | Some (Character 'j') | Some Next ->
       browse_host session 1;
       Some Effect.Ignore
     | Some (Character 'k') | Some Previous ->
       browse_host session (-1);
       Some Effect.Ignore
     | Some (Character ('1' .. '9' as ch)) ->
       let index = Char.to_int ch - Char.to_int '1' in
        Host.workspace_at_index session.host index
       |> Option.iter ~f:(fun w -> activate_workspace session w.id);
       Some Effect.Ignore
     | Some (Character (('[' | ']') as ch)) ->
       (match Host.focused session.host with
        | Some tile
          when Terminal_result_view.supports tile.kind
               || Host.simulation_kind tile.kind
               || String.equal tile.kind "synthesis"
               || String.equal tile.kind "live-status"
               || String.equal tile.kind "preparation"
               || String.equal tile.kind "planned-run"
               || String.equal tile.kind "stage-checklist" ->
          scroll_host session (if Char.equal ch '[' then -1 else 1)
        | _ ->
          Option.iter session.host.focus ~f:(fun id ->
            let l = Host.local session.host id in
            session.host
            <- Host.set_local
                 session.host
                 id
                 { l with
                   follow = false
                 ; scroll = Int.max 0 (l.scroll + if Char.equal ch '[' then -1 else 1)
                 }));
       Some Effect.Ignore
     | Some (Focus | Focus_previous) -> Some Effect.Ignore
     | _ -> None)
;;

let host_handler_overlays session event ~exit =
  let focused =
    Option.bind (Host.focused session.host) ~f:(fun tile ->
      Option.map (Host.local session.host tile.id).artifacts ~f:(fun view -> tile, view))
  in
  let input = Host.decode_event event in
  let inspection =
    Option.bind (Host.focused session.host) ~f:(fun tile ->
      Option.map (Host.inspection session.host tile.id) ~f:(fun view -> tile, view))
  in
  let bypass =
    Option.is_some session.host.palette
    || session.host.editing_filter
    || session.host.paste
    || session.host.prefix > 0
    ||
    match input with
    | Some (Host.Focus | Focus_previous | Paste_start | Paste_end) -> true
    | Some (Character ' ') ->
      not (Option.exists inspection ~f:(fun (_, view) -> view.editing))
    | _ -> false
  in
  match inspection, focused with
  | Some (tile, view), _ when not bypass ->
    let action =
      if view.editing
      then (
        match input with
        | Some Host.Enter -> Some Inspection_view.Open
        | Some Escape -> Some Back
        | Some Backspace -> Some Backspace
        | Some Delete_word -> Some Delete_word
        | Some (Character c) -> Some (Character c)
        | Some (Text text) -> Some (Text text)
        | _ -> None)
      else (
        match event, input with
        | _, Some Host.Enter -> Some Inspection_view.Open
        | _, Some Escape -> Some Back
        | _, Some (Next | Character 'j') -> Some Down
        | _, Some (Previous | Character 'k') -> Some Up
        | _, Some (Character 'n') -> Some Page_down
        | _, Some (Character 'N') -> Some Page_up
        | _, Some (Character '/') -> Some Filter
        | _, Some (Character 's') -> Some Sort
        | _, Some (Character 'c') -> Some (Cycle Corner)
        | _, Some (Character 'g') -> Some (Cycle Group)
        | _, Some (Character 'p') -> Some (Cycle Producer)
        | _, Some (Character 'v') -> Some Near
        | _, Some (Character 't') -> Some Stage
        | _, Some (Character 'r') -> Some Refresh
        | _, Some (Character 'd') -> Some Info
        | _, Some (Character 'D') -> Some Diagram
        | _, Some (Character 'm') -> Some Diagram_largest_increment
        | Key_press { key = Page `Up; mods = [] }, _ -> Some Page_up
        | Key_press { key = Page `Down; mods = [] }, _ -> Some Page_down
        | Key_press { key = Arrow `Right; mods = [] }, _ -> Some Page_down
        | Key_press { key = Arrow `Left; mods = [] }, _ -> Some Page_up
        | _ -> None)
    in
    Some
      (Option.value_map action ~default:Bonsai_term.Effect.Ignore ~f:(fun action ->
         inspection_step session tile view action))
  | _, Some (tile, view)
    when (not bypass)
         &&
         match input with
         | Some (Character 'b') -> true
         | _ -> false ->
    let reference =
      match view.reading with
      | Some r -> Some r.artifact
      | None -> List.nth view.catalog view.selected
    in
    let selected =
      let open Or_error.Let_syntax in
      let%bind viewer =
        Or_error.of_option
          session.artifact_binary_viewer
          ~error:
            (Error.of_string
               "Binary view disabled; configure --artifact-binary-viewer \
                ABSOLUTE_EXECUTABLE")
      in
      let%bind reference =
        Or_error.of_option
          reference
          ~error:(Error.of_string "Select a known physical file")
      in
      let%bind () =
        if List.exists view.catalog ~f:(Artifact_export.same_reference reference)
        then Ok ()
        else Or_error.error_string "Artifact reference changed"
      in
      let%map () = Artifact_binary_export.eligible reference in
      viewer, reference
    in
    (match selected with
     | Error e ->
       artifact_export_notice session tile.id (Error.to_string_hum e);
       Some Bonsai_term.Effect.Ignore
     | Ok (viewer, reference) ->
       Some
         (Bonsai_term.Effect.of_deferred_thunk (fun () ->
            export_artifact_binary session tile.id ~viewer reference)))
  | _, Some (tile, view)
    when (not bypass)
         &&
         match input with
         | Some (Character 'x') -> true
         | _ -> false ->
    (match Artifact_view.external_reference view ~viewer:session.artifact_viewer with
     | Error error ->
       artifact_export_notice session tile.id (Error.to_string_hum error);
       Some Bonsai_term.Effect.Ignore
     | Ok (viewer, reference) ->
       Some
         (Bonsai_term.Effect.of_deferred_thunk (fun () ->
            export_artifact_text session tile.id ~viewer reference)))
  | _, Some (tile, view) when not bypass ->
    let action =
      match event, input with
      | _, Some Host.Enter -> Some Artifact_view.Open
      | _, Some Escape -> Some Back
      | Key_press { key = Arrow `Right; mods = [] }, _ | _, Some (Character 'n') ->
        Some Next
      | Key_press { key = Arrow `Left; mods = [] }, _ | _, Some (Character 'p') ->
        Some Previous
      | _, Some (Next | Character 'j') -> Some Down
      | _, Some (Previous | Character 'k') -> Some Up
      | _ -> None
    in
    let operation =
      Option.bind action ~f:(fun action ->
        let width, height =
          Option.value_map session.last_dimensions ~default:(80, 24) ~f:(fun dimensions ->
            dimensions.width, dimensions.height)
        in
        let artifacts, operation =
          Artifact_view.input
            ~appearance:(Host.effective_appearance session.host)
            ~width
            ~height
            view
            action
        in
        let local = Host.local session.host tile.id in
        let artifact_generation =
          Option.value_map artifacts ~default:local.artifact_generation ~f:(fun view ->
            view.generation)
        in
        session.host
        <- Host.set_local
             session.host
             tile.id
             { local with artifacts; artifact_generation };
        Option.map operation ~f:(fun operation ->
          let artifact_request =
            Option.bind artifacts ~f:(fun view ->
              capture_artifact_request session tile view operation)
          in
          operation, artifact_request))
    in
    Some
      (Option.value_map
         operation
         ~default:Bonsai_term.Effect.Ignore
         ~f:(fun (operation, artifact_request) ->
           Bonsai_term.Effect.of_deferred_thunk (fun () ->
             asic_request ?artifact_request session operation)))
  | _ -> host_handler_regular session event ~exit
;;

let modal_input session input ~exit =
  clear_waveform_transients session;
  let commands =
    match input with
    | Host.Open_menu Project_menu -> host_catalog session
    | Open_menu Actions_menu ->
      let ids =
        match Option.bind (Host.focused session.host)
                ~f:(Host_view.selected_run_entry session.host (host_data session))
        with
        | Some (Workflow _) when Option.is_none (Host.open_inspector session.host) ->
          [ Host.cancel_flow_command_id ]
        | _ ->
          Option.value_map (inspected_run session) ~default:[] ~f:(fun run ->
            let label = Host_view.run_label run in
            [ "asic.use-run-target"; "asic.artifacts." ^ label; "asic.refresh." ^ label ])
      in
      let catalog = host_catalog session in
      List.filter_map ids ~f:(fun id ->
        List.find catalog ~f:(fun c -> String.equal c.Host.id id))
    | _ -> []
  in
  let menu_height = Option.value_map session.last_dimensions ~default:24 ~f:(fun d -> d.height) in
  let host, effect =
    Host.input ~menu_height ?palette_capacity:(palette_input_capacity session)
      session.host input ~commands
  in
  session.host <- host;
  match effect with
  | Host.Execute (capture, action) -> execute_host session capture action ~exit
  | _ -> Bonsai_term.Effect.Ignore
;;

let browser_result session browser result ~exit =
  match result with
  | Browser.Stay b -> session.browser <- Some b; Bonsai_term.Effect.Ignore
  | Close -> session.browser <- None; Bonsai_term.Effect.Ignore
  | Invoke command ->
    session.owner_read <- ref ();
    session.browser <- Some (Browser.commit browser command);
    execute_host session browser.Browser.capture command.action ~exit
;;

let menu_key session event ~exit =
  let host = session.host in
  let input = Host.decode_event event in
  match host.menu, input with
  | _, _ when retire_stale_browser session -> Some Bonsai_term.Effect.Ignore
  | _, input when Option.is_some session.browser && Option.is_some host.palette ->
    Some (Option.value_map input ~default:Bonsai_term.Effect.Ignore ~f:(fun key ->
      modal_input session key ~exit))
  | _, input when Option.is_some session.browser ->
    let browser = Option.value_exn session.browser in
    let hints = Host.project_browser_hints host in
    Some (Option.value_map input ~default:Bonsai_term.Effect.Ignore ~f:(fun key ->
      browser_result session browser
        (Browser.input ~hints ?dimensions:session.last_dimensions browser key) ~exit))
  | Some _, _ ->
    Some
      (Option.value_map input ~default:Bonsai_term.Effect.Ignore ~f:(fun input ->
         modal_input session input ~exit))
  | None, Some (Open_menu kind as input) ->
    let blocked =
      Option.is_some host.palette || host.paste || host.editing_filter
      || session.waveform_visible || Option.is_some host.inspection_paste
      || Option.exists (Host.focused host) ~f:(fun tile ->
        Option.exists (Host.inspection host tile.id) ~f:(fun view -> view.editing)
        || (Poly.equal kind Host.Actions_menu
            && (Option.is_some (Host_view.inspection_explorer host tile)
                || Option.is_some (Host_view.artifact_inspector host tile)))
        || (Waveforms.is_pane tile.kind
            && Option.exists (waveform_context session) ~f:(fun (view, _) ->
              Option.is_some view.editing || Option.is_some view.identity_scroll)))
    in
    Some (if blocked then Bonsai_term.Effect.Ignore else modal_input session input ~exit)
  | None, _ -> None
;;

let waveform_pane_key session key =
  let open Waveform_view in
  let delta = match key with Char 'k' | Up -> -1 | _ -> 1 in
  match Host.focused session.host, active_waveform_runtime session with
  | Some tile, Some (workspace, rt) ->
    (match Waveforms.pane tile.kind, key with
     | Some Picker, (Char ('j' | 'k') | Down | Up) ->
       rt.picker_index
       <- Int.max 0 (Int.min (List.length rt.artifacts - 1) (rt.picker_index + delta));
       Some Bonsai_term.Effect.Ignore
     | Some Picker, Enter ->
       let current = waveform_current session workspace rt in
       Some
         (Bonsai_term.Effect.of_deferred_thunk (fun () ->
            match List.nth rt.artifacts rt.picker_index with
            | Some artifact
              when current ()
                   && Option.equal Workspace.Workspace_id.equal session.host.active (Some workspace) ->
              open_waveform_workspace session artifact
            | _ -> return ()))
     | Some Logs, (Char ('j' | 'k' | 'G') | Down | Up) ->
       let local = Host.local session.host tile.id in
       session.host
       <- Host.set_local
            session.host
            tile.id
            { local with
              scroll = Int.max 0 (local.scroll + delta)
            ; follow = (match key with Char 'G' -> true | _ -> false)
            };
       Some Bonsai_term.Effect.Ignore
     | _ -> None)
  | _ -> None
;;

let host_waveform_key session event ~exit =
  let context = waveform_context session in
  let editing_text = Option.exists context ~f:(fun (view, _) -> Option.is_some view.editing) in
  let identity_modal =
    Option.exists context ~f:(fun (view, _) -> Option.is_some view.identity_scroll)
  in
  let fallback () = host_handler_regular session event ~exit in
  let update input key =
    match context, key with
    | Some (view, set), _ ->
      let view : Waveform_view.t = input view key in
      let modal = Option.is_some view.editing || Option.is_some view.identity_scroll in
      set (if modal then Waveform_routing.clear_view view else view);
      Some Bonsai_term.Effect.Ignore
    | None, Waveform_view.Char ('0' .. '9' | 'V') ->
      (* Digit ownership does not require a pin, runtime, or a loaded trace. *)
      Some Bonsai_term.Effect.Ignore
    | None, _ -> fallback ()
  in
  match
    Waveform_routing.route
      session.host
      ~quick:session.waveform_visible
      ~editing_text
      ~identity_modal
      event
  with
  | Host | Host_boundary ->
    clear_waveform_transients session;
    fallback ()
  | Waveform key -> update Waveform_view.input key
  | Waves key
    when Option.is_none context && Option.is_some (Waveform_view.transition_direction key) ->
    (* The empty Waves pane already explains that no trace is pinned. Do not fall
       through to host shortcuts for a Waves-owned motion. *)
    Some Bonsai_term.Effect.Ignore
  | Waves key -> update Waveform_view.waves_input key
  | Signals key -> update Waveform_view.signals_input key
  | Pane key ->
    (match waveform_pane_key session key with
     | Some _ as handled -> handled
     | None -> fallback ())
  | Close_quick ->
    clear_waveform_transients session;
    session.waveform_visible <- false;
    session.waveform_generation <- session.waveform_generation + 1;
    Some Bonsai_term.Effect.Ignore
  | Consume -> Some Bonsai_term.Effect.Ignore
;;

let host_handler session event ~exit =
  if Host.is_interrupt event
  then Some (exit ())
  else (
    match menu_key session event ~exit with
    | Some _ as handled -> handled
    | None
      when session.waveform_visible
           || Option.exists (Host.focused session.host) ~f:(fun tile ->
             Waveforms.is_pane tile.kind) ->
      host_waveform_key session event ~exit
    | None ->
      reconcile_synthesis session;
      (match Host.route_inspection_filter_event session.host event with
       | Filter_interrupt -> Some (exit ())
       | Filter_handled host ->
         session.host <- host;
         Some Bonsai_term.Effect.Ignore
       | Filter_pass -> host_handler_overlays session event ~exit))
;;

let asic_snapshot_fixture scenario =
  (* Explicit synthetic data, only reachable from the capture hook. Production startup
     always obtains both registry and runs from their daemon services. *)
  let session = session_of_baseline_fixture (List.hd_exn Baseline_fixture.all) in
  let a = Asic_snapshot_fixture.run_a
  and b = Asic_snapshot_fixture.run_b in
  session.asic <- Some Asic_snapshot_fixture.snapshot;
  let registry =
    Workspace.initial
      ~session_id:(Workspace.Session_id.of_string "explicit-synthetic-asic")
  in
  let overview = List.hd_exn registry.workspaces
  and timing = List.last_exn registry.workspaces in
  let apply s mutation =
    Workspace.apply
      s
      (Mutate { expected_revision = s.Workspace.Snapshot.revision; mutation })
    |> Result.ok
    |> Option.value_exn
  in
  let registry =
    List.fold registry.tiles ~init:registry ~f:(fun s tile ->
      let width, height =
        if Workspace.Workspace_id.equal tile.workspace timing.id then 28, 6 else 32, 8
      in
      apply s (Resize_tile { tile = tile.id; geometry = { x = 0; y = 0; width; height } }))
  in
  let registry =
    List.fold
      [ overview.id, "synthesis", 64, 10
      ; overview.id, "execution", 48, 8
      ; overview.id, "project-tests", 48, 8
      ; overview.id, "logs", 64, 8
      ; overview.id, "navigation", 64, 6
      ; timing.id, "timing", 64, 10
      ; timing.id, "logs", 64, 8
      ]
      ~init:registry
      ~f:(fun s (workspace, kind, width, height) ->
        apply
          s
          (Create_tile { workspace; kind; geometry = { x = 0; y = 0; width; height } }))
  in
  let registry =
    apply
      registry
      (Select_run
         { workspace = overview.id
         ; context = registry.main_context
         ; expected_selection_revision = 0
         ; run = Some a
         })
  in
  let registry =
    if String.equal scenario "independent"
    then apply registry (Make_independent timing.id)
    else registry
  in
  let registry =
    if String.equal scenario "pinned" || String.equal scenario "pinned-synthesis"
    then (
      let registry =
        List.filter registry.tiles ~f:(fun tile ->
          String.equal tile.kind "timing" || String.equal tile.kind "synthesis")
        |> List.fold ~init:registry ~f:(fun registry tile ->
          apply registry (Set_tile_binding { tile = tile.id; binding = Pin_run a }))
      in
      apply
        registry
        (Select_run
           { workspace = overview.id
           ; context = registry.main_context
           ; expected_selection_revision = 1
           ; run = Some b
           }))
    else if String.equal scenario "synthesis-b"
    then
      apply
        registry
        (Select_run
           { workspace = overview.id
           ; context = registry.main_context
           ; expected_selection_revision = 1
           ; run = Some b
           })
    else registry
  in
  session.host <- Host.receive Host.empty registry;
  if String.equal scenario "aesthetic-overview"
  then (
    let registry =
      apply
        registry
        (Create_workspace
           { window = overview.window; name = "Testing"; context = registry.main_context })
    in
    let registry =
      List.fold
        [ "live-status"; "workspace-tabs"; "stage-checklist" ]
        ~init:registry
        ~f:(fun registry kind ->
          apply
            registry
            (Create_tile
               { workspace = overview.id
               ; kind
               ; geometry = { x = 0; y = 0; width = 36; height = 12 }
               }))
    in
    session.host <- Host.receive session.host registry);
  List.iter registry.tiles ~f:(fun tile ->
    if String.equal tile.kind "logs"
       || String.equal tile.kind "project-tests"
       || String.equal tile.kind "execution"
    then
      session.host
      <- Host.set_local
           session.host
           tile.id
           { Host.default_local with
             cursor =
               Option.map (selected_job session) ~f:(fun job -> Job_id.to_string job.id)
           });
  if String.equal scenario "timing"
     || String.equal scenario "independent"
     || String.equal scenario "pinned"
  then session.host <- Host.switch session.host timing.id;
  let focus_kind =
    match scenario with
    | "timing" | "pinned" -> Some "timing"
    | "synthesis-a" | "synthesis-b" | "pinned-synthesis" -> Some "synthesis"
    | "tests" -> Some "project-tests"
    | "logs" -> Some "logs"
    | _ -> None
  in
  Option.iter focus_kind ~f:(fun kind ->
    Option.iter
      (List.find (Host.tiles session.host) ~f:(fun tile -> String.equal tile.kind kind))
      ~f:(fun tile -> session.host <- { session.host with focus = Some tile.id }));
  if String.equal scenario "palette"
  then
    List.iter [ ' '; 'c'; 'c' ] ~f:(fun ch ->
      let host, _ =
        Host.input session.host (Character ch) ~commands:(host_catalog session)
      in
      session.host <- host);
  session.status <- "SYNTHETIC ASIC FIXTURE — no tool evidence";
  session
;;

let capture_asic_fixture_frames ~directory =
  Core_unix.mkdir_p directory;
  List.iter
    [ "overview"
    ; "timing"
    ; "independent"
    ; "pinned"
    ; "palette"
    ; "tests"
    ; "logs"
    ; "synthesis-a"
    ; "synthesis-b"
    ; "pinned-synthesis"
    ]
    ~f:(fun scenario ->
      List.iter
        (capture_dimensions @ [ { Bonsai_term.Dimensions.width = 32; height = 8 } ])
        ~f:(fun dimensions ->
          List.iter
            [ "txt", Notty.Cap.dumb; "ansi", Notty.Cap.ansi ]
            ~f:(fun (extension, cap) ->
              let file =
                sprintf
                  "asic-fixture-%s.%dx%d.%s"
                  scenario
                  dimensions.width
                  dimensions.height
                  extension
              in
              Out_channel.write_all
                (Filename.concat directory file)
                ~data:(render_to_string (asic_snapshot_fixture scenario) dimensions ~cap ^ "\n"))))
;;

let capture_appearance_frames ~directory =
  Core_unix.mkdir_p directory;
  List.iter Appearance.Preset.all ~f:(fun preset ->
    List.iter
      [ "aesthetic-overview"; "synthesis-a"; "timing"; "pinned-synthesis"; "palette" ]
      ~f:(fun scenario ->
        List.iter Appearance.Density.all ~f:(fun density ->
          List.iter capture_dimensions ~f:(fun dimensions ->
            List.iter
              [ "txt", Notty.Cap.dumb; "ansi", Notty.Cap.ansi ]
              ~f:(fun (extension, cap) ->
                let session = asic_snapshot_fixture scenario in
                session.host
                <- Host.set_appearance
                     session.host
                     { Appearance.default with preset; density; icons = Unicode };
                let name =
                  sprintf
                    "%s-%s-%s.%dx%d.%s"
                    (Appearance.Preset.key preset)
                    (Appearance.Density.key density)
                    scenario
                    dimensions.width
                    dimensions.height
                    extension
                in
                Out_channel.write_all
                  (Filename.concat directory name)
                  ~data:(render_to_string session dimensions ~cap ^ "\n"))))));
  printf "Captured experimental A-E skins (synthetic data) in %s\n%!" directory
;;

let pointer_captured session =
  let host = session.host in
  Option.is_none host.registry
  || session.show_connection_details
  || session.waveform_visible
  || Option.is_some session.hierarchy_view
  || Option.is_some session.artifact_view
  || Option.is_some host.palette
  || host.paste
  || host.editing_filter
  || host.prefix > 0
  || Option.is_some host.inspection_paste
  || Option.exists (Host.focused host) ~f:(fun tile ->
    Option.is_some (Host_view.inspection_explorer host tile)
    || Option.is_some (Host_view.artifact_inspector host tile)
    || Option.exists (Host.inspection host tile.id) ~f:(fun view -> view.editing)
    || (Waveforms.is_pane tile.kind
        && Option.exists (waveform_context session) ~f:(fun (view, _) ->
          Option.is_some view.editing || Option.is_some view.identity_scroll)))
;;

let handle_pointer ?editor_companion session ~exit ~kind ~mods ~x ~y =
  let open Bonsai_term in
  let navigate key mods =
    host_handler session (Event.Key_press { key; mods }) ~exit
    |> Option.value ~default:Effect.Ignore
  in
  match session.last_dimensions with
   | Some dimensions
     when Option.is_some session.host.quit_selection || Option.is_some session.painted_quit ->
     (match (kind : Event.mouse_kind), mods, session.host.quit_selection with
      | Left, [], Some choice
        when not session.host.paste
             && Option.equal Host.equal_quit_choice (Some choice) session.painted_quit ->
        (match Host_view.quit_hit ~hints:session.host.main_hints dimensions ~x ~y with
         | Some Yes -> quit_input session (Host.Character 'y') ~exit
         | Some No -> quit_input session (Host.Character 'n') ~exit
         | None -> Effect.Ignore)
      | _ -> Effect.Ignore)
   | _ when Option.is_some (share_wizard session) -> Effect.Ignore
  | None -> Effect.Ignore
  | Some _ when retire_stale_browser session -> Effect.Ignore
  | Some dimensions
    when Option.is_some session.painted_palette || Option.is_some session.host.palette ->
    (* Interpret coordinates on the painted surface. If a keyboard edit or service
       reply replaced it before repaint, consume the gesture without retargeting. *)
    (match session.painted_palette, session.host.palette with
     | Some host, Some palette
       when Option.exists host.palette ~f:(phys_equal palette)
            && not (session.host.paste || session.host.editing_filter)
            && (terminal_visible session || Option.is_some session.browser ||
                (not session.show_connection_details && (session.waveform_visible
                 || (Option.is_none session.hierarchy_view && Option.is_none session.artifact_view))))
            && Option.is_none session.host.menu ->
      let input =
        match (kind : Event.mouse_kind), mods with
        | Left, [] ->
          Option.map (Host_view.palette_hit host dimensions ~x ~y) ~f:(function
            | `Command id -> Host.Palette_click id
            | `Input input -> input)
        | Scroll direction, [] -> Host_view.palette_scroll host dimensions ~x ~y ~direction
        | _ -> None
      in
      Option.value_map input ~default:Effect.Ignore ~f:(fun input ->
        modal_input session input ~exit)
     | _ -> Effect.Ignore)
  | Some d when Option.is_some session.browser || Option.is_some session.painted_browser ->
    (match session.browser, session.painted_browser, (kind : Event.mouse_kind), mods with
     | Some b, Some (painted, hints), Left, [] when phys_equal b painted ->
       Option.value_map (Browser.hit ~hints b d ~x ~y) ~default:Effect.Ignore ~f:(fun target ->
         browser_result session b (Browser.choose ~hints ~dimensions:d b target) ~exit)
     | Some b, Some (painted, hints), Scroll direction, [] when phys_equal b painted ->
       browser_result session b (Browser.scroll ~hints b d ~x ~y ~direction) ~exit
     | _ -> Effect.Ignore)
  | Some dimensions when Option.is_some session.host.menu ->
    (match (kind : Event.mouse_kind), mods with
     | Left, [] ->
       Option.value_map (Host_view.menu_pointer session.host dimensions ~x ~y)
         ~default:Effect.Ignore ~f:(fun input -> modal_input session input ~exit)
     | Scroll direction, [] when not session.host.paste ->
       (match Host_view.menu_hit session.host dimensions ~x ~y with
        | Some (`Chrome | `Choice _) ->
          modal_input session (match direction with `Up -> Previous | `Down -> Next) ~exit
        | _ -> Effect.Ignore)
     | _ -> Effect.Ignore)
  | Some _
    when Option.is_some session.artifact_view
         && Option.is_some session.host.registry
         && not session.show_connection_details ->
    let view = Option.value_exn session.artifact_view in
    let viewport = artifact_viewport session view in
    (match (kind : Event.mouse_kind), mods with
     | Scroll direction, [] ->
       let delta = match direction with `Up -> -3 | `Down -> 3 in
       Artifact_view.Path_text.set_scroll view.viewport viewport (viewport.scroll + delta)
     | _ -> ());
    Effect.Ignore
  | Some dimensions
    when pointer_captured session
         || x < 0
         || y < 0
         || x >= dimensions.width
         || y >= dimensions.height -> Effect.Ignore
  | Some dimensions ->
    (match (kind : Event.mouse_kind), mods with
     | Scroll direction, [ Event.Modifier.Ctrl ] ->
       navigate
         Tab
         (match direction with
           | `Up -> [ Shift ]
           | `Down -> [])
     | Right, [] ->
       (match
          Host_view.selector_context_at
            (displayed_host session) (host_data session) dimensions ~x ~y
        with
        | None -> Effect.Ignore
        | Some (tile, entry) ->
          (* Bind the browse cursor before the menu captures its catalog and workspace. *)
          let local = Host.local session.host tile.id in
          session.host
          <- Host.set_local
               { session.host with focus = Some tile.id }
               tile.id
               { local with cursor = Some (Host_view.selector_cursor entry) };
          modal_input session (Open_menu Actions_menu) ~exit)
     | (Left | Scroll _), [] ->
       let trigger =
         match kind with
         | Left ->
           Host_view.menu_trigger_at (displayed_host session) (host_data session) dimensions ~x ~y
         | _ -> None
       in
       (match trigger with
        | Some `Project -> modal_input session (Open_menu Project_menu) ~exit
        | None ->
           (match
              Host_view.pointer_hit ?editor_companion (displayed_host session) dimensions ~x ~y
            with
           | None -> Effect.Ignore
           | Some (tile, body) ->
             (match kind with
              | Left ->
                Option.iter body ~f:(fun (column, row) ->
                  select_pointer_row session tile dimensions ~column ~row);
                 (* Switching tabs restores the destination's focus. *)
                 if Option.equal Workspace.Workspace_id.equal session.host.active (Some tile.workspace)
                 then (
                    let host =
                      { session.host with focus = Some tile.id; workspace_browse = None }
                    in
                   clear_waveform_on_navigation session host;
                   session.host <- host);
                Effect.Ignore
              | Scroll direction
                when Option.exists session.host.focus ~f:(Workspace.Tile_id.equal tile.id) ->
                navigate (ASCII (match direction with `Down -> 'j' | `Up -> 'k')) []
              | _ -> Effect.Ignore)))
     | _ -> Effect.Ignore)
;;

let tui
  ?on_entry
  session
  ~terminal
  ~no_mouse
  ~exit
  ~dimensions
  (mounts : Editor_workspace.mounts)
  editors
  (local_ graph)
  =
  let open Bonsai_term in
  let open Bonsai.Let_syntax in
  (* Session navigation is currently mutable. Give those mutations a reactive invalidation
     edge instead of waiting for the display clock to repaint. The clock below remains for
     time-dependent displays, not input acknowledgement. *)
  let revision, update_revision = Bonsai.state' 0 graph in
  let write_to_tty = Expert.Write_to_tty.write_string_to_tty graph in
  let invalidate update = update (fun revision -> revision + 1) in
  let editor_for session (editors : Cobalt_hosted.t Int.Map.t) =
    Option.bind session.editor.key ~f:(Map.find editors)
  in
  let editor_active session =
    Option.exists (Host.active session.host) ~f:Host.editor_workspace
  in
  let origin_workspace session =
    Option.bind session.host.registry ~f:(fun registry ->
      let others = Workspace.open_workspaces registry |> List.filter ~f:(Fn.non Host.editor_workspace) in
      match session.editor.origin with
      | Some origin when Workspace.Session_id.equal origin.registry registry.session_id
                         && Workspace.is_workspace_open registry origin.workspace ->
        Some origin.workspace
      | _ ->
        Option.first_some
          (List.find others ~f:(fun w -> Option.equal String.equal w.preset (Some "overview")))
          (List.hd others)
        |> Option.map ~f:(fun w -> w.id))
  in
  let back session =
    Editor_workspace.cancel session.editor;
    Option.iter (origin_workspace session) ~f:(activate_workspace session)
  in
  let companion session =
    if not (editor_active session)
    then None
    else
      Option.bind (origin_workspace session) ~f:(fun origin ->
        let host = Host.switch session.host origin in
        let tile =
          match Host.focused host with
          | Some tile when not (String.equal tile.kind "workspace-tabs") -> Some tile
          | _ ->
            List.find (Host.tiles host) ~f:(fun tile ->
              testing_catalog_tile tile || String.equal tile.kind "live-status")
        in
        Option.map tile ~f:(fun tile -> { host with focus = Some tile.id }, tile))
  in
  let host_modal session =
    let host = session.host in
    Option.is_some host.quit_selection
    || Option.is_some host.palette || Option.is_some host.menu || Option.is_some session.browser
    || Option.is_some (share_wizard session)
    || host.editing_filter || host.paste || Option.is_some host.inspection_paste
  in
  let modal session = terminal_visible session || host_modal session in
  let workspace_layer session =
    not (session.show_connection_details || session.waveform_visible)
    && Option.is_none session.hierarchy_view && Option.is_none session.artifact_view
  in
  let hosted_body session dimensions origin ~f =
    if editor_active session && workspace_layer session
    then
      Host_view.hosted_body ?editor_companion:origin
        (displayed_host session) dimensions ~f
    else None
  in
  let visible_companion session dimensions companion =
    Option.bind companion ~f:(fun (host, (origin : Workspace.Tile.t)) ->
      Option.map
        (hosted_body session dimensions companion ~f:(fun tile ->
           Workspace.Tile_id.equal tile.id origin.id))
        ~f:(fun (_, body) -> host, origin, body))
  in
  let editor_tile_focused session =
    Option.exists (Host.focused session.host) ~f:(fun tile -> Host.editor_kind tile.kind)
  in
  let companion_focused session dimensions origin =
    session.editor.companion_focused
    && editor_tile_focused session
    && Option.is_some (visible_companion session dimensions origin)
  in
  let placement session dimensions origin : Editor_workspace.placement option =
    Option.bind session.editor.key ~f:(fun key ->
      Option.map (hosted_body session dimensions origin ~f:(fun tile -> Host.editor_kind tile.kind))
        ~f:(fun (tile, bounds) ->
          { Editor_workspace.key; bounds
          ; focused =
              not (modal session || companion_focused session dimensions origin)
              && Option.equal Workspace.Tile_id.equal session.host.focus (Some tile.id)
          }))
  in
  let focus_editor session =
    session.editor.companion_focused <- false;
    Option.iter (List.find (Host.tiles session.host) ~f:(fun tile -> Host.editor_kind tile.kind))
      ~f:(fun tile ->
        session.host <- { session.host with focus = Some tile.id; workspace_browse = None })
  in
  let report_editor_error ?relative_path session error =
    let path = Option.value_map relative_path ~default:"" ~f:(fun path ->
      Artifact_view.safe path ^ " — ")
    in
    session.host
    <- { session.host with
         notice = "Cannot open in Editor: " ^ path ^ (Error.to_string_hum error |> Artifact_view.safe)
        }
  in
  let config_warned = ref false in
  let editor_config_notice (entry : Editor_workspace.mount) =
    if !config_warned
    then None
    else
      Option.map entry.config_warning ~f:(fun error ->
        config_warned := true;
        "Using default Editor configuration: " ^ Artifact_view.safe (Error.to_string_hum error))
  in
  let report_editor_config session entry =
    match editor_config_notice entry with
    | None -> `Idle
    | Some notice ->
      session.host <- { session.host with notice };
      `Changed
  in
  let poll =
    Bonsai.map2 session update_revision ~f:(fun session update ->
      Effect.bind
        (Effect.of_deferred_thunk (fun () -> refresh session))
        ~f:(fun () -> invalidate update))
  in
  Bonsai.Clock.every
    ~when_to_start_next_effect:`Wait_period_after_previous_effect_finishes_blocking
    ~trigger_on_activate:true
    (Bonsai.return (Time_ns.Span.of_ms 500.))
    poll
    graph;
  (* Do not wait on the Updates/ASIC lanes to project an already known VCD. *)
  let waveforms_idle =
    Bonsai.map session ~f:(fun session ->
      Effect.of_deferred_thunk (fun () ->
        prepare_idle_waveforms session;
        Deferred.unit))
  in
  Bonsai.Clock.every
    ~when_to_start_next_effect:`Wait_period_after_previous_effect_finishes_blocking
    (Bonsai.return (Time_ns.Span.of_ms 500.))
    waveforms_idle
    graph;
  let display =
    Bonsai.map3
      (Bonsai.both session dimensions)
      (Bonsai.Clock.approx_now ~tick_every:(Time_ns.Span.of_ms 100.) graph)
      revision
      ~f:(fun (session, (dimensions : Dimensions.t)) now revision ->
        let animate =
          (not (Appearance.Icons.equal session.host.appearance.icons None_))
          && Option.is_some session.host.registry
          && Option.is_none session.hierarchy_view
          && Option.is_none session.artifact_view
          && (not session.show_connection_details)
          && dimensions.width >= minimum_width
          && dimensions.height >= minimum_height
        in
        (* Preserve both invalidation tokens through to rendering. With mutable session
           state, unchanged dimensions/gating do not mean an unchanged view. *)
        dimensions, animate, now, revision)
  in
  let animate = Bonsai.map display ~f:(fun (_, animate, _, _) -> animate) in
  (* One native pair for the client. Animation only invalidates the view; provider refresh
     remains exclusively on the independent polling edge above. *)
  let indicator_frames =
    match%sub animate with
    | false -> Bonsai.return None
    | true ->
      let dot = Bonsai_term_spinner.component ~kind:Dot graph in
      let line = Bonsai_term_spinner.component ~kind:Line graph in
      let%arr dot and line in
      Some { Indicator.dot; line }
  in
  let allocated_editor = Bonsai.Expert.Var.value mounts.selected in
  let view =
    let%arr dimensions, _, now, _revision = display
    and indicator_frames and session and editors and allocated_editor
    and _terminal_revision = Shared_terminal.revision terminal in
    let appearance = Host.effective_appearance session.host in
    let origin = companion session in
    session.painted_editor <- None;
    let extra_pane (tile : Workspace.Tile.t) ~width ~height =
      if Host.editor_kind tile.kind && editor_active session
      then
        let notice text = Host_view.lines ~appearance ~width ~height [ text ] in
        Some
          (match editor_project session, editor_for session editors with
           | None, _ -> notice "Embedded editing requires a local Silver project."
           | Some _, Some editor when not editor.closed ->
             let painted = placement session dimensions origin in
             (* Do not forward pointer hits into a Cobalt view which still has
                the preceding frame's allocation during a resize. *)
             if Option.equal Editor_workspace.equal_placement painted allocated_editor
             then session.painted_editor <- painted;
             Host_view.box ~width ~height editor.view
           | Some _, _ -> notice "Opening project in Cobalt…")
      else None
    in
    let terminal_overlay background =
      if not (terminal_visible session)
      then background
      else (
        let { Shared_terminal.x; y; dimensions = _ } =
          Shared_terminal.geometry terminal ~dimensions
        in
        match Shared_terminal.render terminal ~dimensions with
        | None -> background
        | Some overlay -> View.zcat [ View.pad ~l:x ~t:y overlay; background ])
    in
    render ~now ?indicator_frames ~extra_pane ~terminal_overlay
      ?editor_companion:origin
      ~editor_companion_focused:(companion_focused session dimensions origin) session dimensions
  in
  Bonsai.Edge.after_display
    (let%arr session and dimensions in
     Effect.of_thunk (fun () ->
       sync_terminal_workspace session;
       if terminal_visible session
       then Shared_terminal.resize terminal ~dimensions))
    graph;
  Bonsai.Edge.after_display
    (let%arr session and editors and dimensions and update_revision in
     let%bind.Effect next =
       Effect.of_thunk (fun () ->
         let owner = session.editor in
         let current = editor_for session editors in
         let active_project = editor_project session in
         let bound = Editor_workspace.binding mounts owner in
         match bound, current with
         | Some bound, Some editor
           when editor.closed
                || not (Option.exists active_project ~f:(Editor_workspace.equal_project bound.project)) ->
           owner.key <- None;
           if editor_active session then back session;
           Editor_workspace.place mounts None;
           `Release (bound.key, editor)
         | _ ->
            Editor_workspace.place ~appearance:(Host.effective_appearance session.host)
              mounts (placement session dimensions (companion session));
           (match owner.pending with
            | None ->
               (match active_project, bound with
                | Some project, None when editor_active session ->
                  (match Editor_workspace.mount mounts owner project with
                   | Ok entry -> report_editor_config session entry
                   | Error error ->
                     back session;
                     report_editor_error session error;
                     `Changed)
                | _, Some entry when editor_active session -> report_editor_config session entry
               | _ -> `Idle)
            | Some _ when session.host.paste || Option.is_some session.host.inspection_paste ->
              `Idle
            | Some (token, revision, _)
              when not (phys_equal token owner.intent) || revision <> session.navigation_revision ->
              owner.pending <- None;
              `Idle
            | Some (token, revision, target) ->
              let relative_path =
                match target with
                | Editor_workspace.Location location -> location.relative_path
                | Directory path -> path
              in
              let request =
                let open Or_error.Let_syntax in
                let%bind project =
                  Result.of_option active_project
                    ~error:(Error.of_string "Embedded editing requires a local Silver project")
                in
                let%bind request =
                  match target with
                  | Location location ->
                    Or_error.map (Editor_workspace.request ~project location) ~f:(fun request ->
                      `Location request)
                  | Directory path ->
                    if Browser.local_directory ~root:project.root path
                    then Ok (`Directory (Filename.concat project.root path))
                    else Or_error.error_string "Local project directory is unavailable"
                in
                let%map entry = Editor_workspace.mount mounts owner project in
                entry, request
              in
              (match request with
               | Error error ->
                 owner.pending <- None;
                  report_editor_error ~relative_path session error;
                 `Changed
               | Ok (entry, request) ->
                 (match Map.find editors entry.key with
                  | None -> `Idle (* The new graph slot stabilizes in the next frame. *)
                  | Some editor ->
                    owner.pending <- None;
                    `Open (token, revision, entry, request, editor, relative_path)))))
     in
     match next with
     | `Idle -> Effect.Ignore
     | `Changed -> invalidate update_revision
     | `Release (key, editor) ->
       Effect.Many
         [ invalidate update_revision
         ; Editor_workspace.release mounts key editor
         ; Effect.of_deferred_thunk (fun () -> save_navigation_preferences session)
         ]
      | `Open (token, revision, entry, request, editor, relative_path) ->
       let%bind.Effect result =
         match request with
         | `Directory path -> editor.open_directory path
         | `Location request ->
           let%map.Effect result = editor.open_location request in
           Result.map_error (Result.map result ~f:(fun _ -> ()))
             ~f:Cobalt_hosted.Open_location.to_error
       in
       let current () =
         phys_equal token session.editor.intent
         && revision = session.navigation_revision
         && not (modal session)
       in
       if not (current ()) then Effect.Ignore
       else
         (match result with
          | Error error ->
            report_editor_error ~relative_path session error;
            invalidate update_revision
          | Ok _ ->
            let id = Workspace.Editor.workspace_id in
            let select () =
              if current ()
              then (
                 activate_workspace session id;
                 focus_editor session;
                 let notice = Option.value (editor_config_notice entry) ~default:"" in
                 session.host <- { session.host with notice })
            in
            let%bind.Effect () =
              Effect.of_deferred_thunk (fun () ->
                (match session.host.registry with
                 | Some registry when Workspace.is_workspace_open registry id ->
                   select ();
                   Deferred.unit
                 | Some registry when List.exists registry.workspaces ~f:Host.editor_workspace ->
                   mutate_workspace session ~current (Reopen_workspace id)
                     ~on_snapshot:(fun snapshot ->
                       if Workspace.is_workspace_open snapshot id then select ())
                 | _ ->
                   session.host <- { session.host with notice = "Editor workspace is not available" };
                   Deferred.unit)
                >>= fun () -> save_navigation_preferences session)
            in
            invalidate update_revision))
    graph;
  let declaration_key session event ~exit =
    let host = session.host in
    let prefix = session.editor.prefix in
    session.editor.prefix <- None;
    if Option.is_some host.palette || Option.is_some host.menu || Option.is_some session.browser
       || host.paste || host.editing_filter || host.prefix > 0 || Option.is_some host.inspection_paste
       || session.waveform_visible || session.show_connection_details
       || Option.is_some session.hierarchy_view || Option.is_some session.artifact_view
    then None
    else (
      match Host.focused host, event with
      | Some tile, Event.Key_press { key; mods = [] } when testing_catalog_tile tile ->
        if key_is 'g' key
        then (
          session.editor.prefix <- Some tile.id;
          Some Effect.Ignore)
        else if key_is 'd' key && Option.exists prefix ~f:(Workspace.Tile_id.equal tile.id)
        then
          Some (match Host.capture host, declaration_command session with
            | Some capture, Some command -> execute_host session capture command.action ~exit
            | _ -> Effect.Ignore)
        else None
      | _ -> None)
  in
  let handle_keyboard session (event : Event.t) =
    if Host.is_interrupt event
    then exit ()
    else if Option.is_some session.host.quit_selection
    then
      let input =
        match event with
        | Key_press { key = Arrow `Left; mods = [] } -> Some Host.Previous
        | Key_press { key = Arrow `Right; mods = [] } -> Some Host.Next
        | _ -> Host.decode_event event
      in
      Option.value_map input ~default:Effect.Ignore ~f:(fun input ->
        quit_input session input ~exit)
    else if Option.is_some (share_wizard session)
    then share_wizard_key session event
    else if Option.is_none session.host.registry
            && Option.is_none session.opened
            && Poly.equal (Host.decode_event event) (Some (Host.Open_menu Project_menu))
    then begin_share_wizard session
    else if Host.has_theme_picker session.host
    then
      if retire_stale_browser session
      then Effect.Ignore
      else
        Option.value_map (Host.decode_theme_event event) ~default:Effect.Ignore ~f:(fun input ->
          modal_input session input ~exit)
    else if Option.is_some session.host.menu || Option.is_some session.browser
    then host_handler session event ~exit |> Option.value ~default:Effect.Ignore
    else if match event with
            | Key_press { key = Function 8; mods = [] } -> true
            | _ -> false
    then (
      clear_waveform_transients session;
      session.show_connection_details <- not session.show_connection_details;
      session.connection_details_scroll <- 0;
      Effect.Ignore)
    else if match event with
            | Key_press { key = Function 9; mods = [] } -> true
            | _ -> false
    then (
      clear_waveform_transients session;
      Export_clipboard.retry session.export_clipboard ~notice:(fun notice ->
        session.host <- { session.host with notice });
      Effect.Ignore)
    else if Option.is_some session.artifact_view
            && Option.is_some session.host.registry
            && not session.show_connection_details
    then (
      let view = Option.value_exn session.artifact_view in
      let viewport = artifact_viewport session view in
      let set_scroll = Artifact_view.Path_text.set_scroll view.viewport viewport in
      let scroll delta = set_scroll (viewport.scroll + delta) in
      match view.bundle with
      | Some bundle ->
        let open Artifact_view.Bundle in
        let dimensions = Option.value_exn session.last_dimensions in
        let layout =
          layout
            ~appearance:(Host.effective_appearance session.host)
            ~width:dimensions.width
            ~height:dimensions.height
        in
        let capacity =
          match bundle.focus with Files -> Int.max 1 (files_capacity layout)
          | Preview -> Int.max 1 viewport.visible
        in
        let current = match bundle.focus with Files -> bundle.index | Preview -> viewport.scroll in
        let move offset =
          match bundle.focus with
          | Preview -> bundle.search_match <- None; set_scroll offset; Effect.Ignore
          | Files ->
            let index = Int.clamp_exn offset ~min:0 ~max:(Array.length bundle.artifacts - 1) in
            if index = bundle.index then Effect.Ignore
            else (
              bundle.index <- index;
              bundle.generation <- bundle.generation + 1;
              bundle.loading <- true;
              bundle.error <- None;
              view.artifact <- selected bundle;
              view.content <- "";
              view.truncated <- false;
              view.viewport <- Artifact_view.Path_text.create "";
              bundle.search_query <- "";
              bundle.search_notice <- None;
              bundle.search_match <- None;
              Effect.of_deferred_thunk (fun () -> load_bundle_artifact session view bundle))
        in
        let focus next =
          bundle.focus <- next;
          bundle.awaiting_g <- false;
          Effect.Ignore
        in
        let find ~direction ~include_current =
          let count = Array.length viewport.rows in
          let query = String.lowercase bundle.search_query in
          let start =
            Option.value (match_index bundle viewport) ~default:viewport.scroll
            |> Int.clamp_exn ~min:0 ~max:(Int.max 0 (count - 1))
          in
          let match_index =
            if count = 0 || String.is_empty query then None
            else
              List.range 0 count
              |> List.find_map ~f:(fun i ->
                let step = if include_current then i else i + 1 in
                let index = (start + (direction * step) + count) % count in
                if String.is_substring (String.lowercase viewport.rows.(index)) ~substring:query
                then Some index else None)
          in
          (match match_index with
           | Some index ->
             set_scroll index;
             bundle.search_match <- Some (viewport.rows, index);
             bundle.search_notice <- Some ("/" ^ bundle.search_query)
           | None -> bundle.search_notice <- Some ("No match: " ^ bundle.search_query));
          Effect.Ignore
        in
        (match bundle.search_edit with
         | Some query ->
           (match Host.decode_event event with
            | Some Escape ->
              bundle.search_edit <- None; Effect.Ignore
            | Some Enter ->
              bundle.search_edit <- None;
              bundle.search_query <- query;
              bundle.search_match <- None;
              find ~direction:1 ~include_current:true
            | Some (Character c) when Char.is_print c ->
              bundle.search_edit <- Some (query ^ String.of_char c); Effect.Ignore
            | Some (Text text) ->
              bundle.search_edit <- Some (query ^ text); Effect.Ignore
            | Some Clear_filter ->
              bundle.search_edit <- Some ""; Effect.Ignore
            | _ ->
              Option.iter (Terminal_presentation.Text_edit.edit_key event) ~f:(fun key ->
                bundle.search_edit <- Some (Terminal_presentation.Text_edit.apply key query));
              Effect.Ignore)
         | None ->
           let pending_g = bundle.awaiting_g in
           bundle.awaiting_g <- false;
           bundle.search_notice <- None;
           match event with
           | Key_press { key = Escape; mods = [] } ->
             session.artifact_view <- None; Effect.Ignore
           | Key_press { key = Tab; mods = ([] | [ Shift ]) } ->
             focus (match bundle.focus with Files -> Preview | Preview -> Files)
           | _ when Poly.equal (Host.decode_event event) (Some Host.Enter) -> focus Preview
           | Key_press { key = Arrow `Left; mods = [] } -> focus Files
           | Key_press { key = Arrow `Right; mods = [] } -> focus Preview
           | Key_press { key; mods = [] } when key_is 'h' key -> focus Files
           | Key_press { key; mods = [] } when key_is 'l' key -> focus Preview
           | Key_press { key = Arrow `Up; mods = [] } -> move (current - 1)
           | Key_press { key = Arrow `Down; mods = [] } -> move (current + 1)
           | Key_press { key = Page `Up; mods = [] } -> move (current - capacity)
           | Key_press { key = Page `Down; mods = [] } -> move (current + capacity)
           | Key_press { key = Home; mods = [] } -> move 0
           | Key_press { key = End; mods = [] } -> move Int.max_value
           | Key_press { key; mods = [] } when key_is 'j' key -> move (current + 1)
           | Key_press { key; mods = [] } when key_is 'k' key -> move (current - 1)
           | Key_press { key; mods = [ Ctrl ] } when key_is 'd' key || key_is 'D' key ->
             move (current + Int.max 1 (capacity / 2))
           | Key_press { key; mods = [ Ctrl ] } when key_is 'u' key || key_is 'U' key ->
             move (current - Int.max 1 (capacity / 2))
           | Key_press { key; mods = [] } when key_is 'g' key ->
             if pending_g then move 0 else (bundle.awaiting_g <- true; Effect.Ignore)
           | Key_press { key; mods = [] } when key_is 'G' key -> move Int.max_value
           | Key_press { key; mods = [ Shift ] } when key_is 'g' key || key_is 'G' key ->
             move Int.max_value
           | Key_press { key; mods = [] } when key_is '/' key && Poly.equal bundle.focus Preview ->
             bundle.search_edit <- Some ""; Effect.Ignore
           | Key_press { key; mods = [] } when key_is 'n' key && Poly.equal bundle.focus Preview ->
             find ~direction:1 ~include_current:false
           | Key_press { key; mods = [] } when key_is 'N' key && Poly.equal bundle.focus Preview ->
             find ~direction:(-1) ~include_current:false
           | Key_press { key; mods = [ Shift ] }
             when (key_is 'n' key || key_is 'N' key) && Poly.equal bundle.focus Preview ->
             find ~direction:(-1) ~include_current:false
           | Key_press { key; mods = [] } when key_is 'p' key && Poly.equal bundle.focus Preview ->
             (* The match row indexes the old layout; [match_index] drops it. *)
             ignore (Artifact_view.Path_text.toggle_format view.viewport : bool);
             Effect.Ignore
           | _ -> Effect.Ignore)
      | None ->
      (match event with
       | Key_press { key = Escape; mods = [] } -> session.artifact_view <- None
       | Key_press { key = Arrow `Up; mods = [] } -> scroll (-1)
       | Key_press { key = Arrow `Down; mods = [] } -> scroll 1
       | Key_press { key = Page `Up; mods = [] } -> scroll (-viewport.visible)
       | Key_press { key = Page `Down; mods = [] } -> scroll viewport.visible
       | Key_press { key = Home; mods = [] } -> set_scroll 0
       | Key_press { key = End; mods = [] } -> set_scroll viewport.maximum
       | Key_press { key; mods = [] } when key_is 'j' key -> scroll 1
       | Key_press { key; mods = [] } when key_is 'k' key -> scroll (-1)
       | Key_press { key; mods = [] } when key_is 'p' key ->
         ignore (Artifact_view.Path_text.toggle_format view.viewport : bool)
       | _ -> ());
      Effect.Ignore)
    else if Option.is_some session.artifact_view
            && Option.exists (Host.decode_event event) ~f:(function
              | Host.Escape -> true
              | _ -> false)
    then (
      session.artifact_view <- None;
      Effect.Ignore)
    else (
      let hosted =
        match declaration_key session event ~exit with
        | Some _ as handled -> handled
        | None when (not session.show_connection_details)
           && (session.waveform_visible
               || (Option.is_some session.host.registry
                   && Option.is_none session.hierarchy_view
                   && Option.is_none session.artifact_view))
          -> host_handler session event ~exit
        | None -> None
      in
      match hosted with
      | Some effect -> effect
      | None ->
        (match event with
          | Key_press { key; mods = [] } when key_is 'q' key -> request_quit session ~exit
          | Key_press { key; mods = [] } when key_is 'Q' key -> exit ()
          | Key_press { key; mods = [ Shift ] } when key_is 'q' key || key_is 'Q' key ->
            exit ()
         | Key_press { key; mods = [ Ctrl ] } when key_is 'c' key || key_is 'C' key ->
           exit ()
         | Key_press { key; mods = [] } when key_is 'b' key ->
           Effect.of_deferred_thunk (fun () -> submit session `Build)
         | Key_press { key; mods = [] } when key_is 't' key ->
           Effect.of_deferred_thunk (fun () -> submit session `Test)
         | Key_press { key; mods = [] } when key_is 'c' key ->
           Effect.of_deferred_thunk (fun () -> cancel_selected session)
         | Key_press { key; mods = [] } when key_is 'i' key ->
           Effect.of_deferred_thunk (fun () -> refresh_integration session)
         | Key_press { key; mods = [] } when key_is 'n' key ->
           cycle_target session;
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is 'm' key ->
           cycle_configuration session;
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is 'g' key ->
           Effect.of_deferred_thunk (fun () -> generate_rtl session)
         | Key_press { key; mods = [] } when key_is 'a' key ->
           cycle_artifact session;
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is 'v' key ->
           Effect.of_deferred_thunk (fun () -> inspect_artifact session)
         | Key_press { key; mods = [] } when key_is 'h' key ->
           Effect.of_deferred_thunk (fun () -> inspect_hierarchy session)
         | Key_press { key; mods = [] } when key_is 'u' key ->
           move_hierarchy_selection session (-1);
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is 'o' key ->
           move_hierarchy_selection session 1;
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is 'e' key ->
           toggle_hierarchy_expansion session;
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is 'j' key ->
           let count = List.length (project_jobs session) in
           session.selected <- Int.min (Int.max 0 (count - 1)) (session.selected + 1);
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is 'k' key ->
           session.selected <- Int.max 0 (session.selected - 1);
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is 'd' key ->
           session.show_connection_details <- not session.show_connection_details;
           session.connection_details_scroll <- 0;
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is '[' key ->
           if session.show_connection_details
           then
             session.connection_details_scroll
             <- Int.max 0 (session.connection_details_scroll - 1)
           else
             Option.iter session.hierarchy_view ~f:(fun view ->
               view.pane_scroll <- Int.max 0 (view.pane_scroll - 1));
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is ']' key ->
           if session.show_connection_details
           then session.connection_details_scroll <- session.connection_details_scroll + 1
           else
             Option.iter session.hierarchy_view ~f:(fun view ->
               view.pane_scroll <- view.pane_scroll + 1);
           Effect.Ignore
         | Key_press { key; mods = [] } when key_is 'r' key ->
           Effect.of_deferred_thunk (fun () -> reconnect session)
         | _ -> Effect.Ignore))
  in
  let publish session ~update ~write previous effect =
    let active, focus, selections = Host.navigation_input_changes previous session.host in
    if active || Option.is_some focus
    then session.navigation_revision <- session.navigation_revision + 1;
    Option.iter focus ~f:(fun id ->
      if not (List.mem session.navigation_focus_touched id ~equal:String.equal)
      then session.navigation_focus_touched <- id :: session.navigation_focus_touched);
    let touched id =
      if not (List.mem session.navigation_touched id ~equal:String.equal)
      then session.navigation_touched <- id :: session.navigation_touched;
      session.host <- Host.cancel_navigation_timing session.host id
    in
    List.iter selections ~f:touched;
    (* Publish local state immediately; publish any deferred response when it completes
       too. Do not await a provider/HTTP read before local feedback. *)
    Effect.Many
      [ invalidate update
      ; Effect.bind effect ~f:(fun () ->
          Effect.bind
            (Export_clipboard.flush
               session.export_clipboard
               ~enabled:(not (Option.exists (Sys.getenv "TERM") ~f:(String.equal "dumb")))
               ~write)
            ~f:(fun () ->
              Effect.bind
                (Effect.of_deferred_thunk (fun () -> save_navigation_preferences session))
                ~f:(fun () -> invalidate update)))
      ]
  in
  let publish_with_entry session ~update ~write ~on_entry previous effect =
    sync_terminal_workspace session;
    let effect = publish session ~update ~write previous effect in
    match session.project_entry with
    | None -> effect
    | Some mode ->
      session.project_entry <- None;
      hide_terminal session;
      Editor_workspace.cancel session.editor;
      Editor_workspace.place mounts None;
      session.painted_editor <- None;
      Effect.Many [ effect; on_entry session mode ]
  in
  let on_entry =
    Option.value on_entry ~default:(Bonsai.return (fun _ _ -> Effect.Ignore))
  in
  let command_snapshot = ref None in
  let refresh_editor_commands session ~dimensions ~update_revision ~write_to_tty ~on_entry =
    let context =
      let origin = companion session in
      match Editor_workspace.binding mounts session.editor, placement session dimensions origin with
      | Some entry, Some { focused = true; _ } ->
        Option.map (Host.capture_global_palette session.host ~commands:(host_catalog session))
          ~f:(fun palette -> entry, palette)
      | _ -> None
    in
    match context with
    | None -> command_snapshot := None
    | Some (entry, palette) ->
      let captured = palette.capture in
      let client = session.client in
      let navigation_revision = session.navigation_revision in
      let still_focused () =
        Option.equal Int.equal session.editor.key (Some entry.key)
        && not (modal session)
        && workspace_layer session
        && Option.exists (editor_project session) ~f:(Editor_workspace.equal_project entry.project)
        && Option.exists (placement session dimensions (companion session)) ~f:(fun pane ->
          pane.focused && pane.key = entry.key)
      in
      entry.clipboard_notice <- (fun notice ->
        Effect.lazy_ (lazy (
          if not (still_focused ())
          then Effect.Ignore
          else (
            session.host <- { session.host with notice };
            invalidate update_revision))));
      (* Cobalt owns recognizing this chord in the focused editor, so typing
         and paste are interpreted by its mode, not by a second Silver parser. *)
      entry.toggle_terminal <- (fun number ->
        Effect.lazy_ (lazy (
          if not (still_focused ()
                  && phys_equal client session.client
                  && navigation_revision = session.navigation_revision
                  && Option.equal Dimensions.equal session.last_dimensions (Some dimensions))
          then Effect.Ignore
          else (
            let previous = session.host in
            terminal_action session ~dimensions (`Toggle number);
            publish_with_entry session ~update:update_revision ~write:write_to_tty
              ~on_entry previous Effect.Ignore))));
      (* Cobalt freezes the visible rows when opening the palette. A row's opaque
         ID only survives a refresh if its captured action and target survive. *)
      let previous =
        match !command_snapshot with
        | Some (key, before, navigation, capture, commands)
          when key = entry.key && phys_equal before client && navigation = navigation_revision
               && Poly.equal capture captured ->
          commands
        | _ -> String.Map.empty
      in
      let commands, rows, actions =
        List.fold palette.commands ~init:(String.Map.empty, [], String.Map.empty)
          ~f:(fun (commands, rows, actions) (command : Host.command) ->
            if Map.mem commands command.id then commands, rows, actions
            else
              let id =
                match Map.find previous command.id with
                | Some (id, old)
                  when (try Poly.equal old command with Invalid_argument _ -> false) -> id
                | _ ->
                  entry.command_generation <- entry.command_generation + 1;
                  "silver." ^ Int.to_string entry.command_generation
              in
              let row : Cobalt_hosted.Host_command.t =
                { id
                ; title = "Silver: " ^ command.title
                ; aliases = command.exact_queries @ [ command.title; command.aliases; command.id ]
                }
              in
              Map.set commands ~key:command.id ~data:(id, command),
              row :: rows,
              Map.set actions ~key:id ~data:command)
      in
      command_snapshot := Some (entry.key, client, navigation_revision, captured, commands);
      let rows = List.rev rows in
      if not (Poly.equal rows (Bonsai.Expert.Var.get entry.commands))
      then Bonsai.Expert.Var.set entry.commands rows;
      let dispatch id =
        let previous = session.host in
        let stale = "Command target changed; reopen palette" in
        let reject reason =
          session.host <- { session.host with notice = reason };
          Effect.Ignore
        in
        let effect =
          if not (still_focused ())
          then Effect.Ignore
          else if not (phys_equal client session.client)
                  || navigation_revision <> session.navigation_revision
          then reject stale
          else
            match Map.find actions id with
            | None -> reject stale
            | Some command ->
              (match Host.resolve_command session.host captured command with
               | Error `Stale -> reject stale
               | Error (`Unavailable reason) -> reject reason
               | Ok action ->
                 session.host <- { session.host with prefix = 0 };
                 execute_host session captured action ~exit)
        in
        publish_with_entry session ~update:update_revision ~write:write_to_tty
          ~on_entry previous effect
      in
      entry.select_command <- (fun id -> Effect.lazy_ (lazy (dispatch id)))
  in
  let command_refresh = ref None in
  Bonsai.Edge.after_display
    (let%arr session and dimensions and revision and update_revision and write_to_tty and on_entry in
     Effect.of_thunk (fun () ->
       let stamp = session.editor.key, revision, dimensions in
       if not (Option.equal Poly.equal !command_refresh (Some stamp))
       then (
         command_refresh := Some stamp;
         refresh_editor_commands session ~dimensions ~update_revision ~write_to_tty ~on_entry)))
    graph;
  let retain_companion_browse session (projected : Host.t) =
    (* Preserve the real origin tile's browse state without switching the
       active workspace or restoring its focus, menus or action captures. *)
    session.host <- { session.host with testing = projected.testing; locals = projected.locals }
  in
  let companion_move session host tile delta =
    if Host.resource_pane tile.Workspace.Tile.kind
    then
      Option.iter
        (Host.route_resource_input host tile ~asic:session.asic (Move delta))
        ~f:(fun (projected, _, operation) ->
          if Option.is_none operation then retain_companion_browse session projected)
    else (
      let input = if delta < 0 then Host.Previous else Host.Next in
      let projected, effect = Host.input host input ~commands:[] in
      match effect with
      | Host.No_effect -> retain_companion_browse session projected
      | _ -> ())
  in
  (* Match standalone Cobalt's inter-key timeout. *)
  let prefix_wait = Time_ns.Span.of_ms 200. in
  let flush_terminal_prefix session pending =
    if Option.exists session.terminal_prefix ~f:(phys_equal pending)
    then (
      session.terminal_prefix <- None;
      if terminal_visible session
         && Option.exists session.terminal_workspace ~f:(phys_equal pending.owner)
         && not (host_modal session || Shared_terminal.is_pasting terminal)
      then List.iter (List.rev pending.reversed_keys) ~f:(Shared_terminal.input terminal))
  in
  let buffer_terminal_prefix session owner reversed_keys =
    let pending =
      { owner; reversed_keys; deadline = Time_ns.add (Time_ns.now ()) prefix_wait }
    in
    session.terminal_prefix <- Some pending;
    (* A new key, selection, or workspace supersedes the timer. No callback
       can deliver bytes into the next owner, even if the same shell reopens. *)
    don't_wait_for
      (Deferred.map (Clock_ns.after prefix_wait) ~f:(fun () ->
         flush_terminal_prefix session pending))
  in
  let rec route_terminal_key session event ~send ~publish ~toggle =
    Option.iter session.terminal_prefix ~f:(fun pending ->
      if Time_ns.(now () >= pending.deadline) then flush_terminal_prefix session pending);
    let plain char =
      match event with
      | Event.Key_press { key; mods = [] } -> key_is char key
      | _ -> false
    in
    match session.terminal_prefix, session.terminal_workspace with
    | None, Some owner when plain ' ' ->
      buffer_terminal_prefix session owner [ event ];
      Effect.Ignore
    | Some { reversed_keys = [ _ ]; _ }, _ when plain '/' ->
      session.terminal_prefix <- None;
      toggle ()
    | Some ({ reversed_keys = [ _ ]; _ } as pending), Some owner when plain 'c' ->
      buffer_terminal_prefix session owner (event :: pending.reversed_keys);
      Effect.Ignore
    | Some ({ reversed_keys = [ _; _ ]; _ } as pending), _ when plain 'c' ->
      let host = Host.open_global_palette session.host ~commands:(host_catalog session) in
      if Option.is_some host.palette
      then (
        session.terminal_prefix <- None;
        session.host <- host;
        publish Effect.Ignore)
      else (
        flush_terminal_prefix session pending;
        send event)
    | Some pending, _ ->
      flush_terminal_prefix session pending;
      route_terminal_key session event ~send ~publish ~toggle
    | None, _ -> send event
  in
  let handler =
    let paste_owner = ref None in
    let%arr session and on_entry and update_revision and write_to_tty and editors and dimensions in
    fun event ->
      sync_terminal_workspace session;
      (match event with
       | Event.Key_press { key; mods = [] } when key_is 'g' key || key_is 'd' key -> ()
       | _ -> session.editor.prefix <- None);
      let update = update_revision and write = write_to_tty in
      let previous = session.host in
      let publish = publish_with_entry session ~update ~write ~on_entry previous in
       let send_editor event =
         Option.value_map (editor_for session editors) ~default:Effect.Ignore ~f:(fun editor ->
           editor.handle_event event)
       in
       let editor_layer = editor_active session && workspace_layer session in
       let origin = if editor_layer then companion session else None in
       let host_event event =
        match event with
        | Event.Mouse { kind = (Left | Right | Scroll _) as kind; mods; position = { x; y } }
          when not no_mouse ->
          session.editor.prefix <- None;
           publish (handle_pointer ?editor_companion:origin session ~exit ~kind ~mods ~x ~y)
        | Mouse _ -> Effect.Ignore
        | _ -> publish (handle_keyboard session event)
      in
       let sibling_focus = companion_focused session dimensions origin in
       let editor_focus =
         editor_layer && editor_tile_focused session && not sibling_focus
         && Option.is_some (editor_project session)
         && Option.is_some
              (hosted_body session dimensions origin ~f:(fun tile -> Host.editor_kind tile.kind))
      in
      let captured = modal session in
      let terminal_palette = terminal_visible session && Option.is_some session.host.palette in
      let owner =
        if terminal_visible session && not (host_modal session) then `Terminal
        else if captured then `Host
        else if editor_focus then `Cobalt session.editor.key
        else `Host
      in
      let terminal_event event =
        Shared_terminal.resize terminal ~dimensions;
        Shared_terminal.input terminal event;
        Effect.Ignore
      in
      let terminal_command action =
        terminal_action session ~dimensions action;
        publish Effect.Ignore
      in
      let terminal_pointer ~x ~y =
        let geometry = Shared_terminal.geometry terminal ~dimensions in
        if Option.is_some session.painted_palette
           || not (workspace_layer session)
           || not (Option.equal Dimensions.equal session.last_dimensions (Some dimensions))
        then Effect.Ignore
        else if Shared_terminal.contains geometry ~x ~y
        then
          (* A click explicitly refocuses the shell. A dead shell starts a
             fresh process; a live shell is left untouched. *)
          if Shared_terminal.restartable terminal
          then terminal_command `Restart
          else Effect.Ignore
        else (
          let host = displayed_host session in
          match Host_view.pointer_geometry ?editor_companion:origin host dimensions ~x ~y with
          | Some (tile, body, Some (column, row)) ->
            let choice =
              Host_view.workspace_tab_at host (host_data session) tile
                ~width:body.width ~height:body.height ~column ~row
            in
            (match choice with
             | Some id when not (Option.equal Workspace.Workspace_id.equal session.host.active (Some id)) ->
               activate_workspace session id;
               publish Effect.Ignore
             | _ -> Effect.Ignore)
          | _ -> Effect.Ignore)
      in
      let pasted = Option.is_some !paste_owner in
      let lost = Option.exists !paste_owner ~f:(fun start -> not (Poly.equal start owner)) in
      (match event with
       | Event.Paste `Start when not pasted -> paste_owner := Some owner
       | Event.Paste `End -> paste_owner := None
       | _ when lost -> paste_owner := Some `Discard
       | _ -> ());
      let editor_event () =
        (match event with
         (* The xterm Alt+Left sequence decodes as Meta+Left. Ctrl-O is left
            entirely to Cobalt, where it browses the editor's jump history. *)
         | Key_press { key = Function 7; mods = [] }
         | Key_press { key = Arrow `Left; mods = [ Meta ] } ->
           back session;
           publish Effect.Ignore
          | Key_press { key = Function 6; mods = [] } ->
            if editor_tile_focused session && not sibling_focus
            then (
              match visible_companion session dimensions origin with
             | Some _ -> session.editor.companion_focused <- true
             | None ->
               Host_view.hosted_body (displayed_host session) dimensions
                 ~f:(fun tile -> String.equal tile.kind "workspace-tabs")
               |> Option.iter ~f:(fun (tile, _) ->
                 session.host <- { session.host with focus = Some tile.id }))
           else focus_editor session;
           publish Effect.Ignore
          | Mouse { kind; mods; position = { x; y } } when not no_mouse ->
            if not (Option.equal Dimensions.equal session.last_dimensions (Some dimensions))
            then Effect.Ignore
            else (
              match
                Host_view.pointer_geometry ?editor_companion:origin
                  (displayed_host session) dimensions ~x ~y,
                origin
              with
              | Some (tile, _, cell), _ when Host.editor_kind tile.kind ->
                let current = placement session dimensions origin in
                (match cell, session.painted_editor, current, kind, mods with
                 | Some (x, y), Some painted, Some current, _, _
                   when editor_focus && Editor_workspace.equal_placement painted current ->
                   send_editor (Mouse { kind; mods; position = { x; y } })
                 | _, _, _, Left, [] ->
                   focus_editor session;
                   publish Effect.Ignore
                 | _ -> Effect.Ignore)
              | Some (tile, body, cell), Some (host, origin)
                when Workspace.Tile_id.equal origin.id tile.id ->
                (match kind, mods with
                 | Left, [] ->
                   Option.iter cell ~f:(fun (column, row) ->
                     Host_view.select_body_row host (host_data session) tile
                       ~width:body.width ~height:body.height ~column ~row
                     |> retain_companion_browse session);
                   focus_editor session;
                   session.editor.companion_focused <- true;
                   publish Effect.Ignore
                 | Scroll direction, [] when sibling_focus ->
                   companion_move session host tile (match direction with `Up -> -1 | `Down -> 1);
                   publish Effect.Ignore
                 | _ -> Effect.Ignore)
              | _ -> host_event event)
         | Mouse _ -> Effect.Ignore
         | _ when editor_focus -> send_editor event
          | Key_press { key = (Arrow (`Up | `Down) | ASCII ('j' | 'k')) as key; mods = [] }
            when sibling_focus ->
            Option.iter (visible_companion session dimensions origin) ~f:(fun (host, tile, _) ->
              companion_move session host tile
                (match key with Arrow `Up | ASCII 'k' -> -1 | _ -> 1));
            publish Effect.Ignore
         | _ -> host_event event)
      in
      let dispatch_event () =
        if terminal_palette
        then (
          match event with
          | Mouse _ -> host_event event
          | _ ->
            let decode =
              if Host.has_theme_picker session.host
              then Host.decode_theme_event
              else Host.decode_event
            in
            Option.value_map (decode event) ~default:Effect.Ignore ~f:(fun input ->
              publish (modal_input session input ~exit)))
        else if captured || not editor_layer then host_event event else editor_event ()
      in
      let in_terminal = Poly.equal owner `Terminal in
      (* A workspace can change asynchronously in the middle of a paste. The
         terminal owner still needs the End marker to discard that paste. *)
      if Shared_terminal.is_pasting terminal then terminal_event event
      else if Host.is_interrupt event && not in_terminal
         && not (Option.exists !paste_owner ~f:(Poly.equal `Discard))
      then exit ()
      else if lost then Effect.Ignore
      else if pasted then
        (match owner, event with
         | _, Event.Mouse _ -> Effect.Ignore
         | `Terminal, _ -> terminal_event event
         | `Cobalt _, _ -> send_editor event
         | _ -> dispatch_event ())
      else if in_terminal
        || (not (host_modal session) && workspace_layer session
            && Option.is_some (terminal_project_root session))
      then
        (match event with
         | Key_press { key = Function 10; mods = [] } -> terminal_command (`Toggle None)
         | Key_press { key = Function 12; mods = [] } when in_terminal || not editor_focus ->
           terminal_command `Restart
         | Key_press { key = ASCII ('1' .. '9' as c); mods = [ Meta ] }
           when in_terminal || not editor_focus ->
           terminal_command (`Toggle (Some (Char.to_int c - Char.to_int '0')))
         | Mouse { kind = Left; mods = []; position = { x; y } }
           when in_terminal && not no_mouse -> terminal_pointer ~x ~y
         | Mouse _ when in_terminal -> Effect.Ignore
         | _ when in_terminal ->
           route_terminal_key session event ~send:terminal_event ~publish
             ~toggle:(fun () -> terminal_command (`Toggle None))
         | _ -> dispatch_event ())
      else dispatch_event ()
  in
  ~view, ~handler
;;

let with_shared_terminal f =
  let terminal = Shared_terminal.create () in
  let active = ref (Some terminal) in
  (* Standalone's signal handler enters Async shutdown without returning from
     the display loop. Await PTY cleanup on that path as well as on UI exit. *)
  Async.Shutdown.at_shutdown (fun () ->
    Option.value_map !active ~default:Deferred.unit ~f:Shared_terminal.shutdown);
  Monitor.protect
    (fun () -> f terminal)
    ~finally:(fun () ->
      let%map () = Shared_terminal.shutdown terminal in
      active := None)
;;

let with_share_cleanup ~cleanup f =
  let pending = ref true in
  let close () = if !pending then cleanup () else Deferred.unit in
  Async.Shutdown.at_shutdown close;
  Monitor.protect f ~finally:(fun () ->
    let%map () = close () in
    pending := false)
;;

let print_opened session =
  reconcile_selection session;
  printf "Silver\n";
  printf "Daemon: %s\n" (Http.Client.endpoint session.client);
  printf "Instance: %s\n" (V1.Daemon_instance_id.to_string session.hello.instance_id);
  List.iter (environment_lines session) ~f:print_endline;
  let jobs = project_jobs session in
  printf "Jobs: %d\n" (List.length jobs);
  List.iter jobs ~f:(fun job ->
    printf
      "Job %s: %s (%s)\n"
      (Job_id.to_string job.id)
      (Job.State.to_string job.state)
      (Job.Kind.to_string job.kind));
  List.iter (integration_lines session) ~f:print_endline;
  List.iter (artifact_lines session) ~f:print_endline;
  List.iter (hierarchy_status_lines session) ~f:print_endline
;;

let print_log_record (record : V1.Read_log.Record.t) =
  let tag =
    match record.stream with
    | V1.Read_log.Stream.Stdout -> "stdout"
    | Stderr -> "stderr"
  in
  let lines = String.split_lines record.data in
  if List.is_empty lines
  then printf "[%s]\n%!" tag
  else List.iter lines ~f:(fun line -> printf "[%s] %s\n%!" tag line)
;;

let wait_for_job session initial_job =
  let rec loop job offset =
    let%bind logs =
      request session.diagnostics_file (fun () ->
        Http.Client.read_log
          session.client
          { instance_id = session.hello.instance_id
          ; job = job.Job.id
          ; offset
          ; max_records = V1.max_log_records
          ; max_bytes = V1.max_log_bytes
          })
    in
    match logs with
    | Error message -> return (Error message)
    | Ok logs ->
      List.iter logs.records ~f:print_log_record;
      let%bind updated = poll_updates session ~timeout_ms:200 in
      (match updated with
       | Error message -> return (Error message)
       | Ok (`Applied | `Resynced | `Stale) ->
         let current =
           List.find session.snapshot.jobs ~f:(fun candidate ->
             Job_id.equal candidate.id job.id)
         in
         (match current with
          | None -> return (Error "submitted job disappeared from daemon snapshot")
          | Some current when Job.is_terminal current && logs.eof -> return (Ok current)
          | Some current ->
            let%bind () = Clock_ns.after (Time_ns.Span.of_ms 200.) in
            loop current logs.next_offset))
  in
  loop initial_job 0
;;

let resolve_selection values selector ~name ~id ~kind =
  match selector with
  | None -> List.hd values |> Result.of_option ~error:(sprintf "no %s is available" kind)
  | Some selector ->
    let matches =
      List.filter values ~f:(fun value ->
        String.equal selector (name value) || String.equal selector (id value))
    in
    (match matches with
     | [ value ] -> Ok value
     | [] -> Error (sprintf "%s %S was not found" kind selector)
     | _ -> Error (sprintf "%s selector %S is ambiguous" kind selector))
;;

let wait_for_discovery_if_needed session =
  match current_project session with
  | Some project when not (List.is_empty project.targets) -> return (Ok ())
  | _ ->
    let discovery =
      project_jobs session
      |> List.find ~f:(fun job ->
        String.equal job.kind.namespace "project-driver"
        && String.equal job.kind.name "describe")
    in
    (match discovery with
     | None -> return (Error "project has no discovered targets")
     | Some job when Job.is_terminal job ->
       return (Error "project discovery did not produce a target")
     | Some job ->
       let%map result = wait_for_job session job in
       Result.bind result ~f:(fun job ->
         if Job.State.equal job.state Complete
         then Ok ()
         else
           Error (sprintf "discovery ended in state %s" (Job.State.to_string job.state))))
;;

let run_plain_generate session ~target_selector ~configuration_selector ~wait =
  let%bind discovered = wait_for_discovery_if_needed session in
  match discovered with
  | Error message -> return (Or_error.error_string message)
  | Ok () ->
    reconcile_selection session;
    (match current_project session with
     | None ->
       return (Or_error.error_string "--action generate-rtl requires --project-root")
     | Some project ->
       (match
          resolve_selection
            project.targets
            target_selector
            ~name:(fun target -> target.Target.name)
            ~id:(fun target -> Target_id.to_string target.id)
            ~kind:"target"
        with
        | Error message -> return (Or_error.error_string message)
        | Ok target ->
          let configurations =
            List.filter project.configurations ~f:(fun configuration ->
              Target_id.equal configuration.target target.id)
          in
          (match
             resolve_selection
               configurations
               configuration_selector
               ~name:(fun configuration -> configuration.Configuration.name)
               ~id:(fun configuration -> Configuration_id.to_string configuration.id)
               ~kind:"configuration"
           with
           | Error message -> return (Or_error.error_string message)
           | Ok configuration ->
             session.selected_target <- Some target.id;
             session.selected_configuration <- Some configuration.id;
             let key = submission_key "generate-rtl" in
             let%bind submitted =
               request session.diagnostics_file (fun () ->
                 Http.Client.generate_rtl
                   session.client
                   { instance_id = session.hello.instance_id
                   ; project = project.id
                   ; target = target.id
                   ; configuration = configuration.id
                   ; submission_key = key
                   })
             in
             (match submitted with
              | Error message -> return (Or_error.error_string message)
              | Ok payload ->
                session.snapshot <- State.add_job_if_absent session.snapshot payload.job;
                printf
                  "Submitted RTL job %s for target %s / configuration %s\n%!"
                  (Job_id.to_string payload.job.id)
                  target.name
                  configuration.name;
                if not wait
                then return (Ok ())
                else (
                  let%map finished = wait_for_job session payload.job in
                  match finished with
                  | Error message -> Or_error.error_string message
                  | Ok job when not (Job.State.equal job.state Complete) ->
                    Or_error.error_string
                      (sprintf "job ended in state %s" (Job.State.to_string job.state))
                  | Ok job ->
                    printf "Job %s: Complete\n" (Job_id.to_string job.id);
                    List.iter job.artifacts ~f:(fun id ->
                      match
                        List.find session.snapshot.artifacts ~f:(fun artifact ->
                          Artifact_id.equal artifact.id id)
                      with
                      | None ->
                        printf
                          "Artifact %s: metadata unavailable\n"
                          (Artifact_id.to_string id)
                      | Some artifact ->
                        printf
                          "Artifact %s: %s (%s, %s bytes)\n"
                          (Artifact_id.to_string artifact.id)
                          artifact.metadata.display_name
                          (Artifact.Kind.to_string artifact.kind)
                          (Option.value_map
                             artifact.metadata.size_in_bytes
                             ~default:"unknown"
                             ~f:Int.to_string));
                    Ok ())))))
;;

let run_plain_artifact session artifact_id =
  let artifact = Artifact_id.of_string artifact_id in
  let rec read offset =
    let%bind page =
      request session.diagnostics_file (fun () ->
        Http.Client.read_artifact
          session.client
          { instance_id = session.hello.instance_id
          ; artifact
          ; offset
          ; max_bytes = V1.max_artifact_bytes
          })
    in
    match page with
    | Error message -> return (Or_error.error_string message)
    | Ok page ->
      Out_channel.output_string stdout page.data;
      Out_channel.flush stdout;
      if page.eof then return (Ok ()) else read page.next_offset
  in
  read 0
;;

let run_plain_hierarchy session artifact_id =
  let artifact = Artifact_id.of_string artifact_id in
  let%map response =
    request session.diagnostics_file (fun () ->
      Http.Client.read_hierarchy
        session.client
        { instance_id = session.hello.instance_id; artifact })
  in
  match response with
  | Error message -> Or_error.error_string message
  | Ok payload ->
    let hierarchy = payload.hierarchy in
    let nodes, children = index_hierarchy hierarchy in
    printf "Hierarchy artifact: %s\n" (Artifact_id.to_string hierarchy.artifact);
    printf "Generating job: %s\n" (Job_id.to_string hierarchy.generating_job);
    printf "Target: %s\n" (Target_id.to_string hierarchy.target);
    printf "Configuration: %s\n" (Configuration_id.to_string hierarchy.configuration);
    let rec print_node depth key =
      match Hashtbl.find nodes key with
      | None -> ()
      | Some node ->
        printf
          "%s%s : %s [%s]\n"
          (String.make (depth * 2) ' ')
          (Option.value node.instance_name ~default:"<root>")
          node.circuit_name
          node.key;
        hierarchy_children children key
        |> List.iter ~f:(fun child -> print_node (depth + 1) child.key)
    in
    print_node 0 hierarchy.root;
    Ok ()
;;

let run_plain_action session action ~wait =
  match session.opened with
  | None -> return (Or_error.error_string "--action requires --project-root")
  | Some opened ->
    let name, protocol_action =
      match action with
      | `Build -> "build", V1.Dune_action.Build
      | `Test -> "test", V1.Dune_action.Test
    in
    let key = submission_key name in
    let%bind submitted =
      request session.diagnostics_file (fun () ->
        Http.Client.submit_job
          session.client
          { instance_id = session.hello.instance_id
          ; project = opened.project.id
          ; action = protocol_action
          ; submission_key = key
          })
    in
    (match submitted with
     | Error message -> return (Or_error.error_string message)
     | Ok payload ->
       session.snapshot <- State.add_job_if_absent session.snapshot payload.job;
       printf
         "Submitted %s job %s (submission-key=%s)\n%!"
         name
         (Job_id.to_string payload.job.id)
         key;
       if not wait
       then return (Ok ())
       else (
         let%map finished = wait_for_job session payload.job in
         match finished with
         | Error message -> Or_error.error_string message
         | Ok job ->
           printf
             "Job %s: %s\n%!"
             (Job_id.to_string job.id)
             (Job.State.to_string job.state);
           if Job.State.equal job.state Complete
           then Ok ()
           else
             Or_error.error_string
               (sprintf "job ended in state %s" (Job.State.to_string job.state))))
;;

let run_plain_refresh session ~wait =
  match current_project session with
  | None -> return (Or_error.error_string "--refresh-integration requires --project-root")
  | Some project ->
    let%bind refreshed =
      request session.diagnostics_file (fun () ->
        Http.Client.refresh_integration
          session.client
          { instance_id = session.hello.instance_id; project = project.id })
    in
    (match refreshed with
     | Error message -> return (Or_error.error_string message)
     | Ok { job = None } ->
       let%map result = resync session ~instance_id:session.hello.instance_id in
       (match result with
        | Error message -> Or_error.error_string message
        | Ok () ->
          printf "Integration manifest reloaded (no driver declared)\n%!";
          List.iter (integration_lines session) ~f:print_endline;
          Ok ())
     | Ok { job = Some job } ->
       session.snapshot <- State.add_job_if_absent session.snapshot job;
       printf "Submitted integration refresh job %s\n%!" (Job_id.to_string job.id);
       if not wait
       then return (Ok ())
       else (
         let%map finished = wait_for_job session job in
         match finished with
         | Error message -> Or_error.error_string message
         | Ok job ->
           printf
             "Job %s: %s\n%!"
             (Job_id.to_string job.id)
             (Job.State.to_string job.state);
           List.iter (integration_lines session) ~f:print_endline;
           if Job.State.equal job.state Complete
           then Ok ()
           else
             Or_error.error_string
               (sprintf "job ended in state %s" (Job.State.to_string job.state))))
;;

let parse_environment value =
  match value with
  | "inherited" ->
    Ok (V1.Environment_selection.Inherit_daemon, "inherited (daemon environment)")
  | value ->
    (match String.chop_prefix value ~prefix:"opam:" with
     | Some switch when not (String.is_empty switch) ->
       Ok (V1.Environment_selection.Opam_switch switch, "opam switch " ^ switch)
     | _ -> Or_error.error_string "--environment must be inherited or opam:SWITCH")
;;

let parse_action = function
  | None -> Ok None
  | Some "build" -> Ok (Some `Build)
  | Some "test" -> Ok (Some `Test)
  | Some "generate-rtl" -> Ok (Some `Generate_rtl)
  | Some _ -> Or_error.error_string "--action must be build, test, or generate-rtl"
;;

let initialize_open_workspace
  session
  ~workspace_config
  ~artifact_viewer
  ~artifact_binary_viewer
  =
  session.workspace_config <- workspace_config;
  session.artifact_viewer <- artifact_viewer;
  session.artifact_binary_viewer <- artifact_binary_viewer;
  reconcile_selection session;
  if Option.is_some workspace_config
  then (
    let%bind () = workspace_request session Get in
    initialize_host_layout session)
  else return ()
;;

let run_legacy
  ~local_project_files
  ~endpoint
  ~workspace_config
  ~project_root
  ~environment
  ~plain
  ~no_mouse
  ~action
  ~target
  ~configuration
  ~artifact
  ~hierarchy
  ~refresh_integration:refresh_requested
  ~wait
  ~diagnostics_file
  ~artifact_viewer
  ~artifact_binary_viewer
  ()
  =
  let diagnostics_file =
    Option.first_some diagnostics_file (Sys.getenv "HARDCAML_WORKBENCH_DIAGNOSTICS")
  in
  match parse_environment environment, parse_action action with
  | Error error, _ | _, Error error -> return (Error error)
  | Ok (environment_selection, environment_label), Ok action ->
    if (Option.is_some action
        || Option.is_some artifact
        || Option.is_some hierarchy
        || refresh_requested)
       && not plain
    then
      return
        (Or_error.error_string
           "--action, --artifact, --hierarchy, and --refresh-integration are available \
            only with --plain")
    else if List.count
              [ Option.is_some action
              ; Option.is_some artifact
              ; Option.is_some hierarchy
              ; refresh_requested
              ]
              ~f:Fn.id
            > 1
    then
      return
        (Or_error.error_string
           "choose one of --action, --artifact, --hierarchy, or --refresh-integration")
    else if wait && Option.is_none action && not refresh_requested
    then
      return (Or_error.error_string "--wait requires --action or --refresh-integration")
    else if (Option.is_some action || refresh_requested) && Option.is_none project_root
    then
      return
        (Or_error.error_string
           "--action and --refresh-integration require --project-root")
    else if (Option.is_some target || Option.is_some configuration)
            && not (Option.equal Poly.equal action (Some `Generate_rtl))
    then
      return
        (Or_error.error_string "--target/--configuration require --action generate-rtl")
    else (
      let%bind created =
        create_session
          ~local_project_files
          ?embedded_endpoint:(if local_project_files then endpoint else None)
          ~endpoint
          ~project_root
          ~environment_selection
          ~environment_label
          ~diagnostics_file
          ()
      in
      match created with
      | Error message -> return (Or_error.error_string message)
      | Ok session ->
        let%bind () =
          initialize_open_workspace session ~workspace_config ~artifact_viewer ~artifact_binary_viewer
        in
        if plain || not (Core_unix.isatty Core_unix.stdout)
        then (
          print_opened session;
          match action, artifact, hierarchy, refresh_requested with
          | None, None, None, false -> return (Ok ())
          | Some ((`Build | `Test) as action), None, None, false ->
            run_plain_action session action ~wait
          | Some `Generate_rtl, None, None, false ->
            run_plain_generate
              session
              ~target_selector:target
              ~configuration_selector:configuration
              ~wait
          | None, Some artifact, None, false -> run_plain_artifact session artifact
          | None, None, Some hierarchy, false -> run_plain_hierarchy session hierarchy
          | None, None, None, true -> run_plain_refresh session ~wait
          | _ -> assert false)
        else
          Monitor.try_with_or_error (fun () ->
            let%bind result =
              with_shared_terminal (fun terminal ->
                with_share_cleanup
                  ~cleanup:(fun () -> Project_sharing.close session.sharing)
                  (fun () ->
                    if not local_project_files then
                      Server_host.handle_signals [ Signal.hup; Signal.int; Signal.term ];
                    activate_sharing session;
                    session.terminal <- Some terminal;
                    Bonsai_term.start_with_exit
                      ~dispose:true
                      ~bpaste:true
                      ~mouse:(if no_mouse then No_mouse_events else All_mouse_events_except_hover)
                      (fun ~exit ~dimensions graph ->
                        Editor_workspace.with_editors ~exit
                          (fun mounts editors ~exit graph ->
                            tui (Bonsai.return session) ~terminal ~no_mouse ~exit
                              ~dimensions mounts editors graph)
                          graph)))
            in
            let%map () = session.preference_saves in
            result)
          >>| Or_error.join
          >>| Result.map_error ~f:(fun error ->
            append_diagnostic diagnostics_file ("terminal error: " ^ error_message error);
            error))
;;

type plain_operation =
  | Asic_operation of Asic.Operation.t
  | Workspace_operation of Workspace.Operation.t

let rpc_call session thunk =
  Monitor.try_with_or_error thunk
  >>| Or_error.join
  >>| function
  | Ok response -> response
  | Error error ->
    let message = "Terminal transport failure: " ^ Error.to_string_hum error in
    append_diagnostic session.diagnostics_file message;
    Error (V1.Error.create Internal_failure message)
;;

let run_plain_asic session operation ~wait ~timeout_seconds =
  let project = (Option.value_exn session.opened).project.id in
  let instance_id = session.hello.instance_id in
  let scope, operation =
    match (operation : Asic.Operation.t) with
    | In_context { context; initial_target; operation } ->
      (fun operation -> Asic.Operation.In_context { context; initial_target; operation }), operation
    | operation -> Fn.id, operation
  in
  let call operation =
    rpc_call session (fun () ->
      Http.Client.asic session.client { instance_id; project; operation = scope operation })
  in
  let last = ref None in
  let finish response failure = Asic.Response.sexp_of_t response, failure in
  let rec poll keys response =
    match response with
    | Error error -> return (finish response (Some (protocol_error error)))
    | Ok snapshot ->
      last := Some snapshot;
      let keys = Plain_rpc.watched_keys operation keys snapshot in
      (match Plain_rpc.progress ~wait keys snapshot with
       | Failed message -> return (finish response (Some message))
       | Complete ->
         let failure =
           match operation with
           | Asic.Operation.Plan selection when wait ->
             if Option.value_map snapshot.preview ~default:false ~f:(fun preview ->
                  Asic.Selection.equal preview.selection selection)
             then None
             else
               Some
                 "Requested ASIC plan completed but its preview is absent or superseded"
           | _ -> None
         in
         return (finish response failure)
       | Pending ->
         let%bind () = Clock.after (Time_float.Span.of_ms 200.) in
         let%bind response = call Get in
         poll keys response)
  in
  let perform () =
    let%bind response = call operation in
    let keys =
      Result.ok response |> Option.value_map ~default:[] ~f:(Plain_rpc.keys operation)
    in
    poll keys response
  in
  if not wait
  then perform ()
  else (
    match%map
      Clock.with_timeout (Time_float.Span.of_sec timeout_seconds) (perform ())
    with
    | `Result result -> result
    | `Timeout ->
      let message =
        sprintf "ASIC operation wait timed out after %g seconds" timeout_seconds
      in
      let response =
        Option.value_map
          !last
          ~default:(Error (V1.Error.create Internal_failure message))
          ~f:(fun snapshot -> Ok snapshot)
      in
      finish response (Some message))
;;

let run_plain_workspace session operation =
  let project = (Option.value_exn session.opened).project.id in
  let%map response =
    rpc_call session (fun () ->
      Http.Client.workspace
        session.client
        { instance_id = session.hello.instance_id; project; operation })
  in
  ( Workspace.Response.sexp_of_t response
  , match response with
    | Ok _ -> None
    | Error error -> Some (protocol_error error) )
;;

let run
  ~local_project_files
  ~endpoint
  ~workspace_config
  ~project_root
  ~environment
  ~plain
  ~no_mouse
  ~api
  ~asic_operation
  ~workspace_operation
  ~wait_timeout_seconds
  ~action
  ~target
  ~configuration
  ~artifact
  ~hierarchy
  ~refresh_integration
  ~wait
  ~diagnostics_file
  ~artifact_viewer
  ~artifact_binary_viewer
  ()
  =
  let fail message =
    if api
    then
      printf
        "%s\n%!"
        (Sexp.to_string_mach
           (Workspace.Response.sexp_of_t
              (Error (V1.Error.create Invalid_request message))));
    return (Or_error.error_string message)
  in
  let has_operation =
    Option.is_some asic_operation || Option.is_some workspace_operation
  in
  if Option.is_some workspace_config && Option.is_none project_root
  then fail "--workspace-config requires --project-root or --discover-project"
  else if not has_operation
  then
    if api
    then fail "--api requires --asic-operation or --workspace-operation"
    else if Option.is_some wait_timeout_seconds
    then fail "--wait-timeout-seconds requires an ASIC operation and --wait"
    else
      run_legacy
        ~local_project_files
        ~endpoint
        ~workspace_config
        ~project_root
        ~environment
        ~plain
        ~no_mouse
        ~action
        ~target
        ~configuration
        ~artifact
        ~hierarchy
        ~refresh_integration
        ~wait
        ~diagnostics_file
        ~artifact_viewer
        ~artifact_binary_viewer
        ()
  else if Option.is_some workspace_config
  then fail "--workspace-config is a startup option; omit typed operations"
  else if List.count
            [ Option.is_some asic_operation
            ; Option.is_some workspace_operation
            ; Option.is_some action
            ; Option.is_some artifact
            ; Option.is_some hierarchy
            ; refresh_integration
            ]
            ~f:Fn.id
          <> 1
  then
    fail
      "Choose exactly one operation: --asic-operation, --workspace-operation, --action, \
       --artifact, --hierarchy, or --refresh-integration"
  else if not (plain || api)
  then fail "Typed operations require --plain or --api"
  else if Option.is_none project_root
  then fail "Typed operations require --project-root"
  else if Option.is_some target || Option.is_some configuration
  then fail "--target/--configuration apply only to --action generate-rtl"
  else if Option.is_some workspace_operation && wait
  then fail "Workspace operations are synchronous; omit --wait"
  else if Option.is_some wait_timeout_seconds
          && ((not wait) || Option.is_none asic_operation)
  then fail "--wait-timeout-seconds requires an ASIC operation and --wait"
  else (
    let timeout_seconds = Option.value wait_timeout_seconds ~default:60. in
    if not (Float.is_finite timeout_seconds && Float.(timeout_seconds > 0.))
    then fail "Wait timeout must be a finite positive number of seconds"
    else (
      let decoded =
        Or_error.try_with (fun () ->
          match asic_operation, workspace_operation with
          | Some sexp, None ->
            Asic_operation (Asic.Operation.t_of_sexp (Sexp.of_string sexp))
          | None, Some sexp ->
            Workspace_operation (Workspace.Operation.t_of_sexp (Sexp.of_string sexp))
          | _ -> assert false)
      in
      match decoded, parse_environment environment with
      | Error error, _ | _, Error error -> fail (Error.to_string_hum error)
      | Ok operation, Ok (environment_selection, environment_label) ->
        let diagnostics_file =
          Option.first_some diagnostics_file (Sys.getenv "HARDCAML_WORKBENCH_DIAGNOSTICS")
        in
        let%bind created =
          create_session
            ~local_project_files
            ~endpoint
            ~project_root
            ~environment_selection
            ~environment_label
            ~diagnostics_file
            ()
        in
        (match created with
         | Error message ->
           if api
           then
             printf
               "%s\n%!"
               (Sexp.to_string_mach
                  (Workspace.Response.sexp_of_t
                     (Error (V1.Error.create Internal_failure message))));
           return (Or_error.error_string message)
         | Ok session ->
           if not api then print_opened session;
           let%map sexp, failure =
             match operation with
             | Asic_operation operation ->
               run_plain_asic session operation ~wait ~timeout_seconds
             | Workspace_operation operation -> run_plain_workspace session operation
           in
           printf "%s\n%!" (Sexp.to_string_mach sexp);
           (match failure with
            | None -> Ok ()
            | Some message -> Or_error.error_string message))))
;;

type endpoint_error =
  | State_locked of { project_root : string; state_dir : string }
  | Startup_error of Error.t

let state_lock_lines ~project_root ~state_dir =
  [ "Another Silver session is using this state directory."
  ; "Project: " ^ project_root
  ; "State directory: " ^ state_dir
  ; "Close the other Silver window with q, then reopen this project."
  ]
;;

let endpoint_failure = function
  | Startup_error error -> error
  | State_locked { project_root; state_dir } ->
    Error.of_string (String.concat ~sep:"\n" (state_lock_lines ~project_root ~state_dir))
;;

let start_endpoint ~standalone ~endpoint ~project_root ~state_dir =
  match standalone, endpoint, project_root with
  | true, None, Some project_root ->
    let%map result =
      Monitor.try_with_or_error (fun () ->
        let project_root = Filename_unix.realpath project_root in
        let%map result = Server_host.try_start_standalone ~project_root ~state_dir in
        match result with
        | Ok url -> Ok (Some url)
        | Error { state_dir } -> Error (State_locked { project_root; state_dir }))
    in
    (match result with
     | Ok result -> result
     | Error error -> Error (Startup_error error))
  | _ when Option.is_some state_dir ->
    return
      (Error
         (Startup_error
            (Error.of_string "--standalone-state-dir requires standalone local mode")))
  | _ -> return (Ok endpoint)
;;

(* The project chooser and the bound host share one terminal driver. Activating the bound
   branch starts its polling clock only after the local service is ready. *)
let local_workspace
  ~initial
  ~no_mouse
  ~environment
  ~state_dir
  ~diagnostics_file
  ~workspace_config
  ~artifact_viewer
  ~artifact_binary_viewer
  =
  let diagnostics_file =
    Option.first_some diagnostics_file (Sys.getenv "HARDCAML_WORKBENCH_DIAGNOSTICS")
  in
  (* Keep each embedded service alive for the invocation: switching does not
     interrupt jobs or discard the old dashboard's in-memory state. *)
  let sessions = String.Table.create () in
  let endpoints = String.Table.create () in
  let bind_new root =
    match parse_environment environment with
    | Error error -> return (Error (Startup_error error))
    | Ok (environment_selection, environment_label) ->
      let project_root = Some root in
      let first = Hashtbl.is_empty endpoints in
      let%bind.Deferred.Result endpoint =
        match Hashtbl.find endpoints root with
        | Some endpoint -> return (Ok endpoint)
        | None ->
          let%map.Deferred.Result endpoint =
            start_endpoint ~standalone:true ~endpoint:None ~project_root
              ~state_dir:(if first then state_dir else None)
          in
          Hashtbl.set endpoints ~key:root ~data:endpoint;
          endpoint
      in
      let%bind created =
        create_session
          ~local_project_files:true
          ?embedded_endpoint:endpoint
          ~endpoint
          ~project_root
          ~environment_selection
          ~environment_label
          ~diagnostics_file
          ()
      in
      (match created with
       | Error msg -> return (Error (Startup_error (Error.of_string msg)))
       | Ok session ->
         let%map () =
           initialize_open_workspace
             session
             ~workspace_config:(if Hashtbl.is_empty sessions then workspace_config else None)
             ~artifact_viewer
             ~artifact_binary_viewer
         in
         Hashtbl.set sessions ~key:root ~data:session;
         Ok session)
  in
  let bind root =
    let%map result =
      Monitor.try_with_or_error (fun () ->
        let root = Filename_unix.realpath root in
        match Hashtbl.find sessions root with
        | Some session -> return (Ok session)
        | None -> bind_new root)
    in
    match result with
    | Ok result -> result
    | Error error -> Error (Startup_error error)
  in
  let%bind.Deferred.Or_error initial =
    match initial with
    | `Unbound start -> return (Ok (`Entry (Startup_entry.entry ~start Menu, None)))
    | `Open root ->
      let%map result = bind root in
      (match result with
       | Ok session -> Ok (`Bound session)
       | Error (Startup_error error) -> Error error
       | Error (State_locked { project_root; state_dir }) ->
         let screen = Startup_entry.State_in_use (state_lock_lines ~project_root ~state_dir) in
         Ok (`Entry (Startup_entry.entry ~start:project_root screen, None)))
  in
  let shutting_down = ref false in
  let cleanup () =
    shutting_down := true;
    Deferred.all_unit
      (List.map (Hashtbl.data sessions) ~f:(fun s -> Project_sharing.close s.sharing))
  in
  let project_app ~terminal ~dimensions mounts editors ~exit (local_ graph) =
    let open Bonsai.Let_syntax in
    let page, set_page = Bonsai.state initial graph in
    let result =
      match%sub page with
      | `Bound session ->
        let on_entry =
          let%arr set_page in
          fun s mode ->
            match s.project_root with
            | None -> Bonsai_term.Effect.Ignore
            | Some original ->
              let start = Filename.dirname original in
              let screen = match mode with `New -> Startup_entry.Preset | `Open -> Existing "" in
              set_page (`Entry (Startup_entry.entry ~original ~start screen, Some s))
        in
        let ~view, ~handler =
          tui ~on_entry session ~terminal ~no_mouse ~exit ~dimensions mounts editors graph
        in
        let%arr view and handler in
        ~view, ~handler
      | `Entry (entry, previous) ->
        let on_cancel =
          let%arr previous and set_page in
          fun () -> Option.value_map previous ~default:Bonsai_term.Effect.Ignore
                      ~f:(fun s -> set_page (`Bound s))
        in
        let on_open =
          let%arr previous and set_page in
          fun root ->
            let open Bonsai_term in
            Effect.bind
              (Effect.of_deferred_thunk (fun () ->
                 let%bind.Deferred.Or_error session =
                   Deferred.map (bind root) ~f:(Result.map_error ~f:endpoint_failure)
                 in
                 let%map.Deferred () =
                   match previous with
                   | Some old when not (phys_equal old session) ->
                     old.share_wizard <- None;
                     Project_sharing.deactivate old.sharing
                   | _ -> Deferred.unit
                 in
                 if not !shutting_down then activate_sharing session;
                 Ok session))
              ~f:(function
                | Error e -> Effect.return (Error e)
                | Ok s ->
                  s.terminal <- Some terminal;
                  Effect.map (set_page (`Bound s)) ~f:(fun () -> Ok ()))
        in
        let ~view, ~handler =
          Startup_entry.component ~no_mouse ~entry ~exit ~on_open ~on_cancel ~dimensions graph
        in
        let%arr view and handler in
        ~view, ~handler
    in
    ( ~view:(Bonsai.map result ~f:(fun (~view, ~handler:_) -> view))
    , ~handler:(Bonsai.map result ~f:(fun (~view:_, ~handler) -> handler)) )
  in
  let%bind result =
    Monitor.try_with_or_error (fun () ->
      with_shared_terminal (fun terminal ->
        with_share_cleanup ~cleanup (fun () ->
          (match initial with
           | `Bound session ->
             session.terminal <- Some terminal;
             activate_sharing session
           | `Entry _ -> ());
          Editor_workspace.with_terminal_mode (fun () ->
            Bonsai_term.start_with_exit
              ~dispose:true
              ~bpaste:true
              ~mouse:(if no_mouse then No_mouse_events else All_mouse_events_except_hover)
              (fun ~exit ~dimensions graph ->
                Editor_workspace.with_editors ~exit (project_app ~terminal ~dimensions) graph)))))
  in
  let%map () =
    Deferred.all_unit (List.map (Hashtbl.data sessions) ~f:(fun s -> s.preference_saves))
  in
  Or_error.join result
;;

let command =
  let program = Filename.basename (Sys.get_argv ()).(0) in
  let local_by_default = String.equal program "ag" in
  Command.async_or_error
    ~summary:
      (if local_by_default
         then
           "Open the nearest Silver Bazel or Dune project, choose a project interactively, \
            or attach to a Silver daemon.\n\
            Create a Bluespec Classic project with ag init --bluespec [DIR]."
       else "Connect to Silver")
    (let%map_open.Command endpoint =
        flag
          "--connect"
          (optional string)
          ~doc:
            "URL attach to a running silver-daemon via loopback HTTP (remote: \
             SSH port forward)"
     and standalone =
       flag "--standalone" no_arg
         ~doc:" host the local service for this invocation; --connect attaches instead"
     and standalone_state_dir =
       flag "--standalone-state-dir" (optional string)
         ~doc:"DIR use this absolute persistent directory for the embedded service"
     and project_root =
        flag
          "--project-root"
          (optional string)
          ~doc:
            "ROOT open a Silver Bazel (.silver/project.json) or Dune (dune-project) \
             project; explicit path is resolved \
             on the daemon host (remote: use an absolute path); standalone mode \
             defaults to the nearest enclosing project"
     and workspace_config =
       flag
         "--workspace-config"
         (optional
            (Command.Arg_type.create (fun path ->
               let text =
                 In_channel.with_file path ~f:(fun channel ->
                   let buffer = Buffer.create 4096 in
                   match
                     In_channel.input_buffer
                       channel
                       buffer
                       ~len:(Workspace_config.max_encoded_bytes + 1)
                   with
                   | Some () -> failwith "Workspace configuration exceeds 4 MiB"
                   | None -> Buffer.contents buffer)
               in
               let module P = Silver_workspaces.Presets in
               let config =
                 P.decode text |> Or_error.bind ~f:P.resolve |> Or_error.ok_exn
               in
               Workspace_config.Resolved.encode config |> Or_error.ok_exn |> ignore;
               config)))
         ~doc:"FILE read a workspace spec on this client; initialize fresh sessions once"
     and discover_project =
       flag
         "--discover-project"
         no_arg
         ~doc:
           " open the nearest Silver Bazel or Dune project from the current \
            directory (symlinks resolved first); reports the root; not with \
            --project-root"
     and environment =
       flag
         "--environment"
         (optional_with_default "inherited" string)
          ~doc:
            "inherited|opam:SWITCH project command environment on the daemon host \
             (default: inherited from daemon, not client shell)"
     and plain = flag "--plain" no_arg ~doc:" print status without terminal control"
     and no_mouse =
       flag "--no-mouse" no_arg ~doc:" disable terminal mouse reporting (keyboard and native text selection)"
     and no_background_evidence_verification =
       flag
         "--no-background-evidence-verification"
         no_arg
         ~doc:" skip the startup check of the selected ASIC run's cached summary"
     and timing_neighbors =
       flag
         "--timing-prefetch-neighbors"
         (optional_with_default
            2
            (Command.Arg_type.create (fun value ->
               let n = Int.of_string value in
               if n < 0 || n > 2 then failwith "expected 0..2";
               n)))
         ~doc:
           "0..2 speculative Timing neighbors (default 2; 0 keeps selected detail demand)"
     and timing_preload =
       flag
         "--timing-preload"
         (optional
            (Command.Arg_type.create (function
              | "background-index" -> true
              | "explicit-only" -> false
              | _ -> failwith "expected background-index|explicit-only")))
         ~doc:
            "background-index|explicit-only hidden Timing index policy (visible Timing \
             loads on entry in either mode; overrides saved preference initially)"
     and timing_preload_details =
       flag
         "--timing-preload-details"
         (optional
            (Command.Arg_type.create (fun value ->
               let n = Int.of_string value in
               if not (Terminal_presentation.Timing_preload.valid_detail_count n)
               then failwith "expected 0..5";
               n)))
         ~doc:"0..5 top timing path details to warm (overrides saved project preference)"
     and api =
       flag
         "--api"
         no_arg
         ~doc:" emit exactly one typed RPC response sexp; no status preamble"
     and asic_operation =
       flag
         "--asic-operation"
         (optional string)
         ~doc:"SEXP typed Asic.Operation; requires --project-root and --plain or --api"
     and workspace_operation =
       flag
         "--workspace-operation"
         (optional string)
         ~doc:
           "SEXP typed Workspace.Operation; requires --project-root and --plain or --api"
     and wait_timeout_seconds =
       flag
         "--wait-timeout-seconds"
         (optional float)
         ~doc:
           "SECONDS bounded ASIC --wait budget (default 60); does not cancel daemon work"
     and action =
       flag
         "--action"
         (optional string)
         ~doc:"build|test|generate-rtl submit one action in plain mode"
     and target = flag "--target" (optional string) ~doc:"NAME|ID target for generate-rtl"
     and configuration =
       flag
         "--configuration"
         (optional string)
         ~doc:"NAME|ID configuration for generate-rtl"
     and artifact =
       flag
         "--artifact"
         (optional string)
         ~doc:"ID retrieve artifact content in plain mode"
     and artifact_viewer =
       flag
         "--artifact-viewer"
         (optional
            (Command.Arg_type.create (fun path ->
               Artifact_export.executable path |> Or_error.ok_exn)))
         ~doc:
            "ABSOLUTE_EXECUTABLE enable x to export sanitized ASIC text to a private \
             terminal-client-host .txt and open it there (over SSH: remote client host, \
             not laptop; no shell; disabled by default)"
     and artifact_binary_viewer =
       flag
         "--artifact-binary-viewer"
         ~aliases:[ "--simulation-viewer" ]
         (optional
            (Command.Arg_type.create (fun path ->
               Artifact_binary_export.executable path |> Or_error.ok_exn)))
         ~doc:
           "ABSOLUTE_EXECUTABLE external viewer for verified ASIC binary files (b) and \
            simulation traces (palette, <=64 MiB); alias --simulation-viewer; receives \
             one private terminal-client-host path and runs there (over SSH: remote \
             client host, not laptop); no shell; disabled by default"
     and hierarchy =
       flag
         "--hierarchy"
         (optional string)
         ~doc:"ARTIFACT_ID retrieve structured hierarchy in plain mode"
     and refresh_integration =
       flag
         "--refresh-integration"
         no_arg
         ~doc:" queue project-driver discovery refresh in plain mode"
     and wait =
       flag
         "--wait"
         no_arg
         ~doc:" wait for a plain action, or bounded typed ASIC operation completion"
     and diagnostics_file =
       flag
         "--diagnostics-file"
         (optional string)
         ~doc:"FILE append dimensions and caught errors outside the active terminal"
     and capture_baseline =
       flag
         "--capture-baseline"
         (optional string)
         ~doc:
           "DIR render the deterministic UI fixtures into DIR and exit (development \
            baseline capture; no daemon or project needed)"
      and capture_asic_fixture =
        flag
          "--capture-asic-fixture"
          (optional string)
          ~doc:
            "DIR capture the workspace renderer with synthetic ASIC fixtures"
     and capture_appearance =
       flag
         "--capture-appearance"
         (optional string)
         ~doc:"DIR capture experimental A-E skins over identical synthetic fixtures"
     in
     let standalone = standalone || local_by_default in
     match capture_appearance, capture_asic_fixture, capture_baseline with
     | (Some _, _, _ | _, Some _, _ | _, _, Some _) when api ->
       fun () ->
         let message = "--api cannot be combined with capture hooks" in
         printf
           "%s\n%!"
           (Sexp.to_string_mach
              (Workspace.Response.sexp_of_t
                 (Error (V1.Error.create Invalid_request message))));
         return (Or_error.error_string message)
     | Some directory, _, _ ->
       fun () ->
         capture_appearance_frames ~directory;
         return (Ok ())
     | None, Some directory, _ ->
       fun () ->
         capture_asic_fixture_frames ~directory;
         return (Ok ())
     | None, None, Some directory ->
       (* The capture renders fixtures; it neither connects to a daemon nor opens a
          project, so it never enters [run] and none of the session flags apply. *)
       fun () ->
       capture_baseline_frames ~directory;
       return (Ok ())
     | None, None, None ->
        fun () ->
        background_evidence_verification := not no_background_evidence_verification;
        let local = standalone && Option.is_none endpoint in
        let interactive =
          local && not plain && not api && not wait && not refresh_integration
          && List.for_all
               [ action; target; configuration; artifact; hierarchy; asic_operation
               ; workspace_operation ]
               ~f:Option.is_none
          && Option.is_none wait_timeout_seconds
          && Core_unix.isatty Core_unix.stdin && Core_unix.isatty Core_unix.stdout
        in
        (match%bind
           In_thread.run (fun () ->
             Startup_entry.resolve
               ~interactive
               ~explicit:project_root
               ~discover:(discover_project || (local && Option.is_none project_root)))
        with
        | Error message ->
            if api
            then
              printf
                "%s\n%!"
                (Sexp.to_string_mach
                   (Workspace.Response.sexp_of_t
                      (Error (V1.Error.create Invalid_request message))));
            return (Or_error.error_string message)
         | Ok (`Unbound start) ->
           timing_prefetch_neighbors := timing_neighbors;
            timing_preload_override := timing_preload;
            timing_preload_details_override := timing_preload_details;
           local_workspace ~initial:(`Unbound start) ~no_mouse ~environment ~state_dir:standalone_state_dir
             ~diagnostics_file ~workspace_config ~artifact_viewer ~artifact_binary_viewer
         | Ok (`Open (Some root, note)) when interactive ->
           timing_prefetch_neighbors := timing_neighbors;
            timing_preload_override := timing_preload;
            timing_preload_details_override := timing_preload_details;
           Option.iter note ~f:(eprintf "%s: %s\n%!" program);
           local_workspace ~initial:(`Open root) ~no_mouse ~environment ~state_dir:standalone_state_dir
             ~diagnostics_file ~workspace_config ~artifact_viewer ~artifact_binary_viewer
         | Ok (`Open (project_root, note)) ->
          timing_prefetch_neighbors := timing_neighbors;
           timing_preload_override := timing_preload;
           timing_preload_details_override := timing_preload_details;
          if not api then Option.iter note ~f:(eprintf "%s: %s\n%!" program);
            let wait =
              wait
              || (local
                  && (Option.is_some action
                      || refresh_integration
                      || Option.is_some asic_operation))
            in
            (match%bind
               start_endpoint
                 ~standalone
                 ~endpoint
                 ~project_root
                 ~state_dir:standalone_state_dir
             with
             | Error failure ->
               let error = endpoint_failure failure in
               let kind : V1.Error.Kind.t =
                 match failure with State_locked _ -> Conflict | Startup_error _ -> Internal_failure
               in
               if api
               then
                 printf
                   "%s\n%!"
                   (Sexp.to_string_mach
                      (Workspace.Response.sexp_of_t
                         (Error (V1.Error.create kind (error_message error)))));
               return (Error error)
              | Ok endpoint ->
                run
                  ~local_project_files:local
                  ~endpoint
                 ~workspace_config
                 ~project_root
                 ~environment
                 ~plain
                 ~no_mouse
                 ~api
                 ~asic_operation
                 ~workspace_operation
                 ~wait_timeout_seconds
                 ~action
                 ~target
                 ~configuration
                 ~artifact
                 ~hierarchy
                 ~refresh_integration
                 ~wait
                 ~diagnostics_file
                 ~artifact_viewer
                 ~artifact_binary_viewer
                 ())))
;;

let init_command =
  Command.group
    ~summary:"Create a Silver project"
    [ ( "init"
      , Command.basic
          ~summary:"Create an editable Bluespec Classic project"
          (let%map_open.Command bluespec =
             flag "--bluespec" no_arg ~doc:" create a Bluespec Classic project"
           and destination = anon (maybe_with_default "." ("DIR" %: string)) in
           fun () ->
             if not bluespec
             then (
               Core.eprintf "Usage: ag init --bluespec [DIR]\n%!";
               Stdlib.exit 2);
             match Silver_setup.Bluespec_scaffold.create ~destination with
             | Ok root ->
               Core.printf "Initialized Bluespec Classic project in %s\n%!" root
             | Error message ->
               Core.eprintf "ag init: %s\n%!" message;
               Stdlib.exit 1) )
    ]
;;

let () =
  match Array.to_list (Sys.get_argv ()) with
  | program :: "init" :: _
    when not (String.equal (Filename.basename program) "hardcaml-workbench") ->
    Command_unix.run init_command
  | _ -> Command_unix.run command
;;

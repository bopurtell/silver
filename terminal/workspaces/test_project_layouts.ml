open! Core
open Silver_protocol
open Silver_workspaces
module Project = Presets.Project
module W = Workspace

let apply s operation = W.apply s operation |> Result.ok |> Option.value_exn

let mutate (s : W.Snapshot.t) mutation =
  apply s (Mutate { expected_revision = s.revision; mutation })
;;

let initial () = W.initial ~session_id:(W.Session_id.of_string "project-layout")

let names snapshot =
  W.open_workspaces snapshot |> List.map ~f:(fun w -> w.W.Arrangement.name)
;;

let%test_unit "both FPGA stock variants initialize with distinct responsive Fit layouts" =
  let stock_tabs = [ "Overview"; "Testing"; "Waveforms"; "Editor" ] in
  List.iter [ Presets.Image; Synthesis ] ~f:(fun kind ->
    let preset = Presets.fpga_preset kind in
    let initialized =
      apply (initial ()) (Initialize_config (Presets.fpga_config_for kind))
    in
    assert (List.equal String.equal (names initialized) stock_tabs);
    let overview = List.hd_exn initialized.workspaces in
    assert (Option.equal String.equal overview.preset (Some preset));
    let definition = Presets.find preset |> Option.value_exn in
    let kinds = List.map definition.tiles ~f:(fun tile -> tile.Common.kind) in
    let shuffled = List.rev kinds in
    assert (
      Layout.navigation_order definition ~kinds:shuffled
      |> List.map ~f:(List.nth_exn shuffled)
      |> List.equal String.equal kinds);
    assert (
      Set.equal
        (String.Set.of_list kinds)
        (String.Set.of_list
           [ "workspace-tabs"
           ; "fpga-target"
           ; "fpga-runs"
           ; "fpga-stages"
           ; "fpga-timing"
           ; "fpga-resources"
           ; "fpga-artifacts"
           ; "fpga-log"
           ]));
    List.iter
      [ 80, 22; 120, 38; 180, 58 ]
      ~f:(fun (width, height) ->
        match Layout.compute definition ~gutter:1 ~width ~height ~kinds with
        | Compact -> assert false
        | Grid geometries ->
          let cell name =
            List.Assoc.find_exn (List.zip_exn kinds geometries) name ~equal:String.equal
          in
          let tabs = cell "workspace-tabs" in
          let target = cell "fpga-target" in
          let runs = cell "fpga-runs" in
          let stages = cell "fpga-stages" in
          let resources = cell "fpga-resources" in
          assert (tabs.x = 0 && tabs.y = 0 && tabs.height = 1 && tabs.width = width);
          assert (target.y = 2 && target.x = 0);
          (match kind with
           | Image ->
             assert (target.x = runs.x && runs.y > target.y);
             assert (runs.x = stages.x && stages.y > runs.y)
           | Synthesis ->
             assert (runs.y = target.y && runs.x > target.x);
             assert (stages.x = resources.x && resources.y > stages.y))))
;;

let%test_unit "explicit Overview creation preserves modified three-tab desks across \
               restart"
  =
  List.iter [ Presets.Image; Synthesis ] ~f:(fun kind ->
    let config = Presets.fpga_config_for kind in
    let legacy : Workspace_config.Resolved.t =
      { config with
        windows =
          List.map config.windows ~f:(fun w ->
            { w with workspaces = List.tl_exn w.workspaces })
      }
    in
    let snapshot = apply (initial ()) (Initialize_config legacy) in
    assert (List.equal String.equal (names snapshot) [ "Testing"; "Waveforms"; "Editor" ]);
    let testing = List.hd_exn snapshot.workspaces in
    let snapshot =
      mutate snapshot (Rename_workspace { workspace = testing.id; name = "My Tests" })
    in
    let tile = List.hd_exn snapshot.tiles in
    let snapshot = mutate snapshot (Set_tile_hidden { tile = tile.id; hidden = true }) in
    assert (Option.is_none (Presets.startup_operation ~selected:config snapshot));
     let window = (List.hd_exn snapshot.windows).id in
     let plan snapshot =
       Presets.Primary_fpga_overview.explicit snapshot ~window ~kind ~personalized:(fun _ -> false)
     in
     let operation, existing = plan snapshot |> Option.value_exn in
     assert (Option.is_none existing);
     let updated = mutate snapshot operation in
    assert (
      List.equal
        String.equal
        (names updated)
         [ "Overview"; "My Tests"; "Waveforms"; "Editor" ]);
    assert (
       List.equal W.Arrangement.equal snapshot.workspaces (List.tl_exn updated.workspaces));
    assert (
      List.equal
        W.Tile.equal
        snapshot.tiles
        (List.take updated.tiles (List.length snapshot.tiles)));
     let restarted = W.Snapshot.t_of_sexp (W.Snapshot.sexp_of_t updated) in
     assert (W.Snapshot.equal restarted updated);
     assert (Option.is_none (plan restarted));
     assert (Option.is_none (Presets.startup_operation ~selected:config restarted));
     let template = (Presets.builtins (Presets.fpga_preset kind) |> Or_error.ok_exn).template in
     let appended = mutate snapshot (Instantiate_template { window; template }) in
     let extra = List.last_exn appended.workspaces in
     let upgrade, destination = plan appended |> Option.value_exn in
     assert (Option.equal W.Workspace_id.equal destination (Some extra.id));
     let promoted = mutate appended upgrade in
     assert (W.Workspace_id.equal (List.hd_exn promoted.workspaces).id extra.id);
     assert (List.equal String.equal (names promoted) (names updated));
     assert (List.equal W.Tile.equal promoted.tiles appended.tiles))
;;

let duplicate_desktop ~restored_primary ~restored_extra =
  let snapshot = apply (initial ()) (Initialize_config Presets.stock_config) in
  let primary = List.hd_exn snapshot.workspaces in
  let restore snapshot preset workspace =
    mutate snapshot (Definition.restore (Presets.find preset |> Option.value_exn) ~workspace)
  in
  let snapshot =
    if restored_primary then restore snapshot "fpga-overview" primary.id else snapshot
  in
  let snapshot =
    List.filter_map snapshot.workspaces ~f:(fun w ->
      match w.preset with Some ("timing" | "resources") -> Some w.id | _ -> None)
    |> List.fold ~init:snapshot ~f:(fun s id -> mutate s (Close_workspace id))
  in
  let template = (Presets.builtins "fpga-overview" |> Or_error.ok_exn).template in
  let snapshot = mutate snapshot (Instantiate_template { window = primary.window; template }) in
  let extra = List.last_exn snapshot.workspaces in
  let snapshot = if restored_extra then restore snapshot "overview" extra.id else snapshot in
  snapshot, primary, extra
;;

let%test_unit "stock WS1 and WS5 reconcile in one revision, including the swapped presets" =
  List.iter [ false, false; true, false; true, true; false, true ]
    ~f:(fun (restored_primary, restored_extra) ->
      let before, primary, extra = duplicate_desktop ~restored_primary ~restored_extra in
      assert (List.equal String.equal (names before)
        [ "Overview"; "Testing"; "Waveforms"; "Editor"; "FPGA Overview" ]);
      let plan snapshot =
        Presets.Primary_fpga_overview.duplicate snapshot ~window:primary.window
          ~kind:Image ~personalized:(fun _ -> false)
      in
      let operation, id = plan before |> Option.value_exn in
      assert (W.Workspace_id.equal id primary.id);
      let after = mutate before operation in
      assert (after.revision = before.revision + 1);
      assert (List.equal String.equal (names after) [ "Overview"; "Testing"; "Waveforms"; "Editor" ]);
      let overview = List.hd_exn after.workspaces in
      assert (W.Workspace_id.equal overview.id primary.id);
      assert (Option.equal String.equal overview.preset (Some "fpga-overview"));
      assert (W.Arrangement.equal (W.workspace after extra.id)
        { (W.workspace before extra.id) with closed = true });
      let owned snapshot = Presets.Primary_fpga_overview.owned snapshot extra.id in
      assert (List.equal W.Tile.equal (owned before) (owned after));
      List.iter before.tiles ~f:(fun tile -> ignore (W.tile after tile.id : W.Tile.t));
      let reloaded = W.Snapshot.t_of_sexp (W.Snapshot.sexp_of_t after) in
      assert (W.Snapshot.equal reloaded after);
      let reopened = mutate reloaded (Reopen_workspace extra.id) in
      assert (Option.is_none (plan reopened));
      let definition = Presets.find "fpga-ip-overview" |> Option.value_exn in
      let restored = mutate reopened (Definition.restore definition ~workspace:overview.id) in
      assert (W.Arrangement.equal (W.workspace restored extra.id) (W.workspace before extra.id));
      assert (List.equal W.Tile.equal (owned restored) (owned before)))
;;

let%test_unit "automatic reconciliation skips personal registry and presentation edits" =
  let before, primary, extra = duplicate_desktop ~restored_primary:true ~restored_extra:true in
  let plan snapshot personalized =
    Presets.Primary_fpga_overview.duplicate snapshot ~window:primary.window ~kind:Image ~personalized
  in
  List.iter [ primary.id; extra.id ] ~f:(fun id ->
    assert (Option.is_none (plan before (W.Workspace_id.equal id))));
  let tile = List.hd_exn (Presets.Primary_fpga_overview.owned before extra.id) in
  List.iter
    [ W.Mutation.Rename_workspace { workspace = extra.id; name = "Lab" }
    ; Set_tile_hidden { tile = tile.id; hidden = not tile.hidden }
    ; Resize_tile { tile = tile.id; geometry = { tile.requested_geometry with width = 99 } }
    ; Reorder_workspace { workspace = extra.id; before = Some primary.id }
    ]
    ~f:(fun mutation ->
      assert (Option.is_none (plan (mutate before mutation) (fun _ -> false))))
;;

let%test_unit "FPGA built-ins leave legacy personal keys and stock ASIC provenance intact"
  =
  let fpga_keys = List.map [ Presets.Image; Synthesis ] ~f:Presets.fpga_preset in
  let config : Workspace_config.Resolved.t =
    { Presets.stock_config with
      definitions =
        List.filter Presets.stock_config.definitions ~f:(fun definition ->
          not (List.mem fpga_keys definition.key ~equal:String.equal))
    }
  in
  let legacy = apply (initial ()) (Initialize_config config) in
  let current = apply (initial ()) (Initialize_config Presets.stock_config) in
  assert (W.Snapshot.equal legacy current);
  assert (Option.is_some (Presets.stock_asic_tabs legacy));
  List.iter fpga_keys ~f:(fun key ->
    let personal =
      Workspace_config.definition_of_template
        ~key
        (Workspace_template.starter "Personal FPGA lab" [ "workspace-tabs"; "logs" ])
      |> Or_error.ok_exn
    in
    let config : Workspace_config.t =
      { version = 1
      ; id = "personal"
      ; definitions = [ personal ]
      ; windows =
          [ { key = "main"
            ; name = "Main"
            ; workspaces =
                [ { key; name = personal.template.name; definition = Custom key } ]
            }
          ]
      }
    in
    let snapshot =
      Workspace_config.encode config
      |> Or_error.ok_exn
      |> Presets.decode
      |> Or_error.ok_exn
      |> Presets.resolve
      |> Or_error.ok_exn
      |> fun resolved -> apply (initial ()) (Initialize_config resolved)
    in
    let workspace = List.hd_exn snapshot.workspaces in
    assert (String.equal workspace.name "Personal FPGA lab");
    assert (Option.is_none (Presets.for_arrangement workspace)))
;;

let with_project f =
  let root =
    Core_unix.mkdtemp (Filename.concat Filename.temp_dir_name "silver-project-layout-")
    |> Filename_unix.realpath
  in
  let rec remove path =
    match (Core_unix.lstat path).st_kind with
    | S_DIR ->
      Sys_unix.ls_dir path
      |> List.iter ~f:(fun name -> remove (Filename.concat path name));
      Core_unix.rmdir path
    | _ -> Core_unix.unlink path
  in
  Exn.protect
    ~finally:(fun () -> remove root)
    ~f:(fun () -> f root (Filename.concat root ".silver"))
;;

let layout_text ~id ~name ~definition =
  sprintf
    {|((version 1) (id %s) (definitions ())
       (windows (((key main) (name Main)
                  (workspaces (((key fpga) (name %S) (definition (Builtin %s)))))))))|}
    id
    name
    definition
;;

let%test_unit "discovery reads only the selected local root and supports a sparse \
               manifest"
  =
  with_project (fun root directory ->
    assert (Option.is_none (Project.load ~root |> Or_error.ok_exn));
    Core_unix.mkdir directory;
    Out_channel.write_all (Filename.concat directory "project.json") ~data:"{}";
    assert (Option.is_none (Project.load ~root |> Or_error.ok_exn));
    Out_channel.write_all (Filename.concat directory "project.sexp") ~data:"((version 1))";
    let project = Project.load ~root |> Or_error.ok_exn |> Option.value_exn in
    assert (Option.is_none (Project.default_target project));
    assert (Option.is_none (Project.layout project ~kind:Image));
    assert (Option.is_none (Project.layout project ~kind:Synthesis));
    let nested = Filename.concat root "nested" in
    Core_unix.mkdir nested;
    assert (Option.is_none (Project.load ~root:nested |> Or_error.ok_exn));
    assert (Result.is_error (Project.load ~root:".")))
;;

let%test_unit "repository image and IP layouts resolve and initialize but never replay" =
  with_project (fun root directory ->
    let layouts = Filename.concat directory "layouts" in
    Core_unix.mkdir_p layouts;
    Out_channel.write_all
      (Filename.concat directory "project.sexp")
      ~data:
        {|((version 1)
               (default_target ((kind Synthesis) (id tx-crc)))
               (image_layout layouts/image.sexp)
               (ip_layout "layouts/ip desk.sexp"))|};
    Out_channel.write_all
      (Filename.concat layouts "image.sexp")
      ~data:(layout_text ~id:"image" ~name:"Board Desk" ~definition:"fpga-overview");
    Out_channel.write_all
      (Filename.concat layouts "ip desk.sexp")
      ~data:(layout_text ~id:"ip" ~name:"IP Desk" ~definition:"fpga-ip-overview");
    let project = Project.load ~root |> Or_error.ok_exn |> Option.value_exn in
    (match Project.default_target project with
     | Some { kind = Synthesis; id = "tx-crc" } -> ()
     | _ -> assert false);
    let ip = Project.layout project ~kind:Synthesis |> Option.value_exn in
    let image = Project.layout project ~kind:Image |> Option.value_exn in
    let initialize selected =
      let s = initial () in
      apply s (Presets.startup_operation ~selected s |> Option.value_exn)
    in
    let ip = initialize ip in
    assert (List.equal String.equal (names ip) [ "IP Desk"; "Editor" ]);
    assert (List.equal String.equal (names (initialize image)) [ "Board Desk"; "Editor" ]);
    assert (Option.is_none (Presets.startup_operation ~selected:image ip)))
;;

let%test_unit "startup chooses only applicable layouts before generic and stock defaults" =
  with_project (fun root directory ->
    Core_unix.mkdir directory;
    let write name data = Out_channel.write_all (Filename.concat directory name) ~data in
    let load manifest =
      write "project.sexp" manifest;
      Project.load ~root |> Or_error.ok_exn
    in
    List.iter
      [ "image", "fpga-overview"
      ; "ip", "fpga-ip-overview"
      ; "chip", "overview"
      ; "default", "testing"
      ]
      ~f:(fun (id, definition) ->
        write (id ^ ".sexp") (layout_text ~id ~name:id ~definition));
    let all =
      load
        {|((version 1)
           (image_layout image.sexp)
           (ip_layout ip.sexp)
           (chip_layout chip.sexp)
           (default_layout default.sexp))|}
    in
    let only_image = load "((version 1) (image_layout image.sexp))" in
    let generic = load "((version 1) (default_layout default.sexp))" in
    let check project context id =
      let selected = Project.startup_layout ~explicit:None ~project ~context in
      assert (String.equal selected.id id)
    in
    check all Chip "chip";
    check all Generic "default";
    check all (Fpga_only Image) "image";
    check all (Fpga_only Synthesis) "ip";
    check all (Mixed_fpga Image) "image";
    check all (Mixed_fpga Synthesis) "ip";
    check only_image Chip "stock";
    check only_image Generic "stock";
    check only_image (Fpga_only Synthesis) "stock";
    check only_image (Mixed_fpga Synthesis) "stock";
    check generic Chip "default";
    check generic (Mixed_fpga Image) "default";
    check generic (Fpga_only Synthesis) "default";
    check None Generic "stock";
    assert (
      Workspace_config.equal
        (Project.startup_layout
           ~explicit:None
           ~project:only_image
           ~context:(Fpga_only Synthesis))
        (Presets.fpga_config_for Synthesis));
    assert (
      Workspace_config.equal
        (Project.startup_layout
           ~explicit:None
           ~project:only_image
           ~context:(Mixed_fpga Synthesis))
        Presets.stock_config);
    let explicit = { Presets.stock_config with id = "explicit" } in
    let selected =
      Project.startup_layout ~explicit:(Some explicit) ~project:all ~context:Chip
    in
    assert (Workspace_config.equal selected explicit);
    let s = initial () in
    let saved = apply s (Presets.startup_operation ~selected s |> Option.value_exn) in
    let repository = Project.startup_layout ~explicit:None ~project:all ~context:Chip in
    assert (Option.is_none (Presets.startup_operation ~selected:repository saved)))
;;

let%test_unit "project layout loading rejects malformed or unsafe configuration data" =
  with_project (fun root directory ->
    Core_unix.mkdir directory;
    let manifest = Filename.concat directory "project.sexp" in
    let write data = Out_channel.write_all manifest ~data in
    let rejects () = assert (Result.is_error (Project.load ~root)) in
    List.iter
      [ "((version 2))"
      ; "((version 1) (version 1))"
      ; "((version 1) (unknown setting))"
      ; "((version 1)) ((version 1))"
      ; "((version 1) (default_target ((kind Ip) (id crc))))"
      ; "((version 1) (default_target ((kind Synthesis) (id ../crc))))"
      ; String.make ((64 * 1024) + 1) ' '
      ; String.make 300 '(' ^ String.make 300 ')'
      ]
      ~f:(fun text ->
        write text;
        rejects ());
    let reference path = write (sprintf "((version 1) (image_layout %S))" path) in
    List.iter
      [ ""
      ; "../outside.sexp"
      ; "/absolute"
      ; "./image.sexp"
      ; "foo//image.sexp"
      ; "foo/../image.sexp"
      ; "foo\\image.sexp"
      ; "foo\000image.sexp"
      ; "missing.sexp"
      ]
      ~f:(fun path ->
        reference path;
        rejects ());
    let image = Filename.concat directory "image.sexp" in
    reference "image.sexp";
    List.iter
      [ "not a layout"
      ; layout_text ~id:"desk" ~name:"Desk" ~definition:"unknown"
      ; String.make ((64 * 1024) + 1) ' '
      ]
      ~f:(fun data ->
        Out_channel.write_all image ~data;
        rejects ());
    Core_unix.unlink image;
    Core_unix.mkfifo image ~perm:0o600;
    rejects ();
    List.iter [ "chip_layout"; "default_layout" ] ~f:(fun field ->
      write (sprintf {|((version 1) (%s "../outside.sexp"))|} field);
      rejects ()))
;;

let%test_unit "project layout loading rejects symlinked metadata, file, and intermediate \
               directories"
  =
  with_project (fun root directory ->
    let actual = Filename.concat root "outside" in
    Core_unix.mkdir actual;
    let outside name = Filename.concat actual name in
    let manifest = Filename.concat directory "project.sexp" in
    let rejects () = assert (Result.is_error (Project.load ~root)) in
    Out_channel.write_all (outside "project.sexp") ~data:"((version 1))";
    Core_unix.symlink ~target:actual ~link_name:directory;
    rejects ();
    Core_unix.unlink directory;
    Core_unix.mkdir directory;
    Core_unix.symlink ~target:(outside "project.sexp") ~link_name:manifest;
    rejects ();
    Core_unix.unlink manifest;
    Core_unix.symlink ~target:(outside "missing") ~link_name:manifest;
    rejects ();
    Core_unix.unlink manifest;
    Out_channel.write_all
      (outside "image.sexp")
      ~data:(layout_text ~id:"desk" ~name:"Desk" ~definition:"fpga-overview");
    Out_channel.write_all manifest ~data:"((version 1) (image_layout image.sexp))";
    Core_unix.symlink
      ~target:(outside "image.sexp")
      ~link_name:(Filename.concat directory "image.sexp");
    rejects ();
    Out_channel.write_all manifest ~data:"((version 1) (image_layout linked/image.sexp))";
    Core_unix.symlink ~target:actual ~link_name:(Filename.concat directory "linked");
    rejects ())
;;

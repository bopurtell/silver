open! Core
open! Async
open Silver_protocol
module Rpc = Silver_rpc_server.Rpc_server
module Service = Silver_backend.Service
module Dune = Silver_adapters.Dune_adapter

let require condition message = if not condition then raise_s [%message message]

let response_status deferred =
  let%map response, _body = deferred in
  Cohttp.Response.status response
;;

let request ?(headers = []) ?(meth = `GET) path =
  Cohttp.Request.make
    ~meth
    ~headers:(Cohttp.Header.of_list (("host", "127.0.0.1:8080") :: headers))
    (Uri.of_string path)
;;

let post_headers =
  [ "content-type", V1.content_type; String.lowercase V1.protocol_header, "1" ]
;;

let call rpc ?(headers = []) ?(meth = `GET) ?(body = "") path =
  let%bind response, body =
    Rpc.callback
      rpc
      ~body:(Cohttp_async.Body.of_string body)
      ()
      (request ~meth ~headers path)
  in
  let%map body = Cohttp_async.Body.to_string body in
  response, body
;;

let post rpc path sexp =
  let%map response, body =
    call rpc ~meth:`POST ~headers:post_headers ~body:(Sexp.to_string_mach sexp) path
  in
  require
    (Cohttp.Code.code_of_status (Cohttp.Response.status response) = 200)
    ("POST failed: " ^ path);
  body
;;

let decode_exn decoder body =
  match V1.Codec.decode decoder body with
  | Ok value -> value
  | Error error -> raise_s [%message "could not decode RPC response" (error : V1.Error.t)]
;;

let ok = function
  | Ok value -> value
  | Error error -> raise_s [%message "RPC operation failed" (error : V1.Error.t)]
;;

let require_instance_changed result message =
  require
    (match result with
     | Error error -> V1.Error.Kind.equal error.V1.Error.kind Instance_changed
     | Ok _ -> false)
    message
;;

module Legacy_asic_request = struct
  type t =
    { instance_id : V1.Daemon_instance_id.t
    ; project : Project_id.t
    ; operation : Asic.Operation.t
    }
  [@@deriving sexp]
end

let test_legacy_asic_server () =
  let received = ref false in
  let%bind server =
    Cohttp_async.Server.create
      ~on_handler_error:`Raise
      (Tcp.Where_to_listen.bind_to
         Tcp.Bind_to_address.Localhost
         Tcp.Bind_to_port.On_port_chosen_by_os)
      (fun ~body _peer request ->
         require
           (String.equal (Uri.path (Cohttp.Request.uri request)) "/api/v1/asic")
           "ASIC client used the wrong endpoint";
         require
           (Poly.equal (Cohttp.Request.meth request) `POST)
           "ASIC client did not POST";
         let headers = Cohttp.Request.headers request in
         require
           (Option.equal
              String.equal
              (Cohttp.Header.get headers Execution_timing.header)
              (Some "1"))
           "ASIC client omitted independent execution timing opt-in";
         require
           (Option.equal
              String.equal
              (Cohttp.Header.get headers Asic.Evidence_metadata.timing_analysis_header)
              (Some "2"))
           "ASIC client omitted independent supplementary timing opt-in";
         require
           (Option.equal
              String.equal
              (Cohttp.Header.get headers "X-Workbench-Asic-Evidence-Metadata")
              (Some "1"))
           "ASIC client omitted the evidence metadata opt-in";
         require
           (Option.equal
              String.equal
              (Cohttp.Header.get headers V1.protocol_header)
              (Some "1"))
           "ASIC client changed the overall protocol version";
         let%bind body = Cohttp_async.Body.to_string body in
         let decoded = decode_exn Legacy_asic_request.t_of_sexp body in
         require
           (String.equal decoded.instance_id "legacy-instance"
            && Project_id.equal decoded.project (Project_id.of_string "legacy-project")
            && Asic.Operation.equal decoded.operation Get)
           "legacy server could not decode the unchanged request body";
         received := true;
         (* Frozen old response: the old server ignores the optional request header. *)
         Cohttp_async.Server.respond_string
           ~status:`OK
           ~headers:(Cohttp.Header.init_with "content-type" V1.content_type)
           "(Ok ((configured false) (flows ()) (description_json ()) (preview ()) (runs \
            ()) (operations (((key inspect) (kind inspection) (state complete) (run ()) \
            (error ())))) (summaries ()) (inspections (((run ((backend asic) (id run:1) \
            (build ()) (label ()))) (execution_file /public/execution.json) \
            (execution_sha256 hash) (domain timing) (stage routing) (source_digest \
            digest) (rows ()) (diagnostics ()) (truncated false) (cached_unverified \
            true)))) (cache_error ())))")
  in
  Monitor.protect
    ~finally:(fun () -> Cohttp_async.Server.close server)
    (fun () ->
      let client =
        Silver_native_http.Client.create
          (sprintf "http://127.0.0.1:%d" (Cohttp_async.Server.listening_on server))
      in
      let%map response =
        Silver_native_http.Client.asic
          client
          { instance_id = "legacy-instance"
          ; project = Project_id.of_string "legacy-project"
          ; operation = Get
          }
      in
      let snapshot = Or_error.ok_exn response |> ok in
      require !received "legacy server did not receive the request";
      require
        (Asic.Pending.Activity.equal
           (List.hd_exn snapshot.operations).activity
           Unreported)
        "old server response did not default activity";
      require
        (Evidence_time.Index.equal
           (List.hd_exn snapshot.inspections).times
           Evidence_time.Index.empty)
        "old server response did not default evidence times")
;;

let rec remove_tree path =
  match Sys_unix.file_exists ~follow_symlinks:false path with
  | `No | `Unknown -> ()
  | `Yes ->
    if Sys_unix.is_directory_exn ~follow_symlinks:false path
    then (
      Sys_unix.ls_dir path
      |> List.iter ~f:(fun name -> remove_tree (Filename.concat path name));
      Core_unix.rmdir path)
    else Core_unix.unlink path
;;

let test_legacy_simulation_server () =
  let%bind server =
    Cohttp_async.Server.create
      ~on_handler_error:`Raise
      (Tcp.Where_to_listen.bind_to
         Tcp.Bind_to_address.Localhost
         Tcp.Bind_to_port.On_port_chosen_by_os)
      (fun ~body _peer request ->
         let headers = Cohttp.Request.headers request in
         require
           (String.equal (Uri.path (Cohttp.Request.uri request)) Simulation.rpc_path)
           "Simulation client used wrong endpoint";
         require
           (Option.equal
              String.equal
              (Cohttp.Header.get headers Execution_timing.header)
              (Some "1"))
           "Simulation client omitted execution timing opt-in";
         let%bind body = Cohttp_async.Body.to_string body in
         let request = decode_exn Simulation.Request.t_of_sexp body in
         require
           (Simulation.Operation.equal request.operation Get)
           "Simulation request body changed";
         Cohttp_async.Server.respond_string
           ~status:`OK
           ~headers:(Cohttp.Header.init_with "content-type" V1.content_type)
           "(Ok ((configured true) (discovery ()) (discovery_digest ()) (discovery_job \
            ()) (discovery_error ()) (attempts (((id old) (job job) (suite suite) (seed \
            42) (created_at old) (parent ()) (lifecycle Finished) (outcome Passed)))) \
            (next_before ()) (detail ()) (byte_page ()) (history_error ())))")
  in
  Monitor.protect
    ~finally:(fun () -> Cohttp_async.Server.close server)
    (fun () ->
      let client =
        Silver_native_http.Client.create
          (sprintf "http://127.0.0.1:%d" (Cohttp_async.Server.listening_on server))
      in
      let%map response =
        Silver_native_http.Client.simulation
          client
          { instance_id = "legacy-instance"
          ; project = Project_id.of_string "legacy-project"
          ; operation = Get
          }
      in
      let snapshot = Or_error.ok_exn response |> ok in
      require
        (Option.is_none (List.hd_exn snapshot.attempts).execution_timing)
        "Legacy simulation response invented timing")
;;

let wait_for_terminal_snapshot rpc instance_id job_id =
  let rec loop () =
    let%bind body =
      post rpc "/api/v1/snapshot" (V1.Snapshot.Request.sexp_of_t { instance_id })
    in
    let snapshot = decode_exn V1.Snapshot.Response.t_of_sexp body |> ok in
    match
      List.find snapshot.jobs ~f:(fun (job : Job.t) -> Job_id.equal job.id job_id)
    with
    | Some job when Job.is_terminal job -> return snapshot
    | Some _ | None ->
      let%bind () = Clock.after (Time_float.Span.of_ms 10.) in
      loop ()
  in
  Clock.with_timeout (Time_float.Span.of_sec 10.) (loop ())
  >>| function
  | `Result snapshot -> snapshot
  | `Timeout -> failwith "timed out waiting for RPC job"
;;

let test_bazel_project ~simulation_fixture ~directory =
  let instance_id = V1.Daemon_instance_id.of_string "bazel-rpc" in
  let root = Filename.concat directory "project" in
  let config = Filename.concat root ".silver" in
  List.iter [ root; config ] ~f:(fun path -> Core_unix.mkdir path);
  let manifest = Filename.concat config "project.json" in
  let%bind service =
    Service.create ~instance_id ~log_dir:(Filename.concat directory "logs") ()
    >>| Or_error.ok_exn
  in
  let rpc = Rpc.create ~application_version:"test" ~instance_id ~service in
  Monitor.protect
    ~finally:(fun () -> Service.shutdown service)
    (fun () ->
      let open_root root =
        let%map body =
          post
            rpc
            "/api/v1/open-project"
            (V1.Open_project.Request.sexp_of_t { instance_id; root; environment = Inherit_daemon })
        in
        decode_exn V1.Open_project.Response.t_of_sexp body
      in
      let require_invalid result message =
        require
          (match result with
           | Error (error : V1.Error.t) -> V1.Error.Kind.equal error.kind Invalid_request
           | Ok _ -> false)
          message
      in
      Out_channel.write_all (Filename.concat root "MODULE.bazel") ~data:"";
      let%bind missing = open_root root in
      require_invalid missing "A Bazel root without explicit Silver configuration opened";
      Out_channel.write_all
        manifest
        ~data:{|{"schema_version":1,"name":"demo","build_label":"--flag","test_label":"//:simulation"}|};
      let%bind invalid = open_root root in
      require_invalid invalid "Invalid Bazel label was accepted";
      Out_channel.write_all
        manifest
        ~data:{|{"schema_version":1,"name":"Bazel demo","build_label":"//:rtl","test_label":"//:simulation"}|};
      let%bind result = open_root root in
      let opened = ok result in
      let project = opened.project.id in
      require
        (String.equal opened.project.name "Bazel demo"
         && not (V1.Environment_summary.uses_dune opened.environment)
         && List.is_empty opened.workspace.contexts
         && List.is_empty opened.workspace.items)
        "Explicit Bazel project exposed Dune metadata";
      let%bind repeated = open_root (Filename.concat root ".") in
       require
         (Project_id.equal (ok repeated).project.id project)
         "Canonical Bazel root did not reuse its session";
       Out_channel.write_all
         manifest
         ~data:{|{"schema_version":1,"name":"Bazel demo","language":"bluespec-classic","build_label":"//:rtl","test_label":"//:simulation"}|};
       let%bind enabled = open_root root in
       let enabled = ok enabled in
       require
         (Project_id.equal enabled.project.id project
          && V1.Dune_workspace.Inspection.supports_bluespec_authoring enabled.workspace)
         "Explicit Bluespec language was not advertised by the existing session";
       Out_channel.write_all
         manifest
         ~data:{|{"schema_version":1,"name":"Bazel demo","build_label":"//:rtl","test_label":"//:simulation"}|};
       let%bind disabled = open_root root in
       require
         (not (V1.Dune_workspace.Inspection.supports_bluespec_authoring (ok disabled).workspace))
         "Generic Bazel project still advertised Classic authoring after removing the language";
       let%bind () =
        Deferred.List.iter
          [ V1.Dune_action.Build, "build", "//:rtl", Job.State.Complete, 0
          ; Test, "test", "//:simulation", Failed, 7
          ]
          ~how:`Sequential
          ~f:(fun (action, name, label, state, exit_code) ->
            let%bind body =
              post
                rpc
                "/api/v1/submit-job"
                (V1.Submit_job.Request.sexp_of_t
                   { instance_id; project; action; submission_key = name })
            in
            let submitted = decode_exn V1.Submit_job.Response.t_of_sexp body |> ok in
            let job = submitted.job.id in
            let%bind finished = wait_for_terminal_snapshot rpc instance_id job in
            let final = List.find_exn finished.jobs ~f:(fun j -> Job_id.equal j.id job) in
            require
              (Job.Kind.equal final.kind { namespace = "bazel"; name }
               && Job.State.equal final.state state
               && Option.equal Job.Exit_status.equal final.exit_status (Some (Exited exit_code)))
              "Bazel command did not preserve job kind and process exit status";
            let%map body =
              post
                rpc
                "/api/v1/read-log"
                (V1.Read_log.Request.sexp_of_t
                   { instance_id; job; offset = 0; max_records = 20; max_bytes = 4096 })
            in
            let log = decode_exn V1.Read_log.Response.t_of_sexp body |> ok in
            let text = String.concat (List.map log.records ~f:(fun record -> record.data)) in
            require
              (log.eof && String.equal text (sprintf "bazel %s %s\n" name label))
              "Bazel did not receive the declared arguments or stream its log")
      in
      Out_channel.write_all
        (Filename.concat config "silver-simulation.sexp")
        ~data:
          (sprintf
             "((schema_version 1)(provider_executable /usr/bin/python3)(provider_args (%s))\
              (discovery_timeout_seconds 5)(run_timeout_seconds 5))"
             (Sexp.to_string_mach (Atom simulation_fixture)));
      let simulation operation =
        let%map body =
          post
            rpc
            Simulation.rpc_path
            (Simulation.Request.sexp_of_t { instance_id; project; operation })
        in
        decode_exn Simulation.Response.t_of_sexp body |> ok
      in
      let%bind pending = simulation Ensure_discovered in
      require pending.configured "Bazel project did not resolve simulation configuration";
      let%bind () =
        match pending.discovery_job with
        | None -> return ()
        | Some job -> Deferred.ignore_m (wait_for_terminal_snapshot rpc instance_id job)
      in
      let%bind catalog = simulation Get in
      require (Option.is_none catalog.discovery_error) "Bazel project discovery failed";
      let%bind launched =
        simulation
          (Launch
             { submission_key = "bazel-simulation"
             ; discovery_digest = Option.value_exn catalog.discovery_digest
             ; selection =
                 { suite = "demo"
                 ; cases = [ "one" ]
                 ; seed = "42"
                 ; parameters = [ "mode", "pass" ]
                 ; asic_inputs = []
                 }
             })
      in
      let attempt = Option.value_exn launched.detail in
      let%bind (_ : V1.Snapshot.Payload.t) = wait_for_terminal_snapshot rpc instance_id attempt.job in
      let%map observed = simulation (Observe attempt.id) in
      let observed = Option.value_exn observed.detail in
      require
        (Simulation.Outcome.equal observed.outcome Passed
         && not (List.is_empty observed.artifacts))
        "Bazel project could not run a discovered simulation")
;;

let run_bazel_test ~simulation_fixture =
  let directory = Filename_unix.temp_dir "silver-bazel-rpc-" "" in
  let bin = Filename.concat directory "bin" in
  Core_unix.mkdir bin;
  let bazel = Filename.concat bin "bazel" in
  Out_channel.write_all
    bazel
    ~data:
      {|#!/bin/sh
[ "$#" = 2 ] && [ -f .silver/project.json ] && [ ! -e dune-project ] || exit 42
printf 'bazel %s %s\n' "$1" "$2"
case "$1 $2" in
  'build //:rtl') exit 0 ;;
  'test //:simulation') exit 7 ;;
  *) exit 42 ;;
esac
|};
  Core_unix.chmod bazel ~perm:0o700;
  Monitor.protect
    ~finally:(fun () -> In_thread.run (fun () -> remove_tree directory))
    (fun () ->
      (* No Dune on PATH, including for any subprocesses started during opening/discovery. *)
      let%map result =
        Process.run
          ~env:(`Extend [ "PATH", bin ])
          ~prog:(Filename_unix.realpath Stdlib.Sys.executable_name)
          ~args:[ "-bazel-directory"; directory; "-simulation-fixture"; simulation_fixture ]
          ()
      in
      ignore (Or_error.ok_exn result : string))
;;

let test_fpga_rpc () =
  let module Catalog = Silver_backend.Fpga_catalog in
  let module Fpga = V1.Fpga_read in
  let directory = Filename_unix.temp_dir "silver-fpga-rpc-" "" in
  let root = Filename.concat directory "project" in
  Core_unix.mkdir root;
  let write path data = Out_channel.write_all (Filename.concat root path) ~data in
  write "dune-project" "(lang dune 3.22)\n(name fpga_test)\n";
  write "dune" "(executable (name fpga) (libraries unix))\n";
  write Catalog.filename
    {|{"schema_version":1,"executable":"fpga.exe","ip":[],
       "boards":[{"id":"arty","part":"xc7a100t","directory":"."}],
       "images":[{"id":"demo","board":"arty","top":"top","directory":".","constraints":[],"uses":[]}],
       "synthesis":[],"profiles":[{"id":"default","label":"Default"},{"id":"fast","label":"Fast"}]}|};
  write "fpga.ml" {fixture|
let write dir name data =
  let path = Filename.concat dir name in
  let output = open_out (path ^ ".tmp") in
  output_string output data;
  close_out output;
  Sys.rename (path ^ ".tmp") path

let stage id status = Printf.sprintf {|{"id":"%s","status":"%s"}|} id status
let progress dir rows =
  write dir "progress.json"
    (Printf.sprintf {|{"schema_version":1,"stages":[%s]}|}
      (String.concat "," (List.map (fun (id, status) -> stage id status) rows)))

let () =
  let endpoint, dir, parent =
    match Array.to_list Sys.argv with
    | [_; "run"; "image"; "demo"; "synth"; "--output"; dir; "--profile"; "fast"] ->
      "synth", dir, None
    | [_; "run"; "image"; "demo"; "implement"; "--output"; dir; "--profile"; "fast"; "--resume"; parent] ->
      assert (Sys.file_exists (Filename.concat parent "post_synth.dcp"));
      "implement", dir, Some parent
    | _ -> exit 9
  in
  Unix.mkdir dir 0o700;
  let rows, checkpoint, slack =
    match parent with
    | None ->
      print_endline "FPGA fixture live";
      progress dir ["rtl","complete";"synth","running"];
      while not (Sys.file_exists "release") do Unix.sleepf 0.02 done;
      ["rtl","complete";"synth","complete"], "post_synth.dcp", -1
    | Some _ ->
      ["rtl","complete";"synth","reused";"opt","complete";"place","complete";
       "route","complete";"checks","complete"], "post_route.dcp", 2
  in
  write dir "design.v" "// fixture RTL";
  write dir checkpoint "fixture checkpoint";
  progress dir rows;
   let evidence =
     match parent with
     | None ->
       {|{"clocks":[{"name":"test_clock","period_ns":8.0,"kind":"generated",
                     "source":"u_clk/O","master":"base_clock","wns_ns":-1,"whs_ns":0.25}],
          "paths":[{"from":"Q","to":"D","slack_ns":-1,"from_clock":"base_clock","to_clock":"test_clock"}]}|}
     | Some _ -> {|{"clocks":[{"name":"test_clock","period_ns":8.0}]}|}
   in
   write dir "evidence.json" evidence;
  write dir "result.json" (Printf.sprintf
    {|{"schema_version":1,"kind":"image","id":"demo","stage":"%s","part":"xc7a100t","top":"top",
       "profile":"fast","artifacts":["design.v","%s"],"tool_version":"Fixture",
       "input_digest":"fixture","wns_ns":%d,"whs_ns":0%s}|}
    endpoint checkpoint slack
    (match parent with None -> "" | Some path -> Printf.sprintf {|,"resumed_from":"%s"|} path))
|fixture};
  let instance_id = V1.Daemon_instance_id.of_string "fpga-instance" in
  let%bind service =
    Service.create ~instance_id ~log_dir:(Filename.concat directory "logs") ~state_dir:directory ()
  in
  let service = Or_error.ok_exn service in
  Monitor.protect
    ~finally:(fun () ->
      let%bind () = Service.shutdown service in
      In_thread.run (fun () -> remove_tree directory))
    (fun () ->
      let rpc = Rpc.create ~application_version:"test" ~instance_id ~service in
      let%bind opened_root =
        Service.open_project_with_discovery service { instance_id; root; environment = Inherit_daemon }
      in
      let project = (ok opened_root).project.id in
      let%bind server = Rpc.start rpc ~port:0 in
      Monitor.protect ~finally:(fun () -> Cohttp_async.Server.close server) (fun () ->
        let client = Silver_native_http.Client.create
          (sprintf "http://127.0.0.1:%d" (Cohttp_async.Server.listening_on server))
        in
        let read ?(instance_id = instance_id) ?(project = project) operation =
          let%map result =
            Silver_native_http.Client.fpga_read client { instance_id; project; operation }
          in
          Or_error.ok_exn result
        in
        let%bind wrong = read ~instance_id:"earlier-instance" (History None) in
        require_instance_changed wrong "FPGA read accepted another daemon instance";
        let%bind unknown = read ~project:(Project_id.of_string "missing") (History None) in
        require (match unknown with Error { kind = Not_found; _ } -> true | _ -> false)
          "FPGA read accepted an unopened project";
        let%bind empty = read (History None) in
        require (match ok empty with Runs [] -> true | _ -> false) "empty FPGA history was not empty";
        let catalog =
          match Catalog.load ~root with Ok (Some catalog) -> catalog | _ -> failwith "test catalog"
        in
        let submit submission_key stage profile resume =
          let action =
            V1.Dune_action.Run_fpga
              { kind = Image; id = "demo"; stage; catalog_digest = catalog.digest; profile; resume }
          in
          let%map result = Silver_native_http.Client.submit_job client
            { instance_id; project; action; submission_key }
          in
          Or_error.ok_exn result
        in
        let%bind bad_profile = submit "bad-profile" Synth (Some "missing") None in
        require (Result.is_error bad_profile) "unknown FPGA profile launched";
        let%bind parent = submit "parent" Synth (Some "fast") None in
        let parent_job = (ok parent).job.id in
        let rec live () =
          let%bind result = read (History (Some (Image, "demo"))) in
          match ok result with
          | Runs [ run ] when List.exists run.stages ~f:(fun row ->
              V1.Fpga_run.equal_status row.status Running) ->
            require (V1.Fpga_run.equal_lifecycle run.lifecycle Active) "live FPGA run not active";
            return run.directory
          | _ ->
            let%bind () = Clock.after (Time_float.Span.of_ms 20.) in
            live ()
        in
        let%bind live = Clock.with_timeout (Time_float.Span.of_sec 10.) (live ()) in
        let parent_directory = match live with `Result path -> path | `Timeout -> failwith "no live FPGA progress" in
        let%bind premature = submit "premature" Implement (Some "fast") (Some parent_directory) in
        require (Result.is_error premature) "FPGA resumed an active parent";
        write "release" "";
        let%bind _ = wait_for_terminal_snapshot rpc instance_id parent_job in
        let%bind inspected = read (Inspect parent_directory) in
        (match ok inspected with
          | Run run ->
            require run.validated "FPGA run did not validate";
            (match run.evidence.clocks, run.evidence.paths with
             | [ clock ], [ path ] ->
               require
                 ( V1.Fpga_run.equal_clock clock
                     { name = "test_clock"; period_ns = 8.; kind = Some "generated"
                     ; source = Some "u_clk/O"; master = Some "base_clock"
                     ; wns_ns = Some (-1.); whs_ns = Some 0.25 }
                   && Option.equal String.equal path.from_clock (Some "base_clock")
                   && Option.equal String.equal path.to_clock (Some "test_clock") )
                 "FPGA native HTTP response lost clock evidence"
             | _ ->
               raise_s [%message "FPGA run completion lost evidence" (run : V1.Fpga_run.snapshot)])
         | _ -> failwith "unexpected FPGA inspect payload");
        let%bind child = submit "continue" Implement (Some "fast") (Some parent_directory) in
        let%bind _ = wait_for_terminal_snapshot rpc instance_id (ok child).job.id in
        let%bind history = read (History None) in
        let child_directory =
          match ok history with
          | Runs (child :: _) when child.validated
                                  && Option.equal String.equal child.parent (Some parent_directory) ->
            child.directory
          | _ -> failwith "FPGA child did not complete with lineage"
        in
         let%bind compared = read (Compare { baseline = parent_directory; candidate = child_directory }) in
         require
           (match ok compared with
            | Compared comparison ->
              Option.equal Float.equal comparison.delta.wns_ns (Some 3.)
              && (match comparison.candidate.evidence.clocks with
                  | [ { kind = None; source = None; master = None; wns_ns = None; whs_ns = None; _ } ] -> true
                  | _ -> false)
            | _ -> false)
          "FPGA comparison did not return a matching timing delta";
        let%bind text = read (Preview { directory = parent_directory; artifact = Some "design.v" }) in
        require (match ok text with Text { contents; truncated = false } -> String.equal contents "// fixture RTL"
                                | _ -> false) "FPGA artifact preview did not return retained RTL";
        let%bind denied = read (Preview { directory = parent_directory; artifact = Some "../console.log" }) in
        require (Result.is_error denied) "FPGA artifact preview allowed traversal";
        let instance_id = V1.Daemon_instance_id.of_string "fpga-restarted" in
        let%bind restarted =
          Service.create ~instance_id ~log_dir:(Filename.concat directory "restarted-logs")
            ~state_dir:(Filename.concat directory "restarted-state") ()
        in
        let restarted = Or_error.ok_exn restarted in
        Monitor.protect ~finally:(fun () -> Service.shutdown restarted) (fun () ->
          let%bind opened =
            Service.open_project_with_discovery restarted { instance_id; root; environment = Inherit_daemon }
          in
          let project = (ok opened).project.id in
          let%map result =
            Service.fpga_read restarted
              { instance_id; project; operation = Compare { baseline = parent_directory; candidate = child_directory } }
          in
          require
            (match ok result with Compared comparison -> Option.equal Float.equal comparison.delta.wns_ns (Some 3.) | _ -> false)
            "restarted daemon could not compare retained runs")))
;;

let run ~build_jobs ~simulation_fixture () =
  (* One private project, with Build and Test awaited sequentially. Keep the
     nested Dune allocation independent of the outer test runner's [-j]. *)
  require (build_jobs >= 1 && build_jobs <= 2) "RPC test build jobs must be 1 or 2";
  let%bind () = test_legacy_asic_server () in
  let%bind () = test_legacy_simulation_server () in
  let%bind () = test_fpga_rpc () in
  let%bind () = run_bazel_test ~simulation_fixture in
  let instance_id = V1.Daemon_instance_id.of_string "instance-1" in
  let directory = Filename_unix.temp_dir "hardcaml-workbench-rpc-test-" "" in
  let project_root = Filename.concat directory "project" in
  let log_dir = Filename.concat directory "logs" in
  Core_unix.mkdir project_root;
  Out_channel.write_all
    (Filename.concat project_root "dune-project")
    ~data:"(lang dune 3.22)\n(name rpc_transport_test)\n";
  Out_channel.write_all
    (Filename.concat project_root "dune")
    ~data:
      "(rule\n\
       \ (alias all)\n\
       \ (action (progn (echo rpc-log-marker) (echo rpc-log-tail))))\n\
        (rule (alias runtest)\n\
       \ (action (progn (echo rpc-test-marker) (run /bin/sh -c \"exit 7\"))))\n";
  let invocations = ref [] in
  let action_invocation ~root ~environment action =
    let invocation = Dune.action_invocation ~jobs:build_jobs ~root ~environment action in
    invocations := (action, invocation) :: !invocations;
    invocation
  in
  let%bind service =
    Service.create ~action_invocation ~instance_id ~log_dir ~state_dir:directory ()
  in
  let service = Or_error.ok_exn service in
  let rpc = Rpc.create ~application_version:"test" ~instance_id ~service in
  Monitor.protect
    ~finally:(fun () ->
      let%bind () = Service.shutdown service in
      In_thread.run (fun () -> remove_tree directory))
    (fun () ->
      let%bind hello_response, hello_body = call rpc "/api/hello" in
      require
        (Cohttp.Code.code_of_status (Cohttp.Response.status hello_response) = 200)
        "hello failed";
      let hello = decode_exn V1.Hello.Response.t_of_sexp hello_body in
      require
        (List.equal
           String.equal
           hello.capabilities
           [ "snapshot"
           ; "updates"
           ; "open-project"
            ; "submit-job"
             ; V1.Fpga_action.capability
             ; V1.Fpga_read.capability
           ; "refresh-integration"
           ; "generate-rtl"
           ; "cancel-job"
           ; "read-log"
           ; "read-artifact"
           ; "read-hierarchy"
            ; "workspace"
             ; Workspace.Mutation.close_workspaces_capability
             ; Workspace.Mutation.primary_fpga_overview_capability
             ; Workspace.Mutation.fpga_layout_definition_capability
           ; "asic"
            ; Asic.automatic_discovery_capability
            ; Asic.cached_summary_validation_capability
           ; "simulation"
           ; Simulation.automatic_discovery_capability
           ; Preparation.capability
           ; Authoring.capability
           ])
        "hello did not advertise the complete V1 capability set";
      let snapshot = Rpc.snapshot rpc { instance_id } in
      require (Result.is_ok snapshot) "empty snapshot failed";
      let changed = Rpc.snapshot rpc { instance_id = "other" } in
      require
        (match changed with
         | Error error -> V1.Error.Kind.equal error.kind Instance_changed
         | Ok _ -> false)
        "instance mismatch was accepted";
      let cursor = Rpc.cursor rpc in
      let%bind future =
        Rpc.updates
          rpc
          { instance_id
          ; cursor = { cursor with sequence = 1 }
          ; max_events = 1
          ; timeout_ms = 0
          }
      in
      require
        (match future with
         | Error error -> V1.Error.Kind.equal error.kind Invalid_request
         | Ok _ -> false)
        "future cursor was accepted";
      rpc.oldest_sequence <- 1;
      let%bind stale =
        Rpc.updates rpc { instance_id; cursor; max_events = 1; timeout_ms = 0 }
      in
      require
        (match stale with
         | Error error -> V1.Error.Kind.equal error.kind Resync_required
         | Ok _ -> false)
        "stale cursor did not require resync";
      rpc.oldest_sequence <- 0;
      let waiting =
        Rpc.updates rpc { instance_id; cursor; max_events = 1; timeout_ms = 1_000 }
      in
      let%bind () = Clock.after (Time_float.Span.of_ms 10.) in
      Rpc.publish_event rpc (Project_removed (Project_id.of_string "project-1"));
      let%bind published = waiting in
      require
        (match published with
         | Ok
             { events = [ { sequence = 1; event = Project_removed _ } ]
             ; heartbeat = false
             ; _
             } -> true
         | _ -> false)
        "waiting poll did not wake for a published event";
      let cursor = Rpc.cursor rpc in
      let started = Time_ns.now () in
      let%bind heartbeat =
        Rpc.updates rpc { instance_id; cursor; max_events = 1; timeout_ms = 20 }
      in
      require
        (match heartbeat with
         | Ok payload -> payload.heartbeat && List.is_empty payload.events
         | Error _ -> false)
        "poll did not return an empty heartbeat";
      require
        Time_ns.Span.(Time_ns.diff (Time_ns.now ()) started >= of_int_ms 15)
        "poll returned before its timeout";
      let%bind bad_host =
        Rpc.callback
          rpc
          ~body:(Cohttp_async.Body.of_string "")
          ()
          (Cohttp.Request.make
             ~headers:(Cohttp.Header.init_with "host" "example.com")
             (Uri.of_string "/api/hello"))
        |> response_status
      in
      require (Cohttp.Code.code_of_status bad_host = 400) "arbitrary Host was accepted";
      let%bind bad_origin =
        Rpc.callback
          rpc
          ~body:(Cohttp_async.Body.of_string "")
          ()
          (request ~headers:[ "origin", "http://evil.example:8080" ] "/api/hello")
        |> response_status
      in
      require
        (Cohttp.Code.code_of_status bad_origin = 400)
        "cross-origin request was accepted";
      let%bind missing_headers =
        Rpc.callback
          rpc
          ~body:(Cohttp_async.Body.of_string "()")
          ()
          (request ~meth:`POST "/api/v1/snapshot")
        |> response_status
      in
      require
        (Cohttp.Code.code_of_status missing_headers = 400)
        "POST headers were optional";
      let%bind malformed =
        Rpc.callback
          rpc
          ~body:(Cohttp_async.Body.of_string "(malformed)")
          ()
          (request ~meth:`POST ~headers:post_headers "/api/v1/snapshot")
        |> response_status
      in
      require (Cohttp.Code.code_of_status malformed = 400) "malformed body was accepted";
      let%bind oversized =
        Rpc.callback
          rpc
          ~body:(Cohttp_async.Body.of_string "")
          ()
          (request
             ~meth:`POST
             ~headers:
               (("content-length", Int.to_string (V1.max_request_body_bytes + 1))
                :: post_headers)
             "/api/v1/snapshot")
        |> response_status
      in
      require (Cohttp.Code.code_of_status oversized = 413) "oversized body was accepted";
      let%bind streamed_oversized =
        Rpc.callback
          rpc
          ~body:
            (Cohttp_async.Body.of_string
               (String.make (V1.max_request_body_bytes + 1) 'x'))
          ()
          (request ~meth:`POST ~headers:post_headers "/api/v1/snapshot")
        |> response_status
      in
      require
        (Cohttp.Code.code_of_status streamed_oversized = 413)
        "oversized body without Content-Length was accepted";
      let new_routes =
        [ "/api/v1/open-project"
         ; "/api/v1/submit-job"
         ; V1.Fpga_read.rpc_path
        ; "/api/v1/refresh-integration"
        ; "/api/v1/generate-rtl"
        ; "/api/v1/cancel-job"
        ; "/api/v1/read-log"
        ; "/api/v1/read-artifact"
        ; "/api/v1/read-hierarchy"
        ]
      in
      let%bind () =
        Deferred.List.iter new_routes ~how:`Sequential ~f:(fun path ->
          let%map response, _body =
            call rpc ~meth:`POST ~headers:post_headers ~body:"(malformed)" path
          in
          require
            (Cohttp.Code.code_of_status (Cohttp.Response.status response) = 400)
            ("malformed operation body was accepted: " ^ path))
      in
      let other = V1.Daemon_instance_id.of_string "other" in
      let missing_project = Project_id.of_string "missing-project" in
      let missing_job = Job_id.of_string "missing-job" in
      let missing_artifact = Artifact_id.of_string "missing-artifact" in
      let%bind wrong_open_body =
        post
          rpc
          "/api/v1/open-project"
          (V1.Open_project.Request.sexp_of_t
             { instance_id = other
             ; root = project_root
             ; environment = V1.Environment_selection.Inherit_daemon
             })
      in
      require_instance_changed
        (decode_exn V1.Open_project.Response.t_of_sexp wrong_open_body)
        "open-project accepted another daemon instance";
      let%bind wrong_submit_body =
        post
          rpc
          "/api/v1/submit-job"
          (V1.Submit_job.Request.sexp_of_t
             { instance_id = other
             ; project = missing_project
             ; action = Build
             ; submission_key = "wrong-instance"
             })
      in
      require_instance_changed
        (decode_exn V1.Submit_job.Response.t_of_sexp wrong_submit_body)
        "submit-job accepted another daemon instance";
      let%bind wrong_refresh_body =
        post
          rpc
          "/api/v1/refresh-integration"
          (V1.Refresh_integration.Request.sexp_of_t
             { instance_id = other; project = missing_project })
      in
      require_instance_changed
        (decode_exn V1.Refresh_integration.Response.t_of_sexp wrong_refresh_body)
        "refresh-integration accepted another daemon instance";
      let%bind wrong_generate_body =
        post
          rpc
          "/api/v1/generate-rtl"
          (V1.Generate_rtl.Request.sexp_of_t
             { instance_id = other
             ; project = missing_project
             ; target = Target_id.of_string "missing-target"
             ; configuration = Configuration_id.of_string "missing-configuration"
             ; submission_key = "wrong-generate-instance"
             })
      in
      require_instance_changed
        (decode_exn V1.Generate_rtl.Response.t_of_sexp wrong_generate_body)
        "generate-rtl accepted another daemon instance";
      let%bind wrong_cancel_body =
        post
          rpc
          "/api/v1/cancel-job"
          (V1.Cancel_job.Request.sexp_of_t { instance_id = other; job = missing_job })
      in
      require_instance_changed
        (decode_exn V1.Cancel_job.Response.t_of_sexp wrong_cancel_body)
        "cancel-job accepted another daemon instance";
      let%bind wrong_read_body =
        post
          rpc
          "/api/v1/read-log"
          (V1.Read_log.Request.sexp_of_t
             { instance_id = other
             ; job = missing_job
             ; offset = 0
             ; max_records = 1
             ; max_bytes = 1
             })
      in
      require_instance_changed
        (decode_exn V1.Read_log.Response.t_of_sexp wrong_read_body)
        "read-log accepted another daemon instance";
      let%bind wrong_artifact_body =
        post
          rpc
          "/api/v1/read-artifact"
          (V1.Read_artifact.Request.sexp_of_t
             { instance_id = other
             ; artifact = missing_artifact
             ; offset = 0
             ; max_bytes = 1
             })
      in
      require_instance_changed
        (decode_exn V1.Read_artifact.Response.t_of_sexp wrong_artifact_body)
        "read-artifact accepted another daemon instance";
      let%bind missing_artifact_body =
        post
          rpc
          "/api/v1/read-artifact"
          (V1.Read_artifact.Request.sexp_of_t
             { instance_id; artifact = missing_artifact; offset = 0; max_bytes = 1 })
      in
      require
        (match decode_exn V1.Read_artifact.Response.t_of_sexp missing_artifact_body with
         | Error error -> V1.Error.Kind.equal error.kind Not_found
         | Ok _ -> false)
        "unknown artifact did not return not-found";
      let%bind wrong_hierarchy_body =
        post
          rpc
          "/api/v1/read-hierarchy"
          (V1.Read_hierarchy.Request.sexp_of_t
             { instance_id = other; artifact = missing_artifact })
      in
      require_instance_changed
        (decode_exn V1.Read_hierarchy.Response.t_of_sexp wrong_hierarchy_body)
        "read-hierarchy accepted another daemon instance";
      let%bind missing_hierarchy_body =
        post
          rpc
          "/api/v1/read-hierarchy"
          (V1.Read_hierarchy.Request.sexp_of_t
             { instance_id; artifact = missing_artifact })
      in
      require
        (match decode_exn V1.Read_hierarchy.Response.t_of_sexp missing_hierarchy_body with
         | Error error -> V1.Error.Kind.equal error.kind Not_found
         | Ok _ -> false)
        "unknown hierarchy did not return not-found";
      let initial_cursor = { (Rpc.cursor rpc) with sequence = 0 } in
      let%bind opened_body =
        post
          rpc
          "/api/v1/open-project"
          (V1.Open_project.Request.sexp_of_t
             { instance_id
             ; root = project_root
             ; environment = V1.Environment_selection.Inherit_daemon
             })
      in
      let opened = decode_exn V1.Open_project.Response.t_of_sexp opened_body |> ok in
      let authoring_operation ~recipe project destination : Authoring.Request.t =
        Preview
          { target = { destination; project = Some project; object_id = Some "example" }
          ; recipe
          ; name = "example"
          }
      in
      let preview ?(recipe = "controlled-v1") project destination =
        Service.authoring service
          { instance_id; operation = authoring_operation ~recipe project destination }
      in
      let%bind unknown = preview (Project_id.of_string "unknown") project_root in
      require
        (match unknown with Error { kind = Not_found; _ } -> true | _ -> false)
        "authoring accepted an unknown project";
      let%bind mismatch = preview opened.project.id (project_root ^ "-other") in
      require
        (match mismatch with Error { kind = Invalid_request; _ } -> true | _ -> false)
        "authoring allowed a destination outside the selected project";
      let%bind () =
        Deferred.List.iter
          [ Authoring.ip_empty_recipe; Authoring.ip_sample_recipe; Authoring.module_recipe ]
          ~how:`Sequential
          ~f:(fun recipe ->
            let%map r = preview ~recipe opened.project.id (Filename.concat project_root "sub") in
            require
              (match r with Error { kind = Invalid_request; _ } -> true | _ -> false)
              "authoring accepted a subdirectory in place of the bound project root")
      in
      let%bind unconfigured = preview opened.project.id (Filename.concat project_root "new") in
      require
        (match unconfigured with
         | Ok (Failed { kind = Destination_denied; _ }) -> true
         | _ -> false)
        "opening a project granted authoring without host root configuration";
      let preparation_request : Preparation.Request.t =
        { instance_id; project = opened.project.id; operation = Get }
      in
      let%bind preparation_body =
        post rpc Preparation.rpc_path (Preparation.Request.sexp_of_t preparation_request)
      in
      let preparation =
        decode_exn Preparation.Response.t_of_sexp preparation_body |> ok
      in
      require
        (Preparation.Availability.equal
           preparation.availability
           (Unavailable Not_configured)
         && preparation.session_only
         && List.is_empty preparation.history)
        "Preparation availability/history did not round-trip";
      let%bind wrong_preparation =
        post
          rpc
          Preparation.rpc_path
          (Preparation.Request.sexp_of_t
             { preparation_request with instance_id = "other" })
      in
      require_instance_changed
        (decode_exn Preparation.Response.t_of_sexp wrong_preparation)
        "Preparation accepted a stale daemon instance";
      let%bind server = Rpc.start rpc ~port:0 in
      let%bind () =
        Monitor.protect
          ~finally:(fun () -> Cohttp_async.Server.close server)
          (fun () ->
            let client =
              Silver_native_http.Client.create
                (sprintf "http://127.0.0.1:%d" (Cohttp_async.Server.listening_on server))
            in
            let%map result =
              Silver_native_http.Client.preparation client preparation_request
            in
            let received = Or_error.ok_exn result |> ok in
            require
              (Preparation.Snapshot.equal received preparation)
              "Native preparation client used the wrong contract")
      in
      let asic_request : Asic.Request.t =
        { instance_id; project = opened.project.id; operation = Get }
      in
      let timing = Execution_timing.make ~measured_seconds:12.5 ~running:false () in
      let runs =
        [ { Asic.Run.run =
              { backend = Backend_id.of_string "asic"
              ; id = "r"
              ; build = None
              ; label = None
              }
          ; reference = { attempt = "/public/attempt"; stream_id = "r" }
          ; selection = None
          ; cursor = 1
          ; status = "completed"
          ; execution_file = None
          ; error = None
          ; execution_timing = timing
          ; stages =
              [ { id = "synthesis"
                ; name = "Synthesis"
                ; status = Completed
                ; requested = true
                ; reason = None
                ; action = None
                ; execution_timing = timing
                }
              ]
          }
        ]
      in
      let identity =
        Sexp.to_string_mach
          (Sexp.List
             [ Atom project_root
             ; V1.Environment_selection.sexp_of_t Inherit_daemon
             ; List []
             ])
      in
      let timing_analysis : Asic.Timing_analysis.t =
        Silver_backend.Asic_timing_analysis.parse_for_attempt
          ~attempt_id:"r"
          ~execution_file:"/public/execution.json"
          ~execution_sha256:(String.make 64 'b')
          (`Assoc
            [ "execution", `Assoc [ "status", `String "failed" ]
            ; ( "timing_analysis"
              , `Assoc
                  [ "contract", `String "hardcaml-asic.timing-analysis"
                  ; "schema_version", `Int 1
                  ; "attempt_id", `String "r"
                  ; "occurrence_id", `String "r/implementation.signoff"
                  ; "analysis_id", `String "r/post-pnr-sta"
                  ; "source_digest", `String (String.make 64 'a')
                  ; "execution_sha256", `String (String.make 64 'b')
                  ; "execution_file", `String "/public/execution.json"
                  ; "stage", `String "signoff"
                  ; "evidence_scope", `String "terminal_supplementary_not_checkpoint"
                  ; "enclosing_status", `String "failed"
                  ; "status", `String "unavailable"
                  ; "reason", `String "STA unreached"
                  ; "duration", `Null
                  ; "producer", `Null
                  ; "metrics", `List []
                  ; "corners", `List []
                  ; "inventory", `List []
                  ; "timing_goal", `String "unknown"
                  ] )
            ])
        |> Option.value_exn
      in
      let summary : Asic.Summary.t =
        { run = (List.hd_exn runs).run
        ; source_digest = "timing-http-fixture"
        ; execution_file = "/public/execution.json"
        ; plan_identity = None
        ; cell_count = None
        ; cells = []
        ; metrics = []
        ; terminal = None
        ; timing_analysis = Some timing_analysis
        ; timing = []
        ; completion = "failed"
        ; acceptance = "not_evaluated"
        ; producer = "no synthesis checkpoint"
        ; observed_at = "fixture"
        ; freshness = Validated
        }
      in
      let normalized_digest =
        Silver_backend.Asic_public.digest
          (Sexp.to_string_mach (Asic.Summary.sexp_of_t summary))
      in
      let summary_blob =
        Sexp.List
          [ [%sexp "version", (5 : int)]
          ; [%sexp "normalized_digest", (normalized_digest : string)]
          ; [%sexp "summary", (summary : Asic.Summary.t)]
          ]
      in
      Out_channel.write_all
        (Filename.concat
           directory
           ("asic-"
            ^ Silver_backend.Asic_public.digest identity
            ^ "-summary-v1-"
            ^ Silver_backend.Asic_public.digest summary.source_digest
            ^ ".summary.sexp"))
        ~data:(Sexp.to_string_mach summary_blob);
      let registry =
        Sexp.List
          [ [%sexp "version", (1 : int)]
          ; [%sexp "identity", (identity : string)]
          ; [%sexp "runs", (runs : Asic.Run.t list)]
          ; [%sexp "submissions", ([] : (string * Asic.Preview.t * string option) list)]
          ; [%sexp "index", ([ "r", summary.source_digest ] : (string * string) list)]
          ]
      in
      Out_channel.write_all
        (Filename.concat
           directory
           ("asic-" ^ Silver_backend.Asic_public.digest identity ^ ".sexp"))
        ~data:(Sexp.to_string_mach registry);
      let%bind (_ : string) =
        post
          rpc
          "/api/v1/asic"
          (Asic.Request.sexp_of_t
             { asic_request with operation = Load_summary summary.run })
      in
      let rec wait_summary remaining =
        let%bind body = post rpc "/api/v1/asic" (Asic.Request.sexp_of_t asic_request) in
        let snapshot = decode_exn Asic.Response.t_of_sexp body |> ok in
        if not (List.is_empty snapshot.summaries)
        then Deferred.unit
        else (
          require (remaining > 0) "Cached HTTP timing summary did not hydrate";
          let%bind () = Clock.after (Time_float.Span.of_sec 0.01) in
          wait_summary (remaining - 1))
      in
      let%bind () = wait_summary 100 in
      let%bind () =
        Deferred.List.iter
          ~how:`Sequential
          [ None; Some ""; Some "0"; Some "2"; Some "1" ]
          ~f:(fun version ->
            let headers =
              post_headers
              @ Option.value_map version ~default:[] ~f:(fun v ->
                [ Asic.Evidence_metadata.timing_analysis_header, v ])
            in
            let%map _, body =
              call
                rpc
                ~meth:`POST
                ~headers
                ~body:(Sexp.to_string_mach (Asic.Request.sexp_of_t asic_request))
                "/api/v1/asic"
            in
            let snapshot = decode_exn Asic.Response.t_of_sexp body |> ok in
            let actual = (List.hd_exn snapshot.summaries).timing_analysis in
            require
              (Bool.equal
                 (Option.is_some actual)
                 (List.mem
                    [ Some "1"; Some "2" ]
                    version
                    ~equal:(Option.equal String.equal)))
              "Populated timing analysis was not independently negotiated";
            if Option.is_none actual
            then
              require
                (not (String.is_substring body ~substring:"timing_analysis"))
                "Legacy HTTP response retained the new field")
      in
      let%bind () =
        Deferred.List.iter
          ~how:`Sequential
          [ [], false
          ; [ Asic.Evidence_metadata.header, "1" ], false
          ; [ Execution_timing.header, "2" ], false
          ; [ Execution_timing.header, "1" ], true
          ; [ Asic.Evidence_metadata.header, "1"; Execution_timing.header, "1" ], true
          ]
          ~f:(fun (extra, expected) ->
            let%map _, body =
              call
                rpc
                ~meth:`POST
                ~headers:(post_headers @ extra)
                ~body:(Sexp.to_string_mach (Asic.Request.sexp_of_t asic_request))
                "/api/v1/asic"
            in
            let snapshot = decode_exn Asic.Response.t_of_sexp body |> ok in
            let run = List.hd_exn snapshot.runs in
            require
              (Bool.equal (Option.is_some run.execution_timing) expected
               && Bool.equal
                    (Option.is_some (List.hd_exn run.stages).execution_timing)
                    expected)
              "Execution timing was not independently negotiated")
      in
      let%bind simulation_body =
        post
          rpc
          Simulation.rpc_path
          (Simulation.Request.sexp_of_t
             { instance_id; project = opened.project.id; operation = Get })
      in
      let simulation = decode_exn Simulation.Response.t_of_sexp simulation_body |> ok in
      require
        ((not simulation.configured) && List.is_empty simulation.attempts)
        "Unconfigured simulation snapshot failed";
      let%bind simulation_changed =
        post
          rpc
          Simulation.rpc_path
          (Simulation.Request.sexp_of_t
             { instance_id = "other"; project = opened.project.id; operation = Get })
      in
      require_instance_changed
        (decode_exn Simulation.Response.t_of_sexp simulation_changed)
        "Simulation omitted instance fence";
      let%bind simulation_discover =
        post
          rpc
          Simulation.rpc_path
          (Simulation.Request.sexp_of_t
             { instance_id; project = opened.project.id; operation = Discover })
      in
      require
        (match decode_exn Simulation.Response.t_of_sexp simulation_discover with
         | Error error -> V1.Error.Kind.equal error.kind Unsupported_operation
         | Ok _ -> false)
        "Simulation discovery invented a provider";
      require
        (V1.Environment_selection.equal opened.environment.selection Inherit_daemon)
        "open-project did not preserve inherited environment selection";
      require
        (not (List.is_empty opened.workspace.contexts))
        "Dune workspace had no contexts";
      let%bind submitted_body =
        post
          rpc
          "/api/v1/submit-job"
          (V1.Submit_job.Request.sexp_of_t
             { instance_id
             ; project = opened.project.id
             ; action = Build
             ; submission_key = "rpc-build"
             })
      in
      let submitted = decode_exn V1.Submit_job.Response.t_of_sexp submitted_body |> ok in
      let%bind final_snapshot =
        wait_for_terminal_snapshot rpc instance_id submitted.job.id
      in
      let final_job =
        List.find_exn final_snapshot.jobs ~f:(fun (job : Job.t) ->
          Job_id.equal job.id submitted.job.id)
      in
      require
        (Job.State.equal final_job.state Complete)
        "transport build did not complete";
      let%bind read_body =
        post
          rpc
          "/api/v1/read-log"
          (V1.Read_log.Request.sexp_of_t
             { instance_id
             ; job = submitted.job.id
             ; offset = 0
             ; max_records = V1.max_log_records
             ; max_bytes = V1.max_log_bytes
             })
      in
      let log = decode_exn V1.Read_log.Response.t_of_sexp read_body |> ok in
      let log_text =
        log.records
        |> List.map ~f:(fun record -> record.V1.Read_log.Record.data)
        |> String.concat
      in
      require log.eof "completed job log was not at EOF";
      require
        (String.is_substring log_text ~substring:"rpc-log-marker")
        "read-log route did not return Dune action output";
      let%bind cancelled_body =
        post
          rpc
          "/api/v1/cancel-job"
          (V1.Cancel_job.Request.sexp_of_t { instance_id; job = submitted.job.id })
      in
      let cancelled = decode_exn V1.Cancel_job.Response.t_of_sexp cancelled_body |> ok in
      require
        (Job.equal cancelled.job final_job)
        "cancel-job did not return the current terminal job";
      let%bind updates_body =
        post
          rpc
          "/api/v1/updates"
          (V1.Updates.Request.sexp_of_t
             { instance_id
             ; cursor = initial_cursor
             ; max_events = V1.max_update_events
             ; timeout_ms = 0
             })
      in
      let updates = decode_exn V1.Updates.Response.t_of_sexp updates_body |> ok in
      let last_project =
        List.filter_map updates.events ~f:(fun event ->
          match event.V1.Event.event with
          | Project_upsert project -> Some project
          | _ -> None)
        |> List.last_exn
      in
      let last_job =
        List.filter_map updates.events ~f:(fun event ->
          match event.V1.Event.event with
          | Job_upsert job when Job_id.equal job.id submitted.job.id -> Some job
          | _ -> None)
        |> List.last_exn
      in
      require
        (Project.equal last_project (List.hd_exn final_snapshot.projects))
        "populated snapshot project disagreed with transport events";
      require
        (Job.equal last_job final_job)
        "populated snapshot job disagreed with transport events";
      require
        (V1.Cursor.equal updates.next_cursor final_snapshot.cursor)
        "populated snapshot cursor disagreed with transport events";
      require
        (not
           (String.is_substring
              (Sexp.to_string (V1.Snapshot.Payload.sexp_of_t final_snapshot))
              ~substring:"rpc-log-marker"))
        "snapshot exposed log bytes";
      let%bind test_body =
        post
          rpc
          "/api/v1/submit-job"
          (V1.Submit_job.Request.sexp_of_t
             { instance_id
             ; project = opened.project.id
             ; action = Test
             ; submission_key = "rpc-test"
             })
      in
      let tested = decode_exn V1.Submit_job.Response.t_of_sexp test_body |> ok in
      let%bind test_snapshot = wait_for_terminal_snapshot rpc instance_id tested.job.id in
      let test_job =
        List.find_exn test_snapshot.jobs ~f:(fun (job : Job.t) ->
          Job_id.equal job.id tested.job.id)
      in
      require
        (Job.State.equal test_job.state Failed)
        "failing nested Test did not reach a terminal failure";
      let%bind test_log_body =
        post
          rpc
          "/api/v1/read-log"
          (V1.Read_log.Request.sexp_of_t
             { instance_id
             ; job = tested.job.id
             ; offset = 0
             ; max_records = V1.max_log_records
             ; max_bytes = V1.max_log_bytes
             })
      in
      let test_log = decode_exn V1.Read_log.Response.t_of_sexp test_log_body |> ok in
      let test_log_text =
        test_log.records
        |> List.map ~f:(fun record -> record.V1.Read_log.Record.data)
        |> String.concat
      in
      require
        (test_log.eof
         && String.is_substring test_log_text ~substring:"rpc-test-marker")
        "nested Test failed before executing its fixture action";
      require
        (List.length !invocations = 2)
        "RPC actions did not each construct exactly one invocation";
      List.iter !invocations ~f:(fun (action, invocation) ->
        let alias =
          match action with
          | V1.Dune_action.Build -> "@all"
          | Test -> "@runtest"
          | Run_fpga _ -> failwith "Unexpected FPGA request"
        in
        require
          (List.equal
             String.equal
             invocation.argv
             [ "dune"
             ; "build"
             ; "-j" ^ Int.to_string build_jobs
             ; "--root"
             ; project_root
             ; "--no-buffer"
             ; alias
             ])
          "RPC nested action exceeded or lost its explicit job budget");
      let%map unknown =
        Rpc.callback
          rpc
          ~body:(Cohttp_async.Body.of_string "")
          ()
          (request "/api/v2/snapshot")
        |> response_status
      in
      require
        (Cohttp.Code.code_of_status unknown = 404)
        "unknown version was not rejected")
;;

let command =
  Command.async
    ~summary:"Test V1 RPC behavior"
     (let%map_open.Command build_jobs =
        flag "-build-jobs" (optional_with_default 1 int) ~doc:"N nested Dune jobs (1 or 2)"
      and simulation_fixture =
        flag
          "-simulation-fixture"
          (optional_with_default "backend/test/simulation_provider_fixture.py" string)
          ~doc:"PATH simulation provider fixture"
      and bazel_directory =
        flag "-bazel-directory" (optional string) ~doc:"DIR private Bazel test fixture"
      in
      let simulation_fixture = Filename_unix.realpath simulation_fixture in
      fun () ->
        match bazel_directory with
        | None -> run ~build_jobs ~simulation_fixture ()
        | Some directory -> test_bazel_project ~simulation_fixture ~directory)
;;
let () = Command_unix.run command

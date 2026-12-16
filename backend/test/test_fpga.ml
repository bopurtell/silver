open! Core
open Silver_protocol
module C = Silver_backend.Fpga_catalog
module R = Silver_backend.Fpga_run
module A = V1.Fpga_action
module M = V1.Fpga_run

let catalog =
  {|{"schema_version":1,"executable":"fpga/fpga.exe",
      "ip":[{"id":"counter","library":"counter","directory":"."}],
      "boards":[{"id":"arty","part":"xc7a100tcsg324-1","directory":"fpga"}],
      "images":[{"id":"demo","board":"arty","top":"_top$0","directory":"fpga",
                 "constraints":["fpga/demo.xdc"],"uses":["counter"]}],
      "synthesis":[{"id":"counter","part":"xc7a100tcsg324-1","top":"counter",
                    "directory":".","uses":["counter"]}]}|}
;;

let ok = function Ok value -> value | Error reason -> failwith reason

let test_modern ~root ~load =
  let modern =
    String.substr_replace_first catalog ~pattern:{|"ip":|}
      ~with_:{|"profiles":[{"id":"default","label":"Default"},{"id":"fast","label":"Fast"}],"ip":|}
  in
  let flow =
    List.map [ A.Kind.Image; Synthesis ] ~f:(fun kind ->
      `Assoc [ "kind", `String (A.Kind.name kind)
             ; "stages", `List (List.map (C.default_stages kind) ~f:(fun row ->
                 `Assoc [ "id", `String (M.Step.name row.id)
                        ; "label", `String row.label
                        ; "through", `String (A.Stage.name row.through) ])) ])
  in
  let modern =
    Yojson.Safe.to_string (`Assoc (("flows", `List flow) ::
      C.fields (Yojson.Safe.from_string modern)))
  in
  let reject pattern with_ =
    assert (Result.is_error (load (String.substr_replace_first modern ~pattern ~with_)))
  in
  reject {|"id":"default"|} {|"id":"base"|};
  reject {|"id":"fast"|} {|"id":"default"|};
  reject {|"id":"route"|} {|"id":"place"|};
  reject {|"through":"implement"|} {|"through":"synth"|};
  reject {|"kind":"synthesis"|} {|"kind":"image"|};
  let declared : C.t = Option.value_exn (load modern |> ok) in
  let action : A.t =
    { kind = Image; id = "demo"; stage = Synth; catalog_digest = declared.digest
    ; profile = Some "fast"; resume = None }
  in
  let job id = Job_id.of_string id in
  let allocate id action = R.allocate ~root ~environment:Inherit_daemon ~job:(job id) action in
  let allocate id action = allocate id action |> ok in
  assert (C.supports_profiles declared);
  assert (List.length (C.stages declared Image) = 7);
  assert (Result.is_error (C.resolve ~root { action with profile = Some "unknown" }));
  let parent = allocate "parent" action in
  let mkdir run = Core_unix.mkdir (Filename.concat root (R.output run)) in
  let write run path data =
    Out_channel.write_all (Filename.concat (Filename.concat root (R.output run)) path) ~data
  in
  let publish run rows =
    let rows =
      List.map rows ~f:(fun (id, status) ->
        `Assoc [ "id", `String id; "status", `String status; "duration_ms", `Int 10 ])
    in
    write run "progress.json"
      (Yojson.Safe.to_string (`Assoc [ "schema_version", `Int 1; "stages", `List rows ]))
  in
  let result run ~stage ~artifact ~profile ~wns =
    write run "result.json" (sprintf
      {|{"schema_version":1,"kind":"image","id":"demo","stage":"%s","part":"xc7a100tcsg324-1",
         "top":"_top$0","profile":"%s","artifacts":["design.v","%s"],"bram":0.5,"lut":3,
         "wns_ns":%g,"whs_ns":0.2,"drc_errors":0,"tool_version":"Vivado 2025.2",
         "input_digest":"checked-input"}|} stage profile artifact wns)
  in
  let inspect ?(active_jobs = []) (run : R.t) =
    R.snapshot ~active_jobs ~root ~directory:run.directory () |> ok
  in
  let resume (run : R.t) =
    R.allocate ~root ~environment:Inherit_daemon ~job:(job "candidate")
      { action with stage = Implement; resume = Some run.directory }
  in
  assert (M.equal_lifecycle (inspect parent).lifecycle Interrupted);
  let queued = inspect ~active_jobs:[ job "parent" ] parent in
  assert (M.equal_lifecycle queued.lifecycle Active);
  assert (List.count queued.stages ~f:(fun row -> row.requested) = 2);
  mkdir parent;
  write parent "design.v" "// RTL";
  write parent "post_synth.dcp" "fake checkpoint";
  write parent "private.txt" "not a published artifact";
  let preview filename = R.preview ~root ~directory:parent.directory ~artifact:(Some filename) in
  assert (Result.is_error (preview "private.txt"));
  assert (Result.is_error (preview "../../fpga/demo.xdc"));
  publish parent [ "rtl", "complete"; "synth", "running" ];
  let live = inspect ~active_jobs:[ job "parent" ] parent in
  assert (List.exists live.stages ~f:(fun row ->
    M.Step.equal row.stage.id Synth && M.equal_status row.status Running));
  assert (Result.is_error (resume parent));
  result parent ~stage:"synth" ~artifact:"post_synth.dcp" ~profile:"fast" ~wns:(-0.5);
  assert (Result.is_error (R.check_result parent));
  publish parent [ "rtl", "running"; "synth", "complete" ];
  assert (not (List.is_empty (inspect parent).diagnostics));
  publish parent [ "rtl", "complete"; "synth", "complete"; "place", "complete" ];
  assert (Result.is_error (R.check_result parent));
  publish parent [ "rtl", "complete"; "synth", "complete"; "synth", "complete" ];
  assert (Result.is_error (R.check_result parent));
  publish parent [ "rtl", "complete"; "synth", "reused" ];
  assert (Result.is_error (R.check_result parent));
  publish parent [ "rtl", "complete"; "synth", "complete" ];
  result parent ~stage:"synth" ~artifact:"post_synth.dcp" ~profile:"default" ~wns:(-0.5);
  assert (Result.is_error (R.check_result parent));
  result parent ~stage:"synth" ~artifact:"post_synth.dcp" ~profile:"fast" ~wns:(-0.5);
  ignore (R.check_result parent |> ok : R.result);
  ok (R.finish parent Complete None);
  let legacy = allocate "interrupted" action in
  let legacy_receipt =
    sprintf {|((job interrupted)
               (action ((kind Image)(id demo)(stage Synth)(catalog_digest %s)))
               (environment Inherit_daemon)(part xc7a100tcsg324-1)(top _top$0)(outcome ()))|}
      declared.digest
  in
  Out_channel.write_all (Filename.concat root (Filename.concat legacy.directory R.receipt_name))
    ~data:legacy_receipt;
  let interrupted = inspect legacy in
  assert (M.equal_lifecycle interrupted.lifecycle Interrupted);
  assert (String.equal "default" interrupted.profile);
  write parent "evidence.json"
    {|{"clocks":[{"name":"clk","period_ns":10}],"paths":[{"from":"A","to":"B","slack_ns":-0.5}],
        "hierarchy":[{"name":"top/sync","ff":2,"bram":0.5}]}|};
  let baseline = inspect parent in
  assert (baseline.validated && M.equal_assessment baseline.timing Violated);
  assert (M.equal_assessment baseline.drc Passed && Float.equal 0.5 (Option.value_exn baseline.metrics.bram));
  assert (List.length baseline.evidence.clocks = 1 && List.length baseline.evidence.paths = 1);
  assert (Float.equal 0.5 (Option.value_exn (List.hd_exn baseline.evidence.hierarchy).bram));
  assert (Result.is_error (R.compare ~baseline ~candidate:interrupted));
  assert (Result.is_error (R.compare ~baseline ~candidate:{ baseline with part = "other" }));
  assert (Result.is_error (R.allocate ~root ~environment:Inherit_daemon ~job:(job "wrong-profile")
    { action with profile = None; stage = Implement; resume = Some parent.directory }));
  assert (Result.is_error (R.allocate ~root ~environment:Inherit_daemon ~job:(job "wrong-endpoint")
    { action with resume = Some parent.directory }));
  assert (Result.is_error (R.allocate ~root ~environment:Inherit_daemon ~job:(job "escape")
    { action with stage = Implement; resume = Some ("../" ^ parent.directory) }));
  let candidate = resume parent |> ok in
  assert (Option.equal String.equal candidate.resume_output (Some (R.output parent)));
  let invocation =
    Silver_adapters.Dune_adapter.fpga_invocation ?resume_output:candidate.resume_output
      ~root ~environment:Inherit_daemon ~executable:candidate.executable ~output:(R.output candidate)
      candidate.receipt.action
  in
  assert (String.equal (List.last_exn invocation.argv) (R.output parent));
  assert (List.equal String.equal (List.drop invocation.argv (List.length invocation.argv - 4))
    [ "--profile"; "fast"; "--resume"; R.output parent ]);
  let checkpoint = Filename.concat root (Filename.concat (R.output parent) "post_synth.dcp") in
  Core_unix.unlink checkpoint;
  assert (Result.is_error (R.preflight candidate));
  write parent "post_synth.dcp" "fake checkpoint";
  ok (R.preflight candidate);
  mkdir candidate;
  write candidate "design.v" "// RTL";
  write candidate "post_route.dcp" "next checkpoint";
  publish candidate
    [ "rtl", "complete"; "synth", "reused"; "opt", "complete"; "place", "complete"
    ; "route", "complete"; "checks", "complete" ];
  result candidate ~stage:"implement" ~artifact:"post_route.dcp" ~profile:"fast" ~wns:0.5;
  ignore (R.check_result candidate |> ok : R.result);
  ok (R.finish candidate Complete None);
  let candidate_snapshot = inspect candidate in
  assert (Option.equal String.equal candidate_snapshot.parent (Some parent.directory));
  assert (M.equal_assessment candidate_snapshot.timing Passed);
  let comparison = R.compare ~baseline ~candidate:candidate_snapshot |> ok in
  assert (Option.equal Float.equal comparison.delta.wns_ns (Some 1.));
  assert (Option.is_none comparison.delta.ths_ns);
  write candidate "evidence.json" {|{"clocks":[{"name":"bad","period_ns":-4}]}|};
  let damaged_evidence = inspect candidate in
  assert (damaged_evidence.validated && not (List.is_empty damaged_evidence.diagnostics));
  let alias = Filename.concat R.base "run-alias" in
  Core_unix.symlink ~target:(Filename.concat root parent.directory) ~link_name:(Filename.concat root alias);
  assert (Result.is_error (R.snapshot ~root ~directory:alias ()));
  let failed = allocate "failed" action in
  mkdir failed;
  write failed "vivado.log" "Failed during synthesis";
  write failed "long.rpt" (String.make (70 * 1024) 'x');
  publish failed [ "rtl", "complete"; "synth", "failed" ];
  ok (R.finish failed Failed (Some "exit 1"));
  let retained = inspect failed in
  assert (M.equal_lifecycle retained.lifecycle (Finished Failed));
  assert (List.mem retained.artifacts "vivado.log" ~equal:String.equal);
  assert (Option.equal String.equal retained.failure (Some "exit 1"));
  assert (not retained.validated && Result.is_error (resume failed));
  let text, truncated =
    R.preview ~root ~directory:failed.directory ~artifact:(Some "long.rpt") |> ok
  in
  assert (truncated && String.length text = 64 * 1024);
  let names =
    R.snapshots ~root ~target:(Some (Image, "demo")) () |> ok
    |> List.map ~f:(fun (run : M.snapshot) -> run.directory)
  in
  assert (List.mem names parent.directory ~equal:String.equal);
  assert (not (List.mem names alias ~equal:String.equal));
  Core_unix.unlink (Filename.concat root C.filename);
  assert ((inspect parent).validated && (inspect candidate).validated)
;;

let () =
  let root = Filename_unix.temp_dir "silver-fpga-test-" "" in
  Exn.protect ~finally:(fun () ->
    Core_unix.fork_exec ~prog:"rm" ~argv:[ "rm"; "-rf"; "--"; root ] ()
    |> Core_unix.waitpid_exn)
    ~f:(fun () ->
      let at = Filename.concat root in
      let config = at C.filename in
      assert (Option.is_none (C.load ~root |> ok));
      Core_unix.mkdir (at "fpga");
      Out_channel.write_all (at "fpga/demo.xdc") ~data:"";
      let load text = Out_channel.write_all config ~data:text; C.load ~root in
      let reject pattern with_ =
        let text = String.substr_replace_first catalog ~pattern ~with_ in
        assert (Result.is_error (load text))
      in
      reject {|":1,"executable"|} {|":2,"executable"|};
      reject {|":1,"executable"|} {|":1,"schema_version":1,"executable"|};
      reject "fpga/fpga.exe" "../fpga.exe";
      reject {|["counter"]|} {|["missing"]|};
      reject {|"board":"arty"|} {|"board":"missing"|};
      reject "fpga/demo.xdc" "fpga/none.xdc";
      Core_unix.symlink ~target:(at "fpga/demo.xdc") ~link_name:(at "fpga/link.xdc");
      reject "fpga/demo.xdc" "fpga/link.xdc";
      let declared = Option.value_exn (load catalog |> ok) in
      let action : A.t =
        { kind = Image; id = "demo"; stage = Rtl; catalog_digest = declared.digest
        ; profile = None; resume = None }
      in
      assert (Result.is_error (C.resolve ~root { action with id = "unknown" }));
      assert (Result.is_error
        (C.resolve ~root { action with kind = Synthesis; id = "counter"; stage = Implement }));
      assert (Result.is_error (C.resolve ~root { action with catalog_digest = "stale" }));
      let job = Job_id.of_string "test-job" in
      let run = R.allocate ~root ~environment:Inherit_daemon ~job action |> ok in
      let next = R.allocate ~root ~environment:Inherit_daemon ~job action |> ok in
      assert (not (String.equal run.directory next.directory));
      ok (R.preflight run);
      let invocation =
        Silver_adapters.Dune_adapter.fpga_invocation ~root ~environment:(Opam_switch "fpga")
          ~executable:run.executable ~output:(R.output run) action
      in
      assert (List.equal String.equal invocation.argv
        [ "opam"; "exec"; "--switch=fpga"; "--set-switch"; "--"; "dune"
        ; "exec"; "--root"; root; "./fpga/fpga.exe"; "--"; "run"; "image"; "demo"
        ; "rtl"; "--output"; R.output run ]);
      assert (Result.is_error (R.check_result run));
      let output = at (R.output run) in
      Core_unix.mkdir output;
      assert (Result.is_error (R.preflight run));
      Out_channel.write_all (Filename.concat output "design.v") ~data:"// RTL";
      let result path =
        sprintf {|{"schema_version":1,"kind":"image","id":"demo","stage":"rtl",
          "part":"xc7a100tcsg324-1","top":"_top$0","artifacts":["%s"],"wns_ns":-1.2}|} path
        |> fun data -> Out_channel.write_all (Filename.concat output "result.json") ~data
      in
      result "../console.log";
      assert (Result.is_error (R.check_result run));
      Core_unix.symlink ~target:(Filename.concat output "design.v")
        ~link_name:(Filename.concat output "link.v");
      result "link.v";
      assert (Result.is_error (R.check_result run));
      result "design.v";
      let reported = ok (R.check_result run) in
      assert (List.equal String.equal reported.artifacts [ "design.v" ]);
      let _, pending =
        R.history ~root ~target:(Some (Image, "demo")) |> ok
        |> List.find_exn ~f:(fun (path, _) -> String.equal path run.directory)
      in
      assert (Option.is_none pending.outcome);
      ok (R.finish run Complete None);
      let receipt = ok (R.read_receipt ~root ~directory:run.directory) in
      assert (Option.exists receipt.outcome ~f:(fun (state, _) -> Job.State.equal state Complete));
      assert (String.equal "// RTL"
        (fst (ok (R.preview ~root ~directory:run.directory ~artifact:(Some "design.v")))));
       ignore (load (catalog ^ "\n") |> ok : C.t option);
       assert (Result.is_error (R.preflight next));
       test_modern ~root ~load)
;;

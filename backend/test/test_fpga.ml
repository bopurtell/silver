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

let test_legacy_clock_sexp () =
  let clock = Sexp.of_string "((name clock_i) (period_ns 8))" |> M.clock_of_sexp in
  assert (M.equal_clock clock
    { name = "clock_i"; period_ns = 8.; kind = None; source = None; master = None
    ; wns_ns = None; whs_ns = None });
  let path = Sexp.of_string "((from Q) (to_ D) (slack_ns 1) (delay_type Setup))" |> M.timing_path_of_sexp in
  assert (Option.is_none path.from_clock && Option.is_none path.to_clock)
;;

let test_legacy_clocks ~root (declared : C.t) =
  let new_run stage =
    let action : A.t =
      { kind = Image; id = "demo"; stage; catalog_digest = declared.digest
      ; profile = None; resume = None }
    in
    let job = Job_id.of_string ("clock-test-" ^ A.Stage.name stage) in
    let run = R.allocate ~root ~environment:Inherit_daemon ~job action |> ok in
    Core_unix.mkdir (Filename.concat root (R.output run));
    ok (R.finish run Complete None);
    run
  in
  let run = new_run Bitstream in
  let output = Filename.concat root (R.output run) in
  let write_for run path data =
    Out_channel.write_all (Filename.concat root (Filename.concat (R.output run) path)) ~data
  in
  let publish_for (run : R.t) artifacts =
    let artifacts = Yojson.Safe.to_string (`List (List.map artifacts ~f:(fun name -> `String name))) in
    write_for run "result.json" (sprintf
      {|{"schema_version":1,"kind":"image","id":"demo","stage":"%s","part":"xc7a100tcsg324-1",
         "top":"_top$0","artifacts":%s,"wns_ns":-19,"whs_ns":-23}|}
      (A.Stage.name run.receipt.action.stage) artifacts)
  in
  let write = write_for run in
  let publish = publish_for run in
  let inspect () = R.snapshot ~root ~directory:run.directory () |> ok in
  let clock name =
    List.find_exn (inspect ()).evidence.clocks ~f:(fun (clock : M.clock) -> String.equal clock.name name)
  in
  let expect (clock : M.clock) ~kind ~source ~wns ~whs =
    assert (Option.equal String.equal clock.kind kind);
    assert (Option.equal String.equal clock.source source);
    assert (Option.equal Float.equal clock.wns_ns wns);
    assert (Option.equal Float.equal clock.whs_ns whs)
  in
  let report rows =
    {|--------------------------
| Intra Clock Table
| -----------------
--------------------------

Clock                 WNS(ns)      TNS(ns)  TNS Failing Endpoints  TNS Total Endpoints      WHS(ns)      THS(ns)  THS Failing Endpoints  THS Total Endpoints     WPWS(ns)     TPWS(ns)  TPWS Failing Endpoints  TPWS Total Endpoints
-----                 -------      -------  ---------------------  -------------------      -------      -------  ---------------------  -------------------     --------     --------  ----------------------  --------------------
|} ^ rows ^
    {|

--------------------------
| Inter Clock Table
| -----------------
--------------------------
board sibling -10 0 0 3 -20 0 0 3
| Other Path Groups Table
**async_default** board board -13 0 0 3 -21 0 0 3
|}
  in
  let route = "post_route_timing.rpt" in
  let synth = "post_synth_timing.rpt" in
  let xdc = "input-01.xdc" in
  let evidence = "evidence.json" in
  let old_clocks =
    {|{"clocks":[{"name":"board","period_ns":10},{"name":"sibling","period_ns":40},
        {"name":"generated_test","period_ns":2},{"name":"pulse_only","period_ns":10},
        {"name":"virtual","period_ns":40}],"paths":[{"from":"clk_port","to":"D","slack_ns":-0.7}]}|}
  in
  let row name wns whs =
    sprintf "%-16s%13s%13s%23s%21s%13s%13s%23s%21s%13s%13s%24s%22s"
      name wns "0" "0" "3" whs "0" "0" "3" "3" "0" "0" "3"
  in
  let route_rows =
    String.concat ~sep:"\n"
      [ row "board" "-0.7" "0.22"
      ; row "sibling" "8" "N/A"
      ; "  generated_test       -0.787       -9.375                     18                   20        0.213        0.000                      0                   20        0.500        0.000                       0                    20"
      ; "pulse_only                                                                                                                                                          4.500        0.000                       0                     2"
      ]
  in
  let synth_report = report (row "board" "1.2" "0.3") in
  let constraints =
    "set_property -dict {PACKAGE_PIN E3 IOSTANDARD LVCMOS33} [get_ports clk_port]\n\
     create_clock -period 10 -name board -waveform {0 5} [get_ports clk_port]\n\
     create_clock -name sibling -period 41 [get_ports {other_port}]\n\
     set_clock_groups -asynchronous \\\n -group [get_clocks board] -group [get_clocks sibling]\n\
     # create_clock -period 40 -name virtual [get_ports invented]"
  in
  write route (report route_rows);
  write synth synth_report;
  write xdc constraints;
  publish [ route; synth; xdc ];
  assert (List.is_empty (inspect ()).evidence.clocks);
  write evidence old_clocks;
  let enriched = inspect () in
  assert (enriched.validated && List.is_empty enriched.diagnostics);
  expect (clock "board") ~kind:(Some "primary") ~source:(Some "clk_port") ~wns:(Some (-0.7)) ~whs:(Some 0.22);
  expect (clock "sibling") ~kind:None ~source:None ~wns:(Some 8.) ~whs:None;
  expect (clock "generated_test") ~kind:None ~source:None ~wns:(Some (-0.787)) ~whs:(Some 0.213);
  expect (clock "pulse_only") ~kind:None ~source:None ~wns:None ~whs:None;
  expect (clock "virtual") ~kind:None ~source:None ~wns:None ~whs:None;
  List.iter [ A.Stage.Rtl, None, None; Synth, Some 1.2, Some 0.3; Implement, Some (-0.7), Some 0.22 ]
    ~f:(fun (stage, wns, whs) ->
      let other = new_run stage in
      write_for other route (report route_rows);
      write_for other synth synth_report;
      write_for other evidence old_clocks;
      publish_for other [ route; synth ];
      let snapshot = R.snapshot ~root ~directory:other.directory () |> ok in
      assert snapshot.validated;
      expect (List.hd_exn snapshot.evidence.clocks) ~kind:None ~source:None ~wns ~whs);
  let old_path = List.hd_exn enriched.evidence.paths in
  assert (Option.is_none old_path.from_clock && Option.is_none old_path.to_clock);
  let history =
    R.snapshots ~root ~target:None () |> ok
    |> List.find_exn ~f:(fun row -> String.equal row.directory run.directory)
  in
  assert (List.is_empty history.evidence.clocks);
  let malformed_reports =
    [ report (route_rows ^ "\n" ^ row "board" "1" "1")
    ; report (row "board" "NaN" "broken")
    ; report "board 1 0 0 3 1 0 0 3 3 0 0 3"
    ; String.prefix (report route_rows) 480
    ; report route_rows ^ String.make (2 * 1024 * 1024) ' '
    ]
  in
  List.iter malformed_reports ~f:(fun text ->
    write route text;
    expect (clock "board") ~kind:(Some "primary") ~source:(Some "clk_port") ~wns:None ~whs:None);
  write route (report route_rows);
  publish [ synth; xdc ];
  expect (clock "board") ~kind:(Some "primary") ~source:(Some "clk_port") ~wns:None ~whs:None;
  publish [];
  expect (clock "board") ~kind:None ~source:None ~wns:None ~whs:None;
  publish [ route; xdc ];
  List.iter
    [ "if {0} {\ncreate_clock -period 10 -name board [get_ports false_port]\n}"
    ; constraints ^ "\ncreate_clock -period 10 -name board [get_ports other_port]"
    ; constraints ^ "\nset_property FOO nested{[source foreign.tcl]}"
    ]
    ~f:(fun xdc_text ->
      write xdc xdc_text;
      expect (clock "board") ~kind:None ~source:None ~wns:(Some (-0.7)) ~whs:(Some 0.22));
  write xdc constraints;
  Core_unix.symlink ~target:route ~link_name:(Filename.concat output "report-link.rpt");
  List.iter [ "../output/" ^ route; "report-link.rpt"; "missing.rpt" ] ~f:(fun unsafe ->
    publish [ route; xdc; unsafe ];
    assert (not (inspect ()).validated);
    expect (clock "board") ~kind:None ~source:None ~wns:None ~whs:None);
  publish [ route; xdc ];
  write evidence
    {|{"clocks":[{"name":"board","period_ns":10,"kind":"generated","source":"u_clk/OUT","master":"input","wns_ns":-0.3},
                 {"name":"sibling","period_ns":40,"kind":"unknown"}],
       "paths":[{"from":"Q","to":"D","slack_ns":-0.3,"from_clock":"input","to_clock":"board"},
                {"from":"Q","to":"D","slack_ns":0,"to_clock":"board"}]}|};
  let modern = inspect () in
  expect (clock "board") ~kind:(Some "generated") ~source:(Some "u_clk/OUT") ~wns:(Some (-0.3)) ~whs:None;
  expect (clock "sibling") ~kind:(Some "unknown") ~source:None ~wns:None ~whs:None;
  assert (Option.equal String.equal (clock "board").master (Some "input"));
  let first, second = match modern.evidence.paths with [ a; b ] -> a, b | _ -> assert false in
  assert (Option.equal String.equal first.from_clock (Some "input"));
  assert (Option.equal String.equal first.to_clock (Some "board"));
  assert (Option.is_none second.from_clock && Option.equal String.equal second.to_clock (Some "board"));
  List.iter
    [ {|"clocks":[{"name":"board","period_ns":10,"kind":"estimated"}]|}
    ; {|"clocks":[{"name":"board","period_ns":10,"source":""}]|}
    ; {|"clocks":[{"name":"board","period_ns":10,"master":null}]|}
    ; {|"clocks":[{"name":"board","period_ns":10,"wns_ns":"0.5"}]|}
    ; {|"clocks":[{"name":"board","period_ns":10,"whs_ns":Infinity}]|}
    ; {|"paths":[{"from":"Q","to":"D","slack_ns":0,"from_clock":"a\nb"}]|}
    ; {|"paths":[{"from":"Q","to":"D","slack_ns":0,"to_clock":10}]|}
    ]
    ~f:(fun invalid ->
      write evidence ("{" ^ invalid ^ "}");
      let snapshot = inspect () in
      assert (snapshot.validated && not (List.is_empty snapshot.diagnostics));
      assert (List.is_empty snapshot.evidence.clocks && List.is_empty snapshot.evidence.paths))
;;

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
  test_legacy_clock_sexp ();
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
      test_legacy_clocks ~root declared;
      ignore (load (catalog ^ "\n") |> ok : C.t option);
      assert (Result.is_error (R.preflight next));
      test_modern ~root ~load)
;;

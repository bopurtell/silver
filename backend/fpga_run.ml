open! Core
open Silver_protocol
module C = Fpga_catalog
module Action = V1.Fpga_action
module Run = V1.Fpga_run

let base = "_build/silver-fpga"
let log_name = "console.log"
let output_name = "output"
let receipt_name = "silver-run.sexp"
let run_prefix = "run"

type receipt =
  { job : Job_id.t
  ; action : Action.t
  ; environment : V1.Environment_selection.t
  ; part : string
  ; top : string
  ; outcome : (Job.State.t * string option) option
  ; stages : Run.stage list option [@sexp.option]
  ; modern : bool [@default false] [@sexp_drop_default Bool.equal]
  ; created_at : float option [@sexp.option]
  }
[@@deriving sexp]

type t =
  { root : string
  ; directory : string
  ; executable : string
  ; resume_output : string option
  ; receipt : receipt
  }

let persist ~root ~directory receipt =
  let directory = C.path ~root directory in
  let temporary = Filename_unix.temp_file ~in_dir:directory ".silver-run-" ".tmp" in
  Exn.protect ~finally:(fun () ->
    match Core_unix.unlink temporary with
    | () -> ()
    | exception Core_unix.Unix_error (ENOENT, _, _) -> ()) ~f:(fun () ->
    Out_channel.write_all temporary ~data:(Sexp.to_string (sexp_of_receipt receipt));
    Core_unix.rename ~src:temporary ~dst:(Filename.concat directory receipt_name))
;;

let output t = Filename.concat t.directory output_name
let log t = Filename.concat (Filename.concat t.root t.directory) log_name

let run_directory directory =
  match C.components directory with
  | [ "_build"; "silver-fpga"; name ]
    when String.is_prefix name ~prefix:run_prefix
         && String.length name > String.length run_prefix ->
    ignore (C.identifier (`String name) : string)
  | _ -> C.fail "Expected a retained Silver FPGA run directory"
;;

let read_receipt ~root ~directory =
  C.checked (fun () ->
    run_directory directory;
    let text, _ =
      C.read_regular ~limit:(32 * 1024) ~root (Filename.concat directory receipt_name)
    in
    let receipt = receipt_of_sexp (Sexp.of_string text) in
    let action = receipt.action in
    ignore (C.identifier (`String action.id) : string);
    ignore (C.identifier (`String (C.profile action)) : string);
    ignore (C.identifier (`String receipt.part) : string);
    ignore (C.verilog_identifier (`String receipt.top) : string);
    if not (List.mem (Action.Stage.for_kind action.kind) action.stage ~equal:Action.Stage.equal)
    then C.fail "Unsupported FPGA receipt endpoint";
    Option.iter action.resume ~f:(fun parent ->
      run_directory parent;
      if String.equal parent directory then C.fail "FPGA run cannot resume itself");
    Option.iter receipt.outcome ~f:(fun (state, _) ->
      if not (Job.State.is_terminal state) then C.fail "FPGA receipt outcome is not terminal");
    Option.iter receipt.created_at ~f:(fun stamp ->
      if not (Float.is_finite stamp) then C.fail "Invalid FPGA receipt timestamp");
    Option.iter receipt.stages ~f:(fun stages ->
      C.validate_stages action.kind stages;
      List.iter stages ~f:(fun stage -> ignore (C.string (`String stage.label) : string));
      if not (List.exists stages ~f:(fun stage -> Action.Stage.equal stage.through action.stage))
      then C.fail "FPGA receipt endpoint is absent from its flow");
    receipt)
;;

let file ~directory name =
  ignore (C.components name : string list);
  Filename.concat (Filename.concat directory output_name) name
;;

let read_json ?(limit = 1024 * 1024) ~root filename =
  let text, _ = C.read_regular ~limit ~root filename in
  Yojson.Safe.from_string text |> C.fields
;;

let finite key = function
  | `Int n -> Float.of_int n
  | `Float n when Float.is_finite n -> n
  | _ -> C.fail ("Invalid numeric FPGA field: " ^ key)
;;

let optional_number ?(valid = fun _ -> true) fields key =
  Option.map (C.optional fields key) ~f:(fun json ->
    let number = finite key json in
    if not (valid number) then C.fail ("Invalid numeric FPGA field: " ^ key);
    number)
;;

let nonnegative x = Float.(x >= 0.)
let count x = nonnegative x && Float.is_integer x

let metrics f : Run.metrics =
  { lut = optional_number ~valid:count f "lut"
  ; ff = optional_number ~valid:count f "ff"
  ; bram = optional_number ~valid:nonnegative f "bram"
  ; dsp = optional_number ~valid:count f "dsp"
  ; wns_ns = optional_number f "wns_ns"
  ; tns_ns = optional_number f "tns_ns"
  ; whs_ns = optional_number f "whs_ns"
  ; ths_ns = optional_number f "ths_ns"
  ; drc_errors = optional_number ~valid:count f "drc_errors"
  ; drc_warnings = optional_number ~valid:count f "drc_warnings"
  }
;;

let metric_list (m : Run.metrics) =
  [ "lut", m.lut; "ff", m.ff; "bram", m.bram; "dsp", m.dsp
  ; "wns_ns", m.wns_ns; "tns_ns", m.tns_ns; "whs_ns", m.whs_ns; "ths_ns", m.ths_ns
  ; "drc_errors", m.drc_errors; "drc_warnings", m.drc_warnings
  ]
  |> List.filter_map ~f:(fun (key, value) -> Option.map value ~f:(fun n -> key, n))
;;

type result =
  { artifacts : string list
  ; metrics : (string * float) list
  ; measurements : Run.metrics
  ; tool_version : string option
  ; input_digest : string option
  }

let read_result ~root ~directory receipt =
  C.checked (fun () ->
    run_directory directory;
    let fields = read_json ~root (file ~directory "result.json") in
    C.schema fields;
    List.iter
      [ "kind", Action.Kind.name receipt.action.kind
      ; "id", receipt.action.id
      ; "stage", Action.Stage.name receipt.action.stage
      ; "part", receipt.part
      ; "top", receipt.top
      ]
      ~f:(fun (key, expected) ->
        if not (String.equal expected (C.string (C.field fields key)))
        then C.fail ("FPGA result identity mismatch: " ^ key));
    let optional_string key = Option.map (C.optional fields key) ~f:C.string in
    (match optional_string "profile" with
     | None when receipt.modern -> C.fail "FPGA result is missing its profile"
     | Some profile when not (String.equal profile (C.profile receipt.action)) ->
       C.fail "FPGA result identity mismatch: profile"
     | _ -> ());
    Option.iter (optional_string "resumed_from") ~f:(fun parent ->
      let expected = Option.map receipt.action.resume ~f:(fun dir -> Filename.concat dir output_name) in
      if not (Option.equal String.equal (Some parent) expected)
      then C.fail "FPGA result identity mismatch: resumed_from");
    let artifacts =
      C.list C.string (C.field fields "artifacts")
      |> fun paths -> C.unique "artifact path" paths Fn.id
    in
    let required =
      if not receipt.modern
      then []
      else (
        match receipt.action.kind, receipt.action.stage with
        | _, Rtl | Synthesis, _ -> [ "design.v" ]
        | Image, Synth -> [ "design.v"; "post_synth.dcp" ]
        | Image, Implement -> [ "design.v"; "post_route.dcp" ]
        | Image, Bitstream -> [ "design.v"; "design.bit" ])
    in
    List.iter required ~f:(fun path ->
      if not (List.mem artifacts path ~equal:String.equal)
      then C.fail ("Missing required FPGA artifact: " ^ path));
    List.iter artifacts ~f:(fun path ->
      let size = (C.stat_regular ~root (file ~directory path)).st_size in
      if List.mem required path ~equal:String.equal && Int64.(size <= zero)
      then C.fail ("Empty required FPGA artifact: " ^ path));
    let measurements = metrics fields in
    { artifacts
    ; metrics = metric_list measurements
    ; measurements
    ; tool_version = optional_string "tool_version"
    ; input_digest = optional_string "input_digest"
    })
;;

let read_optional f =
  C.checked (fun () ->
    match f () with
    | value -> Some value
    | exception Core_unix.Unix_error (ENOENT, _, _) -> None)
;;

let read_evidence ~root ~directory =
  read_optional (fun () ->
    let fields = read_json ~limit:(256 * 1024) ~root (file ~directory "evidence.json") in
    Option.iter (C.optional fields "schema_version") ~f:(fun _ -> C.schema fields);
    let rows key parse =
      Option.value_map (C.optional fields key) ~default:[] ~f:(C.list (fun row -> parse (C.fields row)))
      |> fun rows -> List.take rows 128
    in
    let string f key = C.string (C.field f key) in
    let optional_string f key = Option.map (C.optional f key) ~f:C.string in
    let number f key = finite key (C.field f key) in
    let clocks = rows "clocks" (fun f : Run.clock ->
      let period_ns = number f "period_ns" in
      if Float.(period_ns <= 0.) then C.fail "Invalid FPGA clock period";
      let kind = optional_string f "kind" in
      Option.iter kind ~f:(fun kind ->
        if not (List.mem [ "primary"; "generated"; "virtual"; "unknown" ] kind ~equal:String.equal)
        then C.fail "Invalid FPGA clock kind");
      { name = string f "name"
      ; period_ns
      ; kind
      ; source = optional_string f "source"
      ; master = optional_string f "master"
      ; wns_ns = optional_number f "wns_ns"
      ; whs_ns = optional_number f "whs_ns"
      })
    in
    let paths = rows "paths" (fun f ->
      let delay_type = Option.map (C.optional f "delay_type") ~f:(function
        | `String "max" -> Run.Setup
        | `String "min" -> Hold
        | _ -> C.fail "Invalid FPGA path delay type")
      in
      { Run.from = string f "from"
      ; to_ = string f "to"
      ; slack_ns = number f "slack_ns"
      ; delay_type
      ; from_clock = optional_string f "from_clock"
      ; to_clock = optional_string f "to_clock"
      })
    in
    let hierarchy = rows "hierarchy" (fun f ->
      { Run.name = string f "name"
      ; lut = optional_number ~valid:count f "lut"
      ; ff = optional_number ~valid:count f "ff"
      ; bram = optional_number ~valid:nonnegative f "bram"
      ; dsp = optional_number ~valid:count f "dsp"
      })
    in
    { Run.clocks; paths; hierarchy })
;;

let flow (receipt : receipt) =
  Option.value_or_thunk receipt.stages ~default:(fun () -> C.default_stages receipt.action.kind)
;;

let requested (receipt : receipt) (stage : Run.stage) =
  Action.Stage.compare stage.through receipt.action.stage <= 0
;;

let step_status rows id =
  List.Assoc.find rows id ~equal:Run.Step.equal |> Option.value ~default:(Run.Pending, None)
;;

let read_progress ~root ~directory receipt =
  read_optional (fun () ->
    let fields = read_json ~limit:(16 * 1024) ~root (file ~directory "progress.json") in
    C.schema fields;
    let rows =
      C.list (fun json ->
        let f = C.fields json in
        let id = C.parse_step (C.field f "id") in
        let status : Run.status =
          match C.string (C.field f "status") with
          | "pending" -> Pending
          | "running" -> Running
          | "complete" -> Complete
          | "failed" -> Failed
          | "reused" when Option.is_some receipt.action.resume -> Reused
          | "reused" -> C.fail "FPGA progress reuses a stage without a parent run"
          | _ -> C.fail "Unknown FPGA progress status"
        in
        id, (status, optional_number ~valid:nonnegative f "duration_ms"))
        (C.field fields "stages")
      |> fun rows -> C.unique "FPGA progress step" rows (fun (id, _) -> Run.Step.name id)
    in
    let flow = flow receipt in
    List.iter rows ~f:(fun (id, (status, _)) ->
      match List.find flow ~f:(fun stage -> Run.Step.equal id stage.id) with
      | None -> C.fail "FPGA progress step is absent from run flow"
      | Some stage when not (requested receipt stage) && not (Run.equal_status status Pending) ->
        C.fail "FPGA progress exceeds the requested endpoint"
      | Some _ when Run.equal_status status Reused
                    && not (List.mem [ Run.Step.Synth; Opt; Place; Route ] id ~equal:Run.Step.equal) ->
        C.fail "FPGA progress reuses a step outside the checkpoint"
      | Some _ -> ());
    ignore (List.fold flow ~init:false ~f:(fun stopped stage ->
      match stopped, fst (step_status rows stage.id) with
      | true, Pending -> true
      | true, _ -> C.fail "FPGA progress advances past an unfinished step"
      | false, (Pending | Running | Failed) -> true
      | false, (Complete | Reused) -> false) : bool);
    rows)
;;

let project_progress receipt ~finished rows =
  List.map (flow receipt) ~f:(fun stage ->
    let requested = requested receipt stage in
    let status, duration_ms =
      match rows with
      | None -> (if requested && finished then Run.Complete else Pending), None
      | Some rows -> step_status rows stage.id
    in
    { Run.stage; status; duration_ms; requested })
;;

let completed_progress receipt progress =
  List.for_all (project_progress receipt ~finished:(not receipt.modern) progress) ~f:(fun row ->
    not row.requested || List.mem [ Run.Complete; Reused ] row.status ~equal:Run.equal_status)
  && Option.value_map receipt.action.resume ~default:true ~f:(fun _ ->
    Option.exists progress ~f:(fun rows ->
      Run.equal_status (fst (step_status rows Run.Step.Synth)) Reused))
;;

let check_output ~root ~directory receipt =
  let open Result.Let_syntax in
  let%bind result = read_result ~root ~directory receipt in
  let%bind progress = read_progress ~root ~directory receipt in
  if completed_progress receipt progress
  then Ok result
  else Error "FPGA run has unfinished stages or missing checkpoint reuse"
;;

let check_result t = check_output ~root:t.root ~directory:t.directory t.receipt

let partial_artifacts ~root ~directory =
  match C.checked (fun () ->
    run_directory directory;
    let output = C.path ~root (Filename.concat directory output_name) in
    let extensions = [ ".v"; ".sv"; ".vhd"; ".xdc"; ".rpt"; ".log"; ".tcl" ] in
    Sys_unix.ls_dir output
    |> List.sort ~compare:String.compare
    |> List.filter ~f:(fun name ->
      List.exists extensions ~f:(fun suffix -> String.is_suffix name ~suffix)
      && Result.is_ok (C.checked (fun () ->
         ignore (C.stat_regular ~root (file ~directory name) : Core_unix.stats))))
    |> Fn.flip List.take 50)
  with
  | Ok paths -> paths
  | Error _ -> []
;;

let finish t state failure =
  C.checked (fun () ->
    if not (Job.State.is_terminal state) then C.fail "Cannot retain a nonterminal outcome";
    persist ~root:t.root ~directory:t.directory
      { t.receipt with outcome = Some (state, Option.map failure ~f:(fun s -> String.prefix s 4096)) })
;;

let complete (receipt : receipt) =
  Option.exists receipt.outcome ~f:(fun (state, _) -> Job.State.equal state Complete)
;;

let checkpoint (action : Action.t) (parent : Action.t) =
  match action.kind, parent.kind, parent.stage, action.stage with
  | Image, Image, Synth, (Implement | Bitstream) -> Some "post_synth.dcp"
  | Image, Image, Implement, Bitstream -> Some "post_route.dcp"
  | _ -> None
;;

let resume ~root ~catalog ~(target : C.target) (action : Action.t) =
  match action.resume with
  | None -> Ok None
  | Some directory ->
    let open Result.Let_syntax in
    let%bind parent = read_receipt ~root ~directory in
    let%bind artifact =
      match checkpoint action parent.action with
      | None -> Error "Unsupported FPGA resume transition"
      | Some path -> Ok path
    in
    if not (C.supports_profiles catalog)
    then Error "The FPGA catalog does not support resume"
    else if not (complete parent)
    then Error "FPGA resume requires a completed parent run"
    else if not (String.equal parent.action.id action.id
                 && String.equal (C.profile parent.action) (C.profile action)
                 && String.equal parent.part target.part
                 && String.equal parent.top target.top)
    then Error "FPGA resume parent target, part, top or profile differs"
    else (
      let%bind result = check_output ~root ~directory parent in
      C.checked (fun () ->
        if Option.is_none result.input_digest || Option.is_none result.tool_version
        then C.fail "FPGA resume parent lacks checkpoint compatibility metadata";
        if not (List.mem result.artifacts artifact ~equal:String.equal)
        then C.fail "FPGA resume parent lacks the required checkpoint";
        let stat = C.stat_regular ~root (file ~directory artifact) in
        if Int64.(stat.st_size <= zero)
        then C.fail "FPGA resume checkpoint is empty or invalid";
        Some (Filename.concat directory output_name)))
;;

let allocate ~root ~environment ~job action =
  let open Result.Let_syntax in
  let%bind catalog, target = C.resolve_launch ~root action in
  let%bind resume_output = resume ~root ~catalog ~target action in
  C.checked (fun () ->
    let parent =
      List.fold (C.components base) ~init:root ~f:(fun parent name ->
        let child = Filename.concat parent name in
        (match Core_unix.mkdir child ~perm:0o700 with
         | () -> ()
         | exception Core_unix.Unix_error (EEXIST, _, _) -> ());
        if not (Poly.equal (Core_unix.lstat child).st_kind S_DIR)
        then C.fail ("FPGA output parent is not a real directory: " ^ child);
        child)
    in
    let directory =
      Filename_unix.temp_dir ~in_dir:parent ~perm:0o700 run_prefix ""
      |> Filename.basename
      |> Filename.concat base
    in
    let receipt =
      { job; action; environment; part = target.part; top = target.top; outcome = None
      ; stages = Some (C.stages catalog action.kind)
      ; modern = C.supports_profiles catalog
      ; created_at = Some (Core_unix.gettimeofday ())
      }
    in
    persist ~root ~directory receipt;
    { root; directory; executable = catalog.executable; resume_output; receipt })
;;

let preflight t =
  let open Result.Let_syntax in
  let%bind catalog, target = C.resolve_launch ~root:t.root t.receipt.action in
  let%bind _ = resume ~root:t.root ~catalog ~target t.receipt.action in
  C.checked (fun () ->
    let directory = C.path ~root:t.root t.directory in
    let retained =
      match read_receipt ~root:t.root ~directory:t.directory with
      | Ok receipt -> receipt
      | Error reason -> C.fail reason
    in
    if not (Sexp.equal (sexp_of_receipt retained) (sexp_of_receipt t.receipt))
    then C.fail "FPGA run receipt changed before execution";
    match Core_unix.lstat (Filename.concat directory output_name) with
    | _ -> C.fail "FPGA output already exists; launch a new run"
    | exception Core_unix.Unix_error (ENOENT, _, _) -> ())
;;

let history ~root ~target =
  C.checked (fun () ->
    match C.path ~root base with
    | parent ->
      Sys_unix.ls_dir parent
      |> List.filter_map ~f:(fun entry ->
        if not (String.is_prefix entry ~prefix:run_prefix) then None
        else (
          let directory = Filename.concat base entry in
          match read_receipt ~root ~directory with
          | Ok receipt when Option.value_map target ~default:true ~f:(fun (kind, id) ->
              Action.Kind.equal receipt.action.kind kind && String.equal receipt.action.id id) ->
             (match receipt.created_at with
              | Some created_at -> Some (created_at, directory, receipt)
              | None ->
                (match Core_unix.lstat (Filename.concat parent entry) with
                 | stat -> Some (stat.st_mtime, directory, receipt)
                 | exception Core_unix.Unix_error (ENOENT, _, _) -> None))
          | _ -> None))
       |> List.sort ~compare:(fun (a, dir_a, _) (b, dir_b, _) ->
         match Float.compare b a with
         | 0 -> String.compare dir_a dir_b
         | order -> order)
      |> Fn.flip List.take 50
      |> List.map ~f:(fun (_, directory, receipt) -> directory, receipt)
    | exception Core_unix.Unix_error (ENOENT, _, _) -> [])
;;

let preview ~root ~directory ~artifact =
  let open Result.Let_syntax in
  let%bind receipt = read_receipt ~root ~directory in
  C.checked (fun () ->
    let filename =
      match artifact with
      | None -> Filename.concat directory log_name
      | Some path ->
        let published =
          if complete receipt then Result.ok (read_result ~root ~directory receipt) else None
        in
        let artifacts = Option.value_or_thunk (Option.map published ~f:(fun result -> result.artifacts))
          ~default:(fun () -> partial_artifacts ~root ~directory)
        in
        if not (List.mem artifacts path ~equal:String.equal)
        then C.fail "Unknown retained FPGA artifact";
        file ~directory path
    in
    let text, truncated =
      C.read_regular ~limit:(64 * 1024) ~truncate:true ~root filename
    in
    if String.mem text '\000' then C.fail "Binary artifact; inspect it from its retained path";
    text, truncated)
;;

let empty_evidence : Run.evidence = { clocks = []; paths = []; hierarchy = [] }

let assessments (m : Run.metrics) : Run.assessment * Run.assessment =
  let timing =
    if List.exists [ m.wns_ns; m.tns_ns; m.whs_ns; m.ths_ns ]
         ~f:(Option.exists ~f:(fun slack -> Float.(slack < 0.)))
    then Run.Violated
    else if Option.is_some m.wns_ns && Option.is_some m.whs_ns then Passed
    else Unknown
  in
  let drc =
    match m.drc_errors with
    | None -> Run.Unknown
    | Some count when Float.(count > 0.) -> Violated
    | Some _ -> Passed
  in
  timing, drc
;;

let snapshot_of_receipt ~active_jobs ~details ~root ~directory (receipt : receipt) =
  let diagnostics = ref [] in
  let validated label = function
    | Ok value -> value
    | Error error ->
      diagnostics := (label ^ ": " ^ String.prefix error 2048) :: !diagnostics;
      None
  in
  let (lifecycle, failure) : Run.lifecycle * string option =
    match receipt.outcome with
    | Some (state, failure) -> Finished state, failure
    | None when List.mem active_jobs receipt.job ~equal:Job_id.equal -> Active, None
    | None -> Interrupted, None
  in
  let progress = read_progress ~root ~directory receipt |> validated "Progress" in
  let result =
    if complete receipt
    then read_result ~root ~directory receipt |> Result.map ~f:Option.some |> validated "Result"
    else None
  in
  let stages = project_progress receipt ~finished:(Option.is_some result && not receipt.modern) progress in
  let complete_stages = completed_progress receipt progress in
  if Option.is_some result && not complete_stages
  then diagnostics := "Progress: completed run lacks completed stages" :: !diagnostics;
  let valid_result = Option.filter result ~f:(fun _ -> complete_stages && List.is_empty !diagnostics) in
  let evidence =
    if not details then empty_evidence
    else (
      let evidence =
        read_evidence ~root ~directory |> validated "Evidence" |> Option.value ~default:empty_evidence
      in
      match valid_result, evidence.clocks with
      | Some { artifacts; _ }, (_ :: _ as clocks) when
          List.for_all clocks ~f:(fun clock ->
            Option.is_none clock.kind && Option.is_none clock.source && Option.is_none clock.master
            && Option.is_none clock.wns_ns && Option.is_none clock.whs_ns)
          && List.for_all evidence.paths ~f:(fun path ->
            Option.is_none path.from_clock && Option.is_none path.to_clock) ->
        let output = Filename.concat directory output_name in
        let clocks = Fpga_legacy_clocks.enrich ~root ~output ~artifacts ~stage:receipt.action.stage clocks in
        { evidence with clocks }
      | _ -> evidence)
  in
  let metrics = Option.value_map valid_result ~default:(metrics []) ~f:(fun r -> r.measurements) in
  let timing, drc = assessments metrics in
  { Run.directory
  ; job = receipt.job
  ; action = receipt.action
  ; environment = receipt.environment
  ; part = receipt.part
  ; top = receipt.top
  ; profile = C.profile receipt.action
  ; parent = receipt.action.resume
  ; lifecycle
  ; failure
  ; stages
  ; metrics
  ; evidence
  ; artifacts = if details
    then Option.value_or_thunk (Option.map result ~f:(fun r -> r.artifacts))
         ~default:(fun () -> partial_artifacts ~root ~directory)
    else []
  ; tool_version = Option.bind valid_result ~f:(fun r -> r.tool_version)
  ; input_digest = Option.bind valid_result ~f:(fun r -> r.input_digest)
  ; timing
  ; drc
  ; validated = Option.is_some valid_result
  ; diagnostics = List.rev !diagnostics
  }
;;

let snapshot ?(active_jobs = []) ~root ~directory () =
  Result.map (read_receipt ~root ~directory) ~f:(snapshot_of_receipt ~active_jobs ~details:true ~root ~directory)
;;

let snapshots ?(active_jobs = []) ~root ~target () =
  Result.map (history ~root ~target) ~f:(List.map ~f:(fun (directory, receipt) ->
    snapshot_of_receipt ~active_jobs ~details:false ~root ~directory receipt))
;;

let compare ~(baseline : Run.snapshot) ~(candidate : Run.snapshot) =
  if not (baseline.validated && candidate.validated)
  then Error "FPGA comparison requires two validated completed runs"
  else if not (Action.Kind.equal baseline.action.kind candidate.action.kind
               && String.equal baseline.action.id candidate.action.id
               && String.equal baseline.part candidate.part
               && String.equal baseline.top candidate.top)
  then Error "FPGA comparison requires the same target, part and top"
  else (
    let a = baseline.metrics and b = candidate.metrics in
    let delta a b =
      match a, b with
      | Some a, Some b -> Option.some_if (Float.is_finite (b -. a)) (b -. a)
      | _ -> None
    in
    Ok { Run.baseline; candidate
       ; delta =
           { lut = delta a.lut b.lut; ff = delta a.ff b.ff
           ; bram = delta a.bram b.bram; dsp = delta a.dsp b.dsp
           ; wns_ns = delta a.wns_ns b.wns_ns; tns_ns = delta a.tns_ns b.tns_ns
           ; whs_ns = delta a.whs_ns b.whs_ns; ths_ns = delta a.ths_ns b.ths_ns
           ; drc_errors = delta a.drc_errors b.drc_errors
           ; drc_warnings = delta a.drc_warnings b.drc_warnings
           }
       })
;;

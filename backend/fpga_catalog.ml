(** The catalog is data. Loading it never invokes the project's executable. *)
open! Core
open Silver_protocol
module Action = V1.Fpga_action
module Run = V1.Fpga_run

let filename = "hardcaml-fpga-targets.json"

type ip = { id : string; library : string; directory : string }
type board = { id : string; part : string; directory : string }

type target =
  { kind : Action.Kind.t
  ; id : string
  ; board : string option
  ; part : string
  ; top : string
  ; directory : string
  ; constraints : string list
  ; uses : string list
  }

type t =
  { executable : string
  ; digest : string
  ; ip : ip list
  ; boards : board list
  ; images : target list
  ; synthesis : target list
  ; profiles : Run.profile list
  ; flows : (Action.Kind.t * Run.stage list) list
  ; explicit_profiles : bool
  }

let fail message = failwith message

let checked f =
  try Ok (f ()) with
  | Failure message | Yojson.Json_error message -> Error message
  | exn -> Error (Exn.to_string exn)
;;

let components path =
  let parts = String.split path ~on:'/' in
  if String.length path > 1024
     || List.exists parts ~f:(fun name ->
       List.mem [ ""; "."; ".." ] name ~equal:String.equal
       || String.exists name ~f:(fun c ->
         Char.to_int c < 32 || Char.to_int c = 127 || Char.equal c '\\'))
  then fail ("Invalid project-relative path: " ^ path);
  parts
;;

(* Walk each component so a checkout symlink cannot redirect artifact or catalog reads.
   Callers pass a canonical project root that was already selected by Silver. *)
let path ~root relative =
  List.fold (components relative) ~init:root ~f:(fun parent name ->
    let child = Filename.concat parent name in
    if Poly.equal (Core_unix.lstat child).st_kind S_LNK
    then fail ("Symlink is not allowed: " ^ relative);
    child)
;;

external open_regular : string -> string list -> Core_unix.File_descr.t
  = "silver_fpga_open_regular"

let with_regular ~root relative ~f =
  let parts = components relative in
  let rec open_current attempts =
    match open_regular root parts with
    | fd -> fd
    | exception Core_unix.Unix_error (EAGAIN, _, _) when attempts > 0 ->
      (* The provider replaces progress atomically while Silver is reading it. *)
      open_current (attempts - 1)
  in
  let fd = open_current 2 in
  Exn.protect ~finally:(fun () -> Core_unix.close fd) ~f:(fun () -> f fd)
;;

let stat_regular ~root relative = with_regular ~root relative ~f:Core_unix.fstat

let read_regular ?(truncate = false) ~limit ~root relative =
  with_regular ~root relative ~f:(fun fd ->
    let stat = Core_unix.fstat fd in
    let truncated = Int64.(stat.st_size > of_int limit) in
    if truncated && not truncate then fail "File exceeds size limit";
    let length = if truncated then limit else Int64.to_int_exn stat.st_size in
    let buffer = Bytes.create length in
    let rec read offset =
      if offset = length
      then offset
      else (
        let count = Core_unix.read fd ~buf:buffer ~pos:offset ~len:(length - offset) in
        if count = 0 then offset else read (offset + count))
    in
    let read = read 0 in
    String.prefix (Bytes.to_string buffer) read, truncated)
;;

let fields = function
  | `Assoc fields ->
    (match List.find_a_dup (List.map fields ~f:fst) ~compare:String.compare with
     | Some key -> fail ("Duplicate JSON field: " ^ key)
     | None -> fields)
  | _ -> fail "Expected a JSON object"
;;

let field fields key =
  match List.Assoc.find fields key ~equal:String.equal with
  | Some value -> value
  | None -> fail ("Missing field: " ^ key)
;;

let optional fields key = List.Assoc.find fields key ~equal:String.equal

let string = function
  | `String value when not (String.is_empty value) && String.length value <= 1024
                      && not (String.exists value ~f:(fun c ->
                        Char.to_int c < 32 || Char.to_int c = 127)) -> value
  | _ -> fail "Expected a nonempty string (up to 1024 bytes)"
;;

let identifier json =
  let value = string json in
  if String.length value > 128
     || not (Char.is_alphanum value.[0])
     || not (String.for_all value ~f:(fun c ->
       Char.is_alphanum c || Char.equal c '_' || Char.equal c '-' || Char.equal c '.'))
  then fail ("Invalid identifier: " ^ value);
  value
;;

let verilog_identifier json =
  let value = string json in
  let first c = Char.is_alpha c || Char.equal c '_' in
  if not (first value.[0])
     || not (String.for_all value ~f:(fun c -> first c || Char.is_digit c || Char.equal c '$'))
  then fail ("Invalid Verilog top: " ^ value);
  value
;;

let list f = function
  | `List items when List.length items <= 4096 -> List.map items ~f
  | _ -> fail "Expected an array (up to 4096 entries)"
;;

let unique what items key =
  Option.iter (List.find_a_dup (List.map items ~f:key) ~compare:String.compare)
    ~f:(fun id -> fail ("Duplicate " ^ what ^ ": " ^ id));
  items
;;

let schema fields =
  match field fields "schema_version" with
  | `Int 1 -> ()
  | _ -> fail "Unsupported FPGA schema_version (expected 1)"
;;

let default_profile = "default"
let profile (action : Action.t) = Option.value action.profile ~default:default_profile
let supports_profiles t = t.explicit_profiles

let default_stages kind : Run.stage list =
  let rtl = { Run.id = Rtl; label = "Generate RTL"; through = Rtl } in
  let synth = { Run.id = Synth; label = "Synthesis"; through = Synth } in
  match kind with
  | Action.Kind.Synthesis -> [ rtl; synth ]
  | Image ->
    [ rtl; synth
    ; { id = Opt; label = "Optimize"; through = Implement }
    ; { id = Place; label = "Place"; through = Implement }
    ; { id = Route; label = "Route"; through = Implement }
    ; { id = Checks; label = "Implementation checks"; through = Implement }
    ; { id = Bitstream; label = "Write bitstream"; through = Bitstream }
    ]
;;

let stages t kind =
  List.Assoc.find t.flows kind ~equal:Action.Kind.equal |> Option.value ~default:[]
;;

let validate_stages kind (stages : Run.stage list) =
  let canonical = default_stages kind in
  if not (List.equal (fun (a : Run.stage) (b : Run.stage) ->
      Run.Step.equal a.id b.id && Action.Stage.equal a.through b.through)
      stages (List.take canonical (List.length stages)))
  then fail "FPGA flow has unsupported or out-of-order steps/endpoints";
  match List.last stages, List.nth canonical (List.length stages) with
  | None, _ -> fail "FPGA flow has no stages"
  | Some before, Some after when Action.Stage.equal before.through after.through ->
    fail "FPGA flow stops in the middle of an endpoint"
  | _ -> ()
;;

let parse_kind json =
  match Action.Kind.of_name (string json) with
  | Some kind -> kind
  | None -> fail "Unknown FPGA target kind"
;;

let parse_step json =
  match Run.Step.of_name (string json) with
  | Some step -> step
  | None -> fail "Unknown FPGA step"
;;

let parse_stage json =
  let f = fields json in
  let through =
    match Action.Stage.of_name (string (field f "through")) with
    | Some through -> through
    | None -> fail "Unknown FPGA endpoint"
  in
  { Run.id = parse_step (field f "id"); label = string (field f "label"); through }
;;

let parse ~root text =
  let expect_path relative kind =
    let absolute = if String.equal relative "." then root else path ~root relative in
    if not (Poly.equal (Core_unix.stat absolute).st_kind kind)
    then fail ("Wrong file type: " ^ relative);
    relative
  in
  let directory fields = expect_path (string (field fields "directory")) S_DIR in
  let root_fields = fields (Yojson.Safe.from_string text) in
  schema root_fields;
  let executable = string (field root_fields "executable") in
  let executable_parts = components executable in
  if not (String.is_suffix executable ~suffix:".exe")
     || String.equal (Filename.basename executable) ".exe"
     || List.mem executable_parts "_build" ~equal:String.equal
  then fail "Catalog executable must be a project-relative Dune .exe target";
  ignore (expect_path (Filename.dirname executable) S_DIR : string);
  (match path ~root executable with
   | absolute when Poly.equal (Core_unix.stat absolute).st_kind S_REG -> ()
   | _ -> fail "Catalog executable is not a regular file"
   | exception Core_unix.Unix_error (ENOENT, _, _) -> ());
  let ip =
    list (fun json ->
      let f = fields json in
      ({ id = identifier (field f "id")
       ; library = identifier (field f "library")
       ; directory = directory f
       } : ip)) (field root_fields "ip")
    |> fun ip -> unique "IP id" ip (fun (i : ip) -> i.id)
  in
  let boards =
    list (fun json ->
      let f = fields json in
      ({ id = identifier (field f "id")
       ; part = identifier (field f "part")
       ; directory = directory f
       } : board)) (field root_fields "boards")
    |> fun boards -> unique "board id" boards (fun (b : board) -> b.id)
  in
  let target kind json =
    let f = fields json in
    let board, part, constraints =
      match kind with
      | Action.Kind.Image ->
        let id = identifier (field f "board") in
        let board =
          match List.find boards ~f:(fun (board : board) -> String.equal board.id id) with
          | None -> fail ("Unknown board: " ^ id)
          | Some board -> board
        in
        Some id, board.part,
        list (fun value ->
          let source = string value in
          ignore (components source : string list);
          expect_path source S_REG) (field f "constraints")
      | Synthesis -> None, identifier (field f "part"), []
    in
    let uses = list identifier (field f "uses") in
    List.iter uses ~f:(fun id ->
      if not (List.exists ip ~f:(fun (i : ip) -> String.equal i.id id))
      then fail ("Unknown IP reference: " ^ id));
    { kind
    ; id = identifier (field f "id")
    ; board
    ; part
    ; top = verilog_identifier (field f "top")
    ; directory = directory f
    ; constraints = unique "constraint path" constraints Fn.id
    ; uses = unique "IP reference" uses Fn.id
    }
  in
  let targets key kind =
    list (target kind) (field root_fields key)
    |> fun targets -> unique (Action.Kind.name kind ^ " id") targets (fun t -> t.id)
  in
  let images = targets "images" Image in
  let synthesis = targets "synthesis" Synthesis in
  let profiles, explicit_profiles =
    match optional root_fields "profiles" with
    | None -> [ { Run.id = default_profile; label = "Default" } ], false
    | Some json ->
      let profiles =
        list (fun json ->
          let f = fields json in
          ({ id = identifier (field f "id"); label = string (field f "label") } : Run.profile))
          json
        |> fun profiles -> unique "profile id" profiles (fun (p : Run.profile) -> p.id)
      in
      if not (List.exists profiles ~f:(fun p -> String.equal p.id default_profile))
      then fail "FPGA profiles must include default";
      profiles, true
  in
  let flows =
    match optional root_fields "flows" with
    | None -> List.map [ Action.Kind.Image; Synthesis ] ~f:(fun kind -> kind, default_stages kind)
    | Some json ->
      let flows =
        list (fun json ->
          let f = fields json in
          let kind = parse_kind (field f "kind") in
          let stages = list parse_stage (field f "stages") in
          validate_stages kind stages;
          kind, stages) json
        |> fun flows -> unique "flow kind" flows (fun (kind, _) -> Action.Kind.name kind)
      in
      List.iter [ Action.Kind.Image, images; Synthesis, synthesis ] ~f:(fun (kind, targets) ->
        if not (List.is_empty targets) && not (List.Assoc.mem flows kind ~equal:Action.Kind.equal)
        then fail ("Missing FPGA flow for " ^ Action.Kind.name kind));
      flows
  in
  { executable
  ; digest = Cryptokit.hash_string (Cryptokit.Hash.sha256 ()) text
      |> Cryptokit.transform_string (Cryptokit.Hexa.encode ())
  ; ip
  ; boards
  ; images
  ; synthesis
  ; profiles
  ; flows
  ; explicit_profiles
  }
;;

let present ~root =
  match Core_unix.lstat (Filename.concat root filename) with
  | _ -> true
  | exception Core_unix.Unix_error (ENOENT, _, _) -> false
;;

let load ~root =
  checked (fun () ->
    if not (present ~root)
    then None
    else (
      let text, _ = read_regular ~limit:(1024 * 1024) ~root filename in
      Some (parse ~root text)))
;;

let resolve_launch ~root (action : Action.t) =
  let open Result.Let_syntax in
  let%bind catalog = load ~root in
  match catalog with
  | None -> Error "FPGA catalog is absent"
  | Some t when not (String.equal t.digest action.catalog_digest) ->
    Error "FPGA catalog changed; reopen Manage This Project"
  | Some t ->
    let targets = match action.kind with Image -> t.images | Synthesis -> t.synthesis in
    (match List.find targets ~f:(fun target -> String.equal target.id action.id) with
     | None -> Error "Unknown FPGA target"
     | Some _ when not (List.exists (stages t action.kind) ~f:(fun stage ->
         Action.Stage.equal stage.through action.stage)) -> Error "Unsupported FPGA target stage"
     | Some _ when not (List.exists t.profiles ~f:(fun p -> String.equal p.id (profile action))) ->
       Error "Unknown FPGA profile"
     | Some target -> Ok (t, target))
;;

let resolve ~root action =
  Result.map (resolve_launch ~root action) ~f:(fun (catalog, target) -> catalog.executable, target)
;;

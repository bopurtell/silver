(** Frozen version 1 application wire definitions.

    This module contains portable values and S-expression codecs only. HTTP, Async, and
    operating-system behavior belong to native transport libraries. *)

open! Core

let version = 1
let content_type = "application/sexp"
let protocol_header = "X-Workbench-Protocol"
let max_request_body_bytes = 1024 * 1024
let max_update_events = 256
let max_poll_timeout_ms = 25_000
let max_log_records = 256
let max_log_bytes = 256 * 1024
let max_artifact_bytes = 256 * 1024
let max_hierarchy_bytes = 8 * 1024 * 1024

module Error = struct
  module Kind = struct
    type t =
      | Invalid_request
      | Unsupported_operation
      | Not_found
      | Conflict
      | Instance_changed
      | Resync_required
      | Internal_failure
    [@@deriving bin_io, compare, equal, sexp]
  end

  type t =
    { kind : Kind.t
    ; message : string
    }
  [@@deriving bin_io, compare, equal, sexp]

  let create kind message = { kind; message }
end

module Daemon_instance_id = struct
  type t = string [@@deriving bin_io, compare, equal, sexp]

  let of_string value = value
  let to_string value = value
end

module Cursor = struct
  type t =
    { instance_id : Daemon_instance_id.t
    ; sequence : int
    }
  [@@deriving bin_io, compare, equal, sexp]
end

module Hello = struct
  module Response = struct
    type t =
      { application_version : string
      ; protocol_versions : int list
      ; instance_id : Daemon_instance_id.t
      ; capabilities : string list
      }
    [@@deriving bin_io, compare, equal, sexp]
  end
end

module Environment_selection = struct
  type t =
    | Inherit_daemon
    | Opam_switch of string
  [@@deriving bin_io, compare, equal, sexp]
end

module Environment_summary = struct
  type t =
    { selection : Environment_selection.t
    ; provenance : string
    ; dune_version : string
    (** Empty for an explicitly configured Bazel project. Opening one does not probe Bazel. *)
    ; command_prefix : string list
    }
  [@@deriving bin_io, compare, equal, sexp]

  let uses_dune t = not (String.is_empty t.dune_version)
end

module Dune_workspace = struct
  module Item = struct
    type t =
      { kind : string
      ; names : string list
      ; source_path : string option
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Inspection = struct
    type t =
      { contexts : string list
      ; items : Item.t list
      }
    [@@deriving bin_io, compare, equal, sexp]

    (* A service-authored project feature in the existing open-ended item list. Keep the
       v1 payload shape unchanged; absence (including older servers) means the client must
       not offer Classic Bluespec authoring. *)
    let bluespec_authoring_kind = "silver.authoring.bluespec-classic"

    let advertise_bluespec_authoring t =
      let feature : Item.t =
        { kind = bluespec_authoring_kind; names = []; source_path = None }
      in
      { t with items = feature :: t.items }
    ;;

    let supports_bluespec_authoring t =
      List.exists t.items ~f:(fun item -> String.equal item.kind bluespec_authoring_kind)
    ;;
  end
end

module Fpga_action = struct
  let capability = "fpga-jobs"

  module Kind = struct
    type t = Image | Synthesis [@@deriving bin_io, compare, equal, sexp]
    let name = function Image -> "image" | Synthesis -> "synthesis"
    let of_name = function "image" -> Some Image | "synthesis" -> Some Synthesis | _ -> None
  end

  module Stage = struct
    type t = Rtl | Synth | Implement | Bitstream [@@deriving bin_io, compare, equal, sexp]
    let name = function
      | Rtl -> "rtl"
      | Synth -> "synth"
      | Implement -> "implement"
      | Bitstream -> "bitstream"
    ;;

    let for_kind = function
      | Kind.Image -> [ Rtl; Synth; Implement; Bitstream ]
      | Synthesis -> [ Rtl; Synth ]
    ;;

    let of_name = function
      | "rtl" -> Some Rtl
      | "synth" -> Some Synth
      | "implement" -> Some Implement
      | "bitstream" -> Some Bitstream
      | _ -> None
    ;;
  end

  type t =
    { kind : Kind.t
    ; id : string
    ; stage : Stage.t
    ; catalog_digest : string
    ; profile : string option [@sexp.option]
    ; resume : string option [@sexp.option]
    }
  [@@deriving bin_io, compare, equal, sexp]

  let label t = String.concat ~sep:" " [ Kind.name t.kind; t.id; Stage.name t.stage ]
end

module Fpga_run = struct
  module Step = struct
    type t = Rtl | Synth | Opt | Place | Route | Checks | Bitstream
    [@@deriving bin_io, compare, equal, enumerate, sexp]

    let name = function
      | Rtl -> "rtl"
      | Synth -> "synth"
      | Opt -> "opt"
      | Place -> "place"
      | Route -> "route"
      | Checks -> "checks"
      | Bitstream -> "bitstream"
    ;;

    let of_name id = List.find all ~f:(fun step -> String.equal id (name step))
  end

  type profile = { id : string; label : string }
  [@@deriving bin_io, compare, equal, sexp]

  type stage = { id : Step.t; label : string; through : Fpga_action.Stage.t }
  [@@deriving bin_io, compare, equal, sexp]

  type status = Pending | Running | Complete | Failed | Reused
  [@@deriving bin_io, compare, equal, sexp]

  type stage_progress =
    { stage : stage; status : status; duration_ms : float option; requested : bool }
  [@@deriving bin_io, compare, equal, sexp]

  type lifecycle = Active | Finished of Job.State.t | Interrupted
  [@@deriving bin_io, compare, equal, sexp]

  type assessment = Unknown | Passed | Violated
  [@@deriving bin_io, compare, equal, sexp]

  type metrics =
    { lut : float option; ff : float option; bram : float option; dsp : float option
    ; wns_ns : float option; tns_ns : float option
    ; whs_ns : float option; ths_ns : float option
    ; drc_errors : float option; drc_warnings : float option
    }
  [@@deriving bin_io, compare, equal, sexp]

  type clock =
    { name : string
    ; period_ns : float
    ; kind : string option [@sexp.option]
    ; source : string option [@sexp.option]
    ; master : string option [@sexp.option]
    ; wns_ns : float option [@sexp.option]
    ; whs_ns : float option [@sexp.option]
    }
  [@@deriving bin_io, compare, equal, sexp]
  type delay_type = Setup | Hold [@@deriving bin_io, compare, equal, sexp]
  type timing_path =
    { from : string; to_ : string; slack_ns : float
    ; delay_type : delay_type option [@sexp.option]
    ; from_clock : string option [@sexp.option]
    ; to_clock : string option [@sexp.option]
    }
  [@@deriving bin_io, compare, equal, sexp]
  type utilization =
    { name : string; lut : float option; ff : float option
    ; bram : float option; dsp : float option
    }
  [@@deriving bin_io, compare, equal, sexp]

  type evidence = { clocks : clock list; paths : timing_path list; hierarchy : utilization list }
  [@@deriving bin_io, compare, equal, sexp]

  type snapshot =
    { directory : string; job : Job_id.t; action : Fpga_action.t
    ; environment : Environment_selection.t; part : string; top : string
    ; profile : string; parent : string option; lifecycle : lifecycle
    ; failure : string option; stages : stage_progress list
    ; metrics : metrics; evidence : evidence; artifacts : string list
    ; tool_version : string option; input_digest : string option
    ; timing : assessment; drc : assessment; validated : bool; diagnostics : string list
    }
  [@@deriving bin_io, compare, equal, sexp]

  type comparison = { baseline : snapshot; candidate : snapshot; delta : metrics }
  [@@deriving bin_io, compare, equal, sexp]
end

module Fpga_read = struct
  let capability = "fpga-read"
  let rpc_path = "/api/v1/fpga-read"

  module Request = struct
    type operation =
      | History of (Fpga_action.Kind.t * string) option
      | Inspect of string
      | Compare of { baseline : string; candidate : string }
      | Preview of { directory : string; artifact : string option }
    [@@deriving bin_io, compare, equal, sexp]

    type t = { instance_id : Daemon_instance_id.t; project : Project_id.t; operation : operation }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t =
      | Runs of Fpga_run.snapshot list
      | Run of Fpga_run.snapshot
      | Compared of Fpga_run.comparison
      | Text of { contents : string; truncated : bool }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Dune_action = struct
  (* Historical wire name: Build and Test dispatch to the opened project's build tool. *)
  type t =
    | Build
    | Test
    | Run_fpga of Fpga_action.t
  [@@deriving bin_io, compare, equal, sexp]
end

module Authoring_call = struct
  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; operation : Authoring.Request.t
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Authoring.Response.t, Error.t) Result.t
    [@@deriving bin_io, compare, equal, sexp]
  end
end

module Open_project = struct
  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; root : string
      ; environment : Environment_selection.t
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t =
      { project : Project.t
      ; environment : Environment_summary.t
      ; workspace : Dune_workspace.Inspection.t
      (** For non-Dune projects, only service-advertised project features. *)
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Submit_job = struct
  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; project : Project_id.t
      ; action : Dune_action.t
      ; submission_key : string
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t = { job : Job.t } [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Refresh_integration = struct
  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; project : Project_id.t
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    (** The manifest has been reloaded on success. [None] means that the valid manifest
        declares no driver, so no discovery job or tool work is needed. [Some job] is the
        queued discovery of the declared driver. *)
    type t = { job : Job.t option } [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Generate_rtl = struct
  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; project : Project_id.t
      ; target : Target_id.t
      ; configuration : Configuration_id.t
      ; submission_key : string
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t = { job : Job.t } [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Cancel_job = struct
  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; job : Job_id.t
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t = { job : Job.t } [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Read_log = struct
  module Stream = struct
    type t =
      | Stdout
      | Stderr
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Record = struct
    type t =
      { offset : int
      ; stream : Stream.t
      ; data : string
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; job : Job_id.t
      ; offset : int
      ; max_records : int
      ; max_bytes : int
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t =
      { records : Record.t list
      ; next_offset : int
      ; eof : bool
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Read_artifact = struct
  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; artifact : Artifact_id.t
      ; offset : int
      ; max_bytes : int
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t =
      { data : string
      ; next_offset : int
      ; total_size : int
      ; eof : bool
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Read_hierarchy = struct
  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; artifact : Artifact_id.t
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t = { hierarchy : Hierarchy.t } [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Event = struct
  type t =
    | Project_upsert of Project.t
    | Project_removed of Project_id.t
    | Job_upsert of Job.t
    | Job_removed of Job_id.t
    | Artifact_upsert of Artifact.t
    | Artifact_removed of Artifact_id.t
    | Log_available of
        { job : Job_id.t
        ; next_offset : int
        }
  [@@deriving bin_io, compare, equal, sexp]

  type sequenced =
    { sequence : int
    ; event : t
    }
  [@@deriving bin_io, compare, equal, sexp]
end

module Snapshot = struct
  module Request = struct
    type t = { instance_id : Daemon_instance_id.t }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t =
      { projects : Project.t list
      ; jobs : Job.t list
      ; artifacts : Artifact.t list
      ; cursor : Cursor.t
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Updates = struct
  module Request = struct
    type t =
      { instance_id : Daemon_instance_id.t
      ; cursor : Cursor.t
      ; max_events : int
      ; timeout_ms : int
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Payload = struct
    type t =
      { events : Event.sequenced list
      ; next_cursor : Cursor.t
      ; heartbeat : bool
      }
    [@@deriving bin_io, compare, equal, sexp]
  end

  module Response = struct
    type t = (Payload.t, Error.t) Result.t [@@deriving bin_io, compare, equal, sexp]
  end
end

module Codec = struct
  let encode sexp_of value = Sexp.to_string_mach (sexp_of value)

  let decode of_sexp body =
    try Ok (of_sexp (Sexp.of_string body)) with
    | exn -> Error (Error.create Invalid_request (Exn.to_string exn))
  ;;
end

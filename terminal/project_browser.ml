open! Core
open Bonsai_term
module H = Workspace_host

(* The same object can be reached from a category or a search result. Its key
   survives catalog updates and does not depend on row order or display labels. *)
type item =
  { key : unit ref
  ; label : string
  ; destination : string
  ; commands : H.command list
  ; children : item list option
  }

let item ?children label destination commands =
  { key = ref ()
  ; label = Artifact_view.safe label
  ; destination = Artifact_view.safe destination
  ; commands
  ; children
  }
;;

let group label children = item ~children label label []

let profile_items ~can_author chip flows =
  List.map flows ~f:(fun (flow, profiles) ->
    let destination = chip ^ "/" ^ flow in
    let children =
      List.map profiles ~f:(fun profile ->
        item
          profile
          (destination ^ "/" ^ profile)
          (if can_author
           then
             [ H.command
                 "project.duplicate-profile"
                 "Duplicate Profile…"
                 "copy profile"
                 (Duplicate_profile (Some (chip, flow, profile)))
             ]
           else []))
    in
    item ~children flow destination [])
;;

let local_directory ~root directory =
  let valid =
    String.equal directory "."
    || List.for_all (String.split directory ~on:'/') ~f:(fun part ->
         not (List.mem [ ""; "."; ".."; "_build" ] part ~equal:String.equal)
         && String.for_all part ~f:(fun c ->
           Char.to_int c >= 32 && Char.to_int c <> 127 && not (Char.equal c '\\')))
  in
  valid
  && Option.value
       (Option.try_with (fun () ->
  let root = Filename_unix.realpath root in
          let full = Filename_unix.realpath (Filename.concat root directory) in
          (String.equal root full
           || String.is_prefix full ~prefix:(if String.equal root "/" then root else root ^ "/"))
          && Poly.equal (Core_unix.stat full).st_kind S_DIR))
       ~default:false
;;

let browse_directory ~local_project directory =
  Option.value_map local_project ~default:[] ~f:(fun (project, root) ->
    if local_directory ~root directory
    then [ H.command "browser.files" "Browse files" directory (Browse_files (project, directory)) ]
    else [])
;;

let chip_owner_directory ~chip executable =
  let parts = String.split executable ~on:'/' in
  match parts with
  | [ "asics"; name; "cli"; "chip.exe" ] when String.equal name chip ->
    "asics/" ^ name
  | _ -> Filename.dirname executable
;;

let chip_directories ~root =
  Option.value
    (Option.try_with (fun () ->
       let path = Filename.concat root "hardcaml-asic-targets.json" in
       if not (String.equal (Filename_unix.realpath path) path)
          || not (Poly.equal (Core_unix.stat path).st_kind S_REG)
       then []
       else
         Option.value_map
           (Silver_backend.Authoring_chip.recognized_catalog (In_channel.read_all path))
           ~default:[]
           ~f:(fun (_, _, entries) ->
             List.map entries ~f:(fun (chip, executable) ->
               chip, chip_owner_directory ~chip executable))))
    ~default:[]
;;

let catalog
  ?(build_tool = Presentation.Build_tool.Dune)
  ?(browse_directory = fun _ -> [])
  ?(chip_directory = fun _ -> None)
  ?(fpga_groups = [])
  ?ip_libraries
  ?(can_author = true)
  ?share
  ?ip
  ?new_module
  ~libraries
  (asic : Silver_protocol.Asic.Snapshot.t option)
  =
  let directory_kind dir =
    let parts = String.split dir ~on:'/' in
    if List.exists parts ~f:(List.mem [ "test"; "tests"; "testbench"; "testbenches" ] ~equal:String.equal)
    then `Test
    else
      match parts with
      | [ "ip"; _ ] when Option.is_none ip_libraries -> `Ip
      | _ -> `Support
  in
  let declared dir =
    List.exists (Option.value ip_libraries ~default:[])
      ~f:(fun (_, explicit_dir) -> String.equal dir explicit_dir)
  in
  let library ~authoring name dir =
    let commands =
      if can_author then H.library_authoring_commands ~build_tool dir else []
    in
    item
      name
      dir
      (List.filter commands ~f:(fun c ->
         match authoring with
         | `Ip -> true
         | `Module -> String.equal c.id "library.new-module")
       @ browse_directory dir)
  in
  let inferred, tests, support =
    List.fold_right libraries ~init:([], [], []) ~f:(fun (name, dir) (ips, tests, support) ->
      if declared dir
      then ips, tests, support
      else (
        match directory_kind dir with
        | `Ip -> library ~authoring:`Ip name dir :: ips, tests, support
        | `Test -> ips, library ~authoring:`Module name dir :: tests, support
        | `Support -> ips, tests, library ~authoring:`Module name dir :: support))
  in
  let chips =
    Option.value_map asic ~default:[] ~f:(fun s ->
      List.map s.chips ~f:(fun chip ->
        let active =
          Option.exists s.chip_target ~f:(fun target -> String.equal target.chip chip.id)
        in
        let children =
          if active
          then
            Some (profile_items ~can_author chip.id (List.map s.flows ~f:(fun f -> f.id, f.profiles)))
          else None
        in
        let browse_profiles =
          if active
          then []
          else
            [ H.command "browser.profiles" "Browse flows and profiles…" "read only"
                (Browse_chip_profiles chip.id)
            ]
        in
        let authoring =
          if can_author
          then [ H.command "project.new-flow" "New Flow…" "new flow" (New_flow (Some chip.id)) ]
          else []
        in
        item
          ?children
          ("Chip: " ^ chip.id)
          chip.id
          (authoring @ browse_profiles
           @ Option.value_map (chip_directory chip.id) ~default:[] ~f:browse_directory)))
  in
  let fpga =
    List.map fpga_groups ~f:(fun (label, targets) ->
      group label
        (List.map targets ~f:(fun (name, directory, commands) ->
           item name directory (commands @ browse_directory directory))))
  in
  let raw =
    List.map libraries ~f:(fun (name, dir) ->
      let authoring =
        if declared dir || Poly.equal (directory_kind dir) `Ip then `Ip else `Module
      in
      library ~authoring name dir)
  in
  let group_if_nonempty (label, children) =
    if List.is_empty children then None else Some (group label children)
  in
  let declared_ip =
    List.map (Option.value ip_libraries ~default:[]) ~f:(fun (name, dir) ->
      library ~authoring:`Ip name dir)
  in
  item
    "Project"
    "Project"
    (Option.to_list ip @ Option.to_list new_module @ Option.to_list share @ browse_directory ".")
  :: (List.filter_map
        [ "IP Libraries", declared_ip @ inferred
        ; "FPGA Targets", fpga
        ; "ASIC Targets", chips
        ; "Tests", tests
        ; "Support", support
        ]
        ~f:group_if_nonempty
      @ [ group "Build System" raw ])
;;

type region =
  | Objects
  | Commands

type viewport = [ `Follow of int | `Scroll of int ]

type path = unit ref list

type t =
  { lifetime : unit ref
  ; message : string
  ; capture : H.capture
  ; items : item list
  ; path : path
  ; global : bool
  ; previous : t option
  ; region : region
  ; object_index : int
  ; object_top : viewport
  ; command_index : int
  ; command_top : viewport
  ; query : string option
  ; editing : bool
  ; count : int
  ; pasting : bool
  }

let create capture items =
  { lifetime = ref ()
  ; message = ""
  ; capture
  ; items
  ; path = []
  ; global = false
  ; previous = None
  ; region = Objects
  ; object_index = 0
  ; object_top = `Follow 0
  ; command_index = 0
  ; command_top = `Follow 0
  ; query = None
  ; editing = false
  ; count = 0
  ; pasting = false
  }
;;

let rec ancestors items = function
  | [] -> []
  | key :: rest ->
    (match List.find items ~f:(fun i -> phys_equal i.key key) with
     | None -> []
     | Some i -> i :: ancestors (Option.value i.children ~default:[]) rest)
;;

let breadcrumb = List.map ~f:(fun i -> i.label)

let filter_active t =
  Option.exists t.query ~f:(fun q -> not (String.is_empty (String.strip q)))
;;

let entries t =
  let rec collect parents items =
    List.concat_map items ~f:(fun i ->
      let entry = i, parents in
      entry
      :: (if t.global
          then collect (parents @ [ i ]) (Option.value i.children ~default:[])
          else []))
  in
  let parents = ancestors t.items t.path in
  let items =
    match List.last parents with
    | None -> t.items
    | Some i -> Option.value i.children ~default:[]
  in
  let matches =
    match t.query with
    | None -> fun _ -> true
    | Some q ->
      let query = String.lowercase (String.strip q) in
      let terms =
        if t.global
        then List.filter (String.split query ~on:' ') ~f:(Fn.non String.is_empty)
        else [ query ]
      in
      fun (i, parents) ->
        let text =
          (if t.global
           then String.concat ~sep:" / " (breadcrumb parents @ [ i.label; i.destination ])
           else i.label ^ " " ^ i.destination)
          |> String.lowercase
        in
        List.for_all terms ~f:(fun substring -> String.is_substring text ~substring)
  in
  List.filter (collect parents items) ~f:matches
;;

let objects t = List.map (entries t) ~f:fst
let selected_entry t = List.nth (entries t) t.object_index
let selected t = Option.map (selected_entry t) ~f:fst

let action_owner t =
  let has_commands i = not (List.is_empty i.commands) in
  match selected t with
  | Some i when has_commands i -> Some (i, `Selection)
  | _ ->
    List.find (List.rev (ancestors t.items t.path)) ~f:has_commands
    |> Option.map ~f:(fun owner -> owner, `Ancestor)
;;

let commands t = Option.value_map (action_owner t) ~default:[] ~f:(fun (i, _) -> i.commands)

let reset_view t ~path ~global ~previous =
  { t with
    path
  ; global
  ; previous
  ; region = Objects
  ; object_index = 0
  ; object_top = `Follow 0
  ; command_index = 0
  ; command_top = `Follow 0
  ; query = None
  ; editing = false
  ; count = 0
  ; message = ""
  }
;;

let finish_filter t = { t with editing = false; count = 0 }

let descend t (item, parents) =
  let path = List.map (parents @ [ item ]) ~f:(fun i -> i.key) in
  reset_view t ~path ~global:false ~previous:(Some (finish_filter t))
;;

let restore t saved =
  let keep = selected saved in
  let restored = { saved with items = t.items; message = ""; pasting = t.pasting } in
  let object_index =
    Option.bind keep ~f:(fun i ->
      List.findi (objects restored) ~f:(fun _ current -> phys_equal i.key current.key))
    |> Option.value_map ~default:restored.object_index ~f:fst
  in
  let command_index = restored.command_index in
  let restored = { restored with object_index } in
  let command_count = List.length (commands restored) in
  { restored with command_index = Int.max 0 (Int.min command_index (command_count - 1)) }
;;

let jump t depth =
  let path = List.take t.path depth in
  let rec saved_at = function
    | None -> None
    | Some saved ->
      if not saved.global && List.equal phys_equal saved.path path
      then Some saved
      else saved_at saved.previous
  in
  match saved_at t.previous with
  | Some saved -> restore t saved
  | None ->
    (* Search can jump directly into a group without visiting its ancestors. *)
    let rec fresh path =
      let previous =
        match List.rev path with
        | [] -> None
        | _ :: rest -> Some (fresh (List.rev rest))
      in
      reset_view t ~path ~global:false ~previous
    in
    fresh path
;;

let receive_owner t ~chip ~(parent : item) = function
  | Ok (Silver_protocol.Authoring.Response.Owner_described desc) ->
    let should_open =
      Option.exists (selected t) ~f:(fun i ->
        phys_equal i.key parent.key && Option.is_none i.children)
    in
    let children =
      let can_author = List.exists parent.commands ~f:(fun c -> String.equal c.id "project.new-flow") in
      profile_items
        ~can_author
        chip
        (List.map desc.flows ~f:(fun flow -> flow.id, List.map flow.profiles ~f:fst))
    in
    let rec update items =
      List.map items ~f:(fun i ->
        if phys_equal i.key parent.key && Option.is_none i.children
        then
          { i with
            children = Some children
          ; commands = List.filter i.commands ~f:(fun c -> not (String.equal c.id "browser.profiles"))
          }
        else { i with children = Option.map i.children ~f:update })
    in
    let updated = restore { t with items = update t.items } t in
    (match selected_entry updated with
     | Some entry when should_open ->
       descend { updated with region = Objects } entry
     | _ -> updated)
  | Error msg | Ok (Failed { message = msg; _ }) ->
    { t with message = Artifact_view.safe msg }
  | _ -> { t with message = "Unexpected catalog response" }
;;

let footer_rows ~hints t height =
  if height < 10 then 0 else 1 + Bool.to_int (hints || not (String.is_empty t.message))
;;

let geometry ~width ~height =
  Panel.geometry ~framed:(width >= 32 && height >= 12) ~width ~height
    ~horizontal_padding:0 ~vertical_padding:0
;;

type layout =
  { bounds : Palette_view.bounds
  ; geometry : Panel.geometry
  ; pad : int
  ; inner : int
  ; top : int
  ; footer : int
  ; object_lines : int
  ; action_lines : int
  }

let layout ~hints t (d : Dimensions.t) =
  let axis n margin cap =
    let size =
      Int.max 0 (Int.min cap (if n >= margin * 12 then n - (2 * margin) else n))
    in
    (n - size) / 2, size
  in
  let x, width = axis d.width 2 152
  and y, height = axis d.height 1 44 in
  let bounds : Palette_view.bounds = { x; y; width; height } in
  let g = geometry ~width ~height in
  let width = g.content_width and height = g.content_height in
  let pad = if width >= 20 then 1 else 0 in
  let inner = width - (2 * pad) in
  let top = if height >= 7 then 3 else if height >= 4 || t.editing then 2 else 1 in
  let footer = footer_rows ~hints t height in
  let room = Int.max 0 (height - top - footer) in
  let object_lines, action_lines =
    if inner >= 96
    then room, room
    else if room < 4
    then (
      match t.region with
      | Objects -> room, 0
      | Commands -> 0, room)
    else (
      let action_lines = Int.min (room / 2) (1 + Int.max 1 (List.length (commands t))) in
      room - action_lines, action_lines)
  in
  { bounds; geometry = g; pad; inner; top; footer; object_lines; action_lines }
;;

let viewport ~hints t d region =
  let { object_lines; action_lines; _ } = layout ~hints t d in
  match region with
  | Objects ->
    t.object_top, t.object_index, List.length (objects t), Int.max 0 (object_lines - 1)
  | Commands ->
    t.command_top, t.command_index, List.length (commands t), Int.max 0 (action_lines - 1)
;;

let set_top t region top =
  match region with
  | Objects -> { t with object_top = top }
  | Commands -> { t with command_top = top }
;;

let visible_top top ~index ~length ~capacity =
  match top with
  | `Follow top -> List_viewport.reveal ~top ~index ~length ~capacity
  | `Scroll top -> List_viewport.clamp ~top ~length ~capacity
;;

let current_top ~hints t d region =
  let top, index, length, capacity = viewport ~hints t d region in
  visible_top top ~index ~length ~capacity
;;

let reveal ~hints t d region ~top =
  let _, index, length, capacity = viewport ~hints t d region in
  set_top t region (`Follow (List_viewport.reveal ~top ~index ~length ~capacity))
;;

type result =
  | Stay of t
  | Close
  | Invoke of H.command

type target =
  | Object of int
  | Command of int
  | Back
  | Crumb of int
  | Filter
  | Search
  | Focus_region of region

let commit t (command : H.command) =
  let command_index =
    List.findi (commands t) ~f:(fun _ c -> String.equal c.id command.id)
    |> Option.value_map ~default:t.command_index ~f:fst
  in
  { (finish_filter t) with region = Commands; command_index }
;;

let default_dimensions : Dimensions.t = { width = 80; height = 24 }

let select_object ~hints ~dimensions t i =
  let top = current_top ~hints t dimensions Objects in
  let selection =
    if i = t.object_index
    then t
    else
      { t with object_index = i; command_index = 0; command_top = `Follow 0; message = "" }
  in
  reveal ~hints { selection with region = Objects; count = 0 } dimensions Objects ~top
;;

let enter_object t =
  match selected_entry t with
  | Some (({ children = Some _; _ }, _) as entry) -> Stay (descend t entry)
  | Some _ when not (List.is_empty (commands t)) ->
    Stay { (finish_filter t) with region = Commands }
  | _ -> Stay (finish_filter t)
;;

let choose ?(hints = false) ?(dimensions = default_dimensions) t =
  function
  | Back -> Option.value_map t.previous ~default:Close ~f:(fun saved -> Stay (restore t saved))
  | Crumb depth -> Stay (jump t depth)
  | Filter -> Stay { t with editing = true; region = Objects; count = 0; message = "" }
  | Search ->
    let t =
      if t.global
      then t
      else reset_view t ~path:[] ~global:true ~previous:(Some (finish_filter t))
    in
    Stay { t with editing = true; region = Objects; count = 0; message = "" }
  | Focus_region region -> Stay { (finish_filter t) with region }
  | Object i ->
    let t = select_object ~hints ~dimensions (finish_filter t) i in
    (match selected_entry t with
     | Some (({ children = Some _; _ }, _) as entry) -> Stay (descend t entry)
     | _ -> Stay t)
  | Command i ->
    (match List.nth (commands t) i with
     | Some ({ unavailable = Some message; _ } as command) ->
       Stay { (commit t command) with message = Artifact_view.safe message }
     | Some c -> Invoke c
     | None -> Stay t)
;;

let input ?(hints = false) ?(dimensions = default_dimensions) t (key : H.input) =
  let choose = choose ~hints ~dimensions in
  let move delta =
    let next n len = Int.max 0 (Int.min (len - 1) (n + (delta * Int.max 1 t.count))) in
    match t.region with
    | Objects ->
      Stay (select_object ~hints ~dimensions t (next t.object_index (List.length (objects t))))
    | Commands ->
      let top = current_top ~hints t dimensions Commands in
      let t =
        { t with command_index = next t.command_index (List.length (commands t)); count = 0 }
      in
      Stay (reveal ~hints t dimensions Commands ~top)
  in
  let scroll delta =
    let viewport, index, length, capacity = viewport ~hints t dimensions t.region in
    let top = visible_top viewport ~index ~length ~capacity in
    let next = List_viewport.scroll ~top ~delta:(delta * Int.max 1 t.count) ~length ~capacity in
    let t = if t.count = 0 then t else { t with count = 0 } in
    Stay (if next = top then t else set_top t t.region (`Scroll next))
  in
  let query q =
    Stay
      { t with
        query = Some q
      ; object_index = 0
      ; object_top = `Follow 0
      ; command_index = 0
        ; command_top = `Follow 0
        ; count = 0
        ; message = ""
      }
  in
  let append q text =
    if String.length q + String.length text <= 512 then query (q ^ text) else Stay t
  in
  let edit = Option.some_if t.editing (Option.value t.query ~default:"") in
  match key, edit with
  | Paste_start, _ -> Stay { t with pasting = true }
  | Paste_end, _ -> Stay { t with pasting = false }
  | Character c, Some q when t.pasting -> append q (String.of_char c)
  | Text s, Some q when t.pasting -> append q s
  | _, _ when t.pasting -> Stay t
  | Escape, Some _ -> Stay (finish_filter t)
  | (Escape | Backspace | Character 'h'), None -> choose t Back
  | (Focus | Focus_previous), _ ->
    choose
      t
      (Focus_region
         (match t.region with
          | Objects -> Commands
          | Commands -> Objects))
  | Enter, _ when Poly.equal t.region Objects -> enter_object t
  | Enter, _ -> choose t (Command t.command_index)
  | Character c, Some q when Poly.equal t.region Objects -> append q (String.of_char c)
  | Text s, Some q when Poly.equal t.region Objects -> append q s
  | Backspace, Some q -> query (Text_edit.apply Backspace q)
  | Delete_word, Some q -> query (Text_edit.delete_word q)
  | Clear_filter, Some _ -> query ""
  | Scroll_up, None -> scroll (-1)
  | Scroll_down, None -> scroll 1
  | Character '/', _ -> choose t Filter
  | Character '?', _ -> choose t Search
  | Character 'l', None when Poly.equal t.region Objects -> enter_object t
  | Character ('0' .. '9' as ch), _ ->
    Stay { t with count = Int.min 9999 ((10 * t.count) + Char.to_int ch - 48) }
  | Character (('g' | 'G') as ch), _ ->
    let last =
      match t.region with
      | Objects -> List.length (objects t)
      | Commands -> List.length (commands t)
    in
    move (if Char.equal ch 'g' then -last else last)
  | (Character 'j' | Next), _ -> move 1
  | (Character 'k' | Previous), _ -> move (-1)
  | _ -> Stay t
;;

(* Half-open cell spans in panel coordinates. Padding and the pane gutter do not acquire a
   neighbour's target, even when a long label is clipped. *)
type cell =
  { col : int
  ; row : int
  ; width : int
  ; text : string
  ; role : Host_view.Role.t
  ; target : target option
  }

let selection_marker = " › "

let page ?(hints = false) t d =
  let { bounds; geometry = g; pad; inner; top; footer; object_lines; action_lines } =
    layout ~hints t d
  in
  let height = g.content_height in
  let cell col row width role ?target text = { col; row; width; role; target; text } in
  let text_width text = View.width (View.text text) in
  let back =
    if Option.is_none t.previous && inner >= 44 then "[Back to inspection]" else "[Back]"
  in
  let bw = Int.min inner (String.length back) in
  let chrome =
    [ cell pad 0 (Int.max 0 (inner - bw - 1)) Heading "Manage This Project"
    ; cell (pad + inner - bw) 0 bw Foreground ~target:Back back
    ]
  in
  let crumbs =
    let row = 1 in
    if t.global
    then [ cell pad row inner Heading "Project-wide results" ]
    else (
      let labels = "Project" :: breadcrumb (ancestors t.items t.path) in
      let rec build ~remaining ~col ~depth = function
        | [] -> []
        | [ current ] -> [ cell col row remaining Heading current ]
        | label :: rest ->
          let width = Int.min (text_width label) (Int.max 0 (remaining / 2 - 3)) in
          if width = 0
          then build ~remaining ~col ~depth:(depth + 1) rest
          else
            let label = Host_view.fit_label ~width label in
            cell col row width Foreground ~target:(Crumb depth) label
            :: cell (col + width) row 3 Muted " › "
            :: build
                 ~remaining:(remaining - width - 3)
                 ~col:(col + width + 3)
                 ~depth:(depth + 1)
                 rest
      in
      build ~remaining:inner ~col:pad ~depth:0 labels)
  in
  let filters =
    let row = top - 1 in
    let search = if hints then "[? search project]" else "[Search project]" in
    let search_width = if not t.global && inner >= 28 then text_width search else 0 in
    let available = inner - search_width - Bool.to_int (search_width > 0) in
    let prefix = if t.global then "Search: " else "Filter: " in
    let q = Option.value t.query ~default:"" in
    let text =
      if t.editing
      then prefix ^ Host_view.fit_label ~width:(Int.max 0 (available - String.length prefix - 1)) q ^ "▏"
      else if String.is_empty q
      then (if t.global then "[Search project]" else if hints then "[/ filter]" else "[Filter]")
      else prefix ^ q
    in
    let width = if t.editing then available else Int.min available (text_width text) in
    [ cell pad row width (if t.editing then Heading else Foreground) ~target:Filter text
    ; cell (pad + inner - search_width) row search_width Foreground ~target:Search search
    ]
  in
  let objs = entries t
  and cmds = commands t in
  let pane r col row width lines index offset label items describe =
    let capacity = Int.max 0 (lines - 1) in
    let total = List.length items in
    let focused = Poly.equal t.region r in
    let heading =
      (if focused then "▶ " else "  ")
      ^ label
      ^ if total > capacity then sprintf " · %d/%d" (index + 1) total else ""
    in
    let offset = visible_top offset ~index ~length:total ~capacity in
    let rows =
      if total = 0 && capacity > 0
      then
        [ cell
            col
            (row + 1)
            width
            Muted
            (if Poly.equal r Commands
             then "  (no actions)"
             else if filter_active t then "  (no match)" else "  (empty)")
        ]
      else
        List.take (List.drop items offset) capacity
        |> List.mapi ~f:(fun n item ->
          let i = offset + n in
          let text, target = describe i item in
          cell
            col
            (row + n + 1)
            width
            (if focused && index = i then Selection else Foreground)
            ~target
            ((if index = i then selection_marker else "   ") ^ text))
    in
    if lines <= 0
    then []
    else
      cell
        col
        row
        width
        (if focused then Heading else Muted)
        ~target:(Focus_region r)
        heading
      :: rows
  in
  let objects col row width lines =
    pane Objects col row width lines t.object_index t.object_top "Objects" objs
      (fun i (o, parents) ->
        let marker = if Option.is_some o.children then " ›" else "" in
        let context =
          if t.global && not (List.is_empty parents)
          then " · " ^ String.concat ~sep:" › " (breadcrumb parents)
          else ""
        in
        o.label ^ marker ^ context, Object i)
  and actions col row width lines =
    let owner = action_owner t in
    let label =
      match owner with
      | Some (i, `Ancestor) -> "Actions · " ^ i.label
      | _ -> "Actions"
    in
    pane Commands col row width lines t.command_index t.command_top label cmds (fun i c ->
      let title =
        Option.value_map owner ~default:c.H.title ~f:(fun (item, _) ->
          String.chop_suffix c.title ~suffix:(" · " ^ item.destination)
          |> Option.value ~default:c.title)
      in
      let title = Artifact_view.safe title in
      (if Option.is_some c.unavailable then "× " ^ title else title), Command i)
  in
  let body =
    if inner >= 96
    then (
      let left = inner / 2 in
      objects pad top left object_lines
      @ actions (pad + left + 1) top (inner - left - 1) action_lines)
    else
      objects pad top inner object_lines
      @ actions pad (top + object_lines) inner action_lines
  in
  let foot =
    if footer = 0
    then []
    else
      let scope, destination =
        match List.nth objs t.object_index with
        | Some (i, _) -> "For: ", i.destination
        | None when filter_active t -> "For: ", "(no match)"
        | None ->
          "In: ",
          Option.value_map (List.last (ancestors t.items t.path)) ~default:"Project"
            ~f:(fun i -> i.label)
      in
      [ cell
          pad
          (height - footer)
          inner
          Muted
          (scope ^ Host_view.fit_label ~width:(Int.max 0 (inner - String.length scope)) destination)
      ]
      @ (if footer = 2
         then
           [ cell pad (height - 1) inner Muted
               (if not (String.is_empty t.message)
                then t.message
                else if t.editing
                 then "Type to narrow results · Tab actions · Esc finish editing"
                 else "Tab switch pane · j/k move · Enter open/select · Esc back · ? search project")
           ]
         else [])
  in
  ( bounds
   , List.filter_map
        (chrome @ (if top = 3 then crumbs else []) @ (if top >= 2 then filters else []) @ body @ foot)
       ~f:(fun c ->
         Option.some_if (c.row < height && c.width > 0)
           { c with col = c.col + g.border; row = c.row + g.border }) )
;;

let hit ?(hints = false) t d ~x ~y =
  let bounds, cells = page ~hints t d in
  let col = x - bounds.x
  and row = y - bounds.y in
  List.find_map cells ~f:(fun c ->
    if row = c.row && col >= c.col && col < c.col + c.width then c.target else None)
;;

let scroll ?(hints = false) t d ~x ~y ~direction =
  let bounds, cells = page ~hints t d in
  let col = x - bounds.x
  and row = y - bounds.y in
  let g = geometry ~width:bounds.width ~height:bounds.height in
  (* Pane headers mark each rectangle, including blank rows below short lists. *)
  let region =
    if row >= bounds.height - g.border - footer_rows ~hints t g.content_height
    then None
    else
      List.fold cells ~init:None ~f:(fun region c ->
        match c.target with
        | Some (Focus_region r) when row >= c.row && col >= c.col && col < c.col + c.width
          -> Some r
        | _ -> region)
  in
  match region with
  | None -> Stay t
  | Some region ->
    input
      ~hints
      ~dimensions:d
      { (finish_filter t) with region }
      (match direction with
       | `Up -> Previous
       | `Down -> Next)
;;

let render ?(hints = false) t appearance d background =
  let bounds, cells = page ~hints t d in
  let g = geometry ~width:bounds.width ~height:bounds.height in
  let surface = Host_view.Role.backdrop appearance Foreground
  and raised = Host_view.Role.backdrop appearance Selection
  and ink = Host_view.Role.foreground appearance Foreground
  and secondary = Host_view.Role.foreground appearance Muted in
  let accent = Host_view.Role.foreground appearance Focus in
  let attrs fg bg = [ Attr.fg fg; Attr.bg bg ] in
  let paper = attrs ink surface in
  let label c =
    match c.role, c.target with
    | Selection, _ ->
      (* Only the marker carries the scheme accent; keep the label in ink. *)
      let text = String.chop_prefix_exn c.text ~prefix:selection_marker in
      ( View.hcat
          [ View.text ~attrs:(attrs accent raised) selection_marker
          ; View.text ~attrs:(attrs ink raised) text
          ]
      , attrs ink raised )
    | role, target ->
      let style =
        match role, target with
        | Heading, Some (Focus_region _) -> Attr.bold :: attrs accent surface
        | Heading, _ -> Attr.bold :: paper
        | Muted, _ | _, Some (Back | Crumb _ | Filter | Search) -> attrs secondary surface
        | _ -> paper
      in
      View.text ~attrs:style c.text, paper
  in
  let paint c =
    let label, attrs = label c in
    (* Clip first; the painted rectangle supplies opaque padding for short labels. *)
    let label = View.crop ~r:(Int.max 0 (View.width label - c.width)) label in
    View.zcat [ label; View.rectangle ~attrs ~width:c.width ~height:1 () ]
    |> View.pad ~l:(c.col - g.border) ~t:(c.row - g.border)
  in
  let base = View.rectangle ~attrs:paper ~width:g.content_width ~height:g.content_height () in
  let outline = attrs (Host_view.Role.foreground appearance Border) surface in
  let content = View.zcat (List.map cells ~f:paint @ [ base ]) in
  let panel =
    Panel.render ~rounded:true appearance ~attrs:outline ~title:View.none
      ~geometry:g ~width:bounds.width ~height:bounds.height content
  in
  let panel =
    if g.border = 1 && Appearance.Icons.equal appearance.icons Unicode
    then View.zcat [ View.pad ~l:2 (View.text ~attrs:(attrs accent surface) "───"); panel ]
    else panel
  in
  Palette_view.overlay ~background ~panel bounds
;;

module%test Permanent_project_window = struct
  let%test_unit "directory actions are local and preserve authoring defaults" =
    let project = Silver_protocol.Project_id.of_string "browse-project" in
    let local_project = Some (project, Filename_unix.realpath ".") in
    let browse = browse_directory ~local_project in
    let actions =
      catalog ~browse_directory:browse ~libraries:[ "local", "." ] None
      |> List.last_exn
      |> fun group -> Option.value_exn group.children |> List.hd_exn
      |> fun item -> item.commands
    in
    assert (
      List.equal String.equal
        (List.map actions ~f:(fun c -> c.id))
        [ "library.new-module"; "browser.files" ]);
    (match (List.last_exn actions).action with
     | Browse_files (id, ".") -> assert (Silver_protocol.Project_id.equal project id)
     | _ -> assert false);
    List.iter [ ""; ".."; "/"; "_build"; "a/../b"; "nonexistent-directory-for-browser-test" ]
      ~f:(fun path -> assert (List.is_empty (browse path)));
    assert (List.is_empty (browse_directory ~local_project:None "."))
  ;;

  let%test_unit "chip owner follows the registered executable rather than the chip ID" =
    assert (String.equal (chip_owner_directory ~chip:"demo" "asics/demo/cli/chip.exe") "asics/demo");
    assert (String.equal (chip_owner_directory ~chip:"demo" "source/design/project.exe") "source/design");
    assert (String.equal (chip_owner_directory ~chip:"demo" "asic_demo/project.exe") "asic_demo")
  ;;

  let state =
    let capture : H.capture =
      { session = H.W.Session_id.of_string "browser"
      ; chip_target = None
      ; chip_epoch = 0
      ; revision = 0
      ; workspace = H.W.Workspace_id.of_string "inspection"
      }
    in
    let cmds =
      List.init 20 ~f:(fun i ->
        let label = sprintf "Action %02d" i in
        H.command label label "" H.Manage_project)
    in
    create
      capture
      (List.init 40 ~f:(fun i ->
         let label = sprintf "Object %02d" i in
         item label label cmds))
  ;;

  let stay = function
    | Stay t -> t
    | _ -> assert false
  ;;

  let labels t = List.map (objects t) ~f:(fun i -> i.label)
  let key t key = stay (input t key)
  let keys t inputs = List.fold inputs ~init:t ~f:key

  let select t label =
    let index =
      List.findi (objects t) ~f:(fun _ i -> String.equal i.label label) |> Option.value_exn |> fst
    in
    select_object ~hints:false ~dimensions:default_dimensions t index
  ;;

  let open_group t label = stay (enter_object (select t label))

  let%test_unit "semantics distinguish explicit IP, test and support from raw libraries" =
    let libraries =
      [ "net.mii", "ip/mii"; "net.test", "ip/mii/test"; "net.cli", "fpga/cli"
      ; "net.helper", "ip/helper"; "net.vendor", "vendor/ip/mii"
      ]
    in
    let root = create state.capture (catalog ~ip_libraries:[ "mii", "ip/mii" ] ~libraries None) in
    assert (Poly.equal (labels root) [ "Project"; "IP Libraries"; "Tests"; "Support"; "Build System" ]);
    let ips = open_group root "IP Libraries" in
    assert (Poly.equal (labels ips) [ "mii" ]);
    assert (List.exists (commands ips) ~f:(fun c -> String.equal c.id "library.new-chip"));
    assert (Poly.equal (labels (open_group root "Tests")) [ "net.test" ]);
    let support = open_group root "Support" in
    assert (Poly.equal (labels support) [ "net.cli"; "net.helper"; "net.vendor" ]);
    assert (List.for_all (commands support) ~f:(fun c -> not (String.equal c.id "library.new-chip")));
    assert (Poly.equal (labels (open_group root "Build System")) (List.map libraries ~f:fst));
    let fallback = create state.capture (catalog ~build_tool:Bazel ~libraries None) in
    let bazel = open_group fallback "IP Libraries" in
    assert (Poly.equal (labels bazel) [ "net.mii"; "net.helper" ]);
    (match (List.hd_exn (commands bazel)).action with
     | Name_starter (Bluespec_module_in "ip/mii") -> ()
     | _ -> assert false);
    let read_only =
      create state.capture (catalog ~ip_libraries:[] ~can_author:false ~libraries None)
    in
    assert (not (List.mem (labels read_only) "IP Libraries" ~equal:String.equal));
    assert (List.is_empty (commands (open_group read_only "Build System")))
  ;;

  let%test_unit "FPGA targets stay within their groups and search returns to its origin" =
    let launch = H.command "image.rtl" "Generate RTL" "" H.Manage_project in
    let synth = H.command "ooc.synth" "Synthesize" "" H.Manage_project in
    let unavailable =
      H.command ~unavailable:"Preview only" "other.rtl" "Generate RTL" "" H.Manage_project
    in
    let fpga_groups =
      [ "Arty A7", [ "eth", "fpga/arty", [ launch ]; "loopback", "fpga/arty", [] ]
      ; "Other Board", [ "eth", "fpga/other", [ unavailable ] ]
      ; "Out-of-context Synthesis", [ "crc", "ip/mii", [ synth ] ]
      ]
    in
    let root = create state.capture (catalog ~fpga_groups ~libraries:[] None) in
    let targets = open_group root "FPGA Targets" in
    let d : Dimensions.t = { width = 82; height = 25 } in
    let click t text =
      let bounds, cells = page t d in
      let c = List.find_exn cells ~f:(fun c -> String.is_substring c.text ~substring:text) in
      let target = hit t d ~x:(bounds.x + c.col) ~y:(bounds.y + c.row) |> Option.value_exn in
      stay (choose ~dimensions:d t target)
    in
    let board = click targets "Arty A7" in
    assert (Poly.equal (labels board) [ "eth"; "loopback" ]);
    let actions = key board Enter in
    (match input actions Enter with
     | Invoke command -> assert (phys_equal command launch)
     | _ -> assert false);
    let filtered = keys board [ Character '/'; Text "LOOP"; Escape ] in
    assert (Poly.equal (labels filtered) [ "loopback" ]);
    let results = keys filtered [ Character '?'; Text "eth"; Escape ] in
    let parents = List.map (entries results) ~f:(fun (_, parents) -> List.last_exn parents) in
    assert (Poly.equal (breadcrumb parents) [ "Arty A7"; "Other Board" ]);
    let narrowed =
      keys results [ Character '?'; Paste_start; Text " Other"; Enter; Paste_end; Escape ]
    in
    assert (Poly.equal (labels narrowed) [ "eth" ]);
    let blocked = stay (choose narrowed (Command 0)) in
    assert (String.equal blocked.message "Preview only");
    let restored = key blocked Escape in
    assert (Poly.equal (labels restored) [ "loopback" ]);
    assert (Poly.equal (restored.query) (Some "LOOP"));
    let out_of_context = keys restored [ Character '?'; Text "out-of-context"; Enter ] in
    assert (Poly.equal (labels out_of_context) [ "crc" ]);
    assert (phys_equal (List.hd_exn (commands out_of_context)) synth);
    let jumped = click out_of_context "FPGA Targets" in
    assert (Poly.equal (labels jumped) (List.map fpga_groups ~f:fst));
    let bounds, _ = page root { width = 240; height = 90 } in
    assert (bounds.width = 152 && bounds.height = 44 && bounds.x = 44 && bounds.y = 23)
  ;;

  let%test_unit "reading an inactive chip preserves its identity and groups owner-specific profiles" =
    let chip id : Silver_protocol.Asic.Chip.t =
      { id; label = id; default_variant = "default"; variants = [] }
    in
    let asic =
      { Asic_snapshot_fixture.snapshot with
        chips = [ chip "active"; chip "inactive" ]
      ; chip_target = Some { chip = "active"; variant = "default" }
      ; flows = [ { id = "standard"; profiles = [ "balanced" ]; default_profile = "balanced"
                  ; fresh_stage_endpoints = [] } ]
      }
    in
    let root = create state.capture (catalog ~libraries:[] (Some asic)) in
    let chips = open_group root "ASIC Targets" in
    assert (Poly.equal (labels (open_group (open_group chips "Chip: active") "standard")) [ "balanced" ]);
    let inactive = select chips "Chip: inactive" in
    let parent = Option.value_exn (selected inactive) in
    let reply =
      Ok (Silver_protocol.Authoring.Response.Owner_described
            { recipes = []; endpoints = []
            ; flows = [ { id = "timing"; profiles = [ "tuned", [] ]; parameters = [] } ] })
    in
    let flows = receive_owner inactive ~chip:"inactive" ~parent reply in
    let profiles = open_group flows "timing" in
    let action =
      match choose profiles (Command 0) with
      | Invoke c -> c
      | _ -> assert false
    in
    (match action.action with
     | Duplicate_profile (Some ("inactive", "timing", "tuned")) -> ()
     | _ -> assert false);
    let backed = keys (commit profiles action) [ Escape; Escape ] in
    assert (String.equal (Option.value_exn (selected backed)).label "Chip: inactive");
    let repeated = receive_owner backed ~chip:"inactive" ~parent reply in
    assert (Poly.equal (labels repeated) [ "Chip: active"; "Chip: inactive" ]);
    let moved = receive_owner chips ~chip:"inactive" ~parent reply in
    assert (String.equal (Option.value_exn (selected moved)).label "Chip: active");
    assert (Poly.equal (labels (open_group moved "Chip: inactive")) [ "timing" ])
  ;;

  let%test_unit "selected object label uses the theme ink and selection surface" =
    let d : Dimensions.t = { width = 100; height = 30 } in
    let bounds, cells = page state d in
    let row = List.find_exn cells ~f:(fun cell -> Poly.equal cell.role Selection) in
    let ansi image =
      let b = Buffer.create 64 in
      Notty.Render.to_buffer b Notty.Cap.ansi (0, 0) (1, 1) (View.Private.notty_image image);
      Buffer.contents b
    in
    List.iter [ "silver-dark"; "silver-light" ] ~f:(fun key ->
      let scheme = Option.value_exn (Appearance.Scheme.of_key key) in
      let appearance = { Appearance.default with scheme } in
      let label = String.chop_prefix_exn row.text ~prefix:selection_marker in
      let actual =
        render state appearance d View.none
        |> View.crop
             ~l:(bounds.x + row.col + View.width (View.text selection_marker))
             ~t:(bounds.y + row.row)
      in
      let expected =
        View.text
          ~attrs:[ Attr.fg (Host_view.Role.foreground appearance Foreground)
                 ; Attr.bg (Host_view.Role.backdrop appearance Selection) ]
          (String.prefix label 1)
      in
      assert (String.equal (ansi actual) (ansi expected)))
  ;;

  let%test_unit "painted labels hit the scrolled selection in either layout" =
    List.iter
      [ 80, 24; 120, 30 ]
      ~f:(fun (width, height) ->
        let d : Dimensions.t = { width; height } in
        let t =
          List.fold [ H.Character 'G'; Focus; Character 'G' ] ~init:state ~f:(fun t key ->
             stay (input ~dimensions:d t key))
        in
        let buffer = Buffer.create (width * height) in
        Notty.Render.to_buffer
          buffer
          Notty.Cap.dumb
          (0, 0)
          (width, height)
          (View.Private.notty_image (render t Appearance.default d View.none));
        let lines = Buffer.contents buffer |> String.split_lines in
        let locate text =
          List.find_mapi_exn lines ~f:(fun y s ->
            String.substr_index s ~pattern:text
            |> Option.map ~f:(fun bytes ->
              View.width (View.text (String.prefix s bytes)), y))
        in
        let check label expected =
          let x, y = locate label in
          assert (Poly.equal (hit t d ~x ~y) expected);
          x, y
        in
        let _, oy = check "Object 39" (Some (Object 39))
        and ax, ay = check "Action 19" (Some (Command 19)) in
        let ox, oh = check "Objects" (Some (Focus_region Objects))
        and _, ah = check "Actions" (Some (Focus_region Commands)) in
        assert (if width = 80 then oy < ah && ay > ah else oh = ah && ox < ax);
        assert ((stay (scroll t d ~x:ox ~y:oy ~direction:`Up)).object_index = 38);
        assert ((stay (scroll t d ~x:ax ~y:ay ~direction:`Up)).command_index = 18);
        let tx, ty = locate "Manage This Project" in
        assert (tx > 0 && ty > 0);
        ignore (check "[Back to inspection]" (Some Back) : int * int);
        ignore (check "[Filter]" (Some Filter) : int * int);
        assert (Option.is_none (hit t d ~x:0 ~y:ty)))
  ;;

  let%test_unit "keyboard paging keeps independent object and action viewports" =
    List.iter [ 80, 16; 120, 16 ] ~f:(fun (width, height) ->
      let d : Dimensions.t = { width; height } in
      let hints = true in
      let apply t keys =
        List.fold keys ~init:t ~f:(fun t key -> stay (input ~hints ~dimensions:d t key))
      in
      let object_rows t =
        snd (page ~hints t d)
        |> List.filter_map ~f:(fun c ->
          match c.target with Some (Object i) -> Some (i, c) | _ -> None)
      in
      let _, _, _, capacity = viewport ~hints state d Objects in
      let t = apply state [ Character '3'; Scroll_down ] in
      let bounds, cells = page ~hints t d in
      let first, row = List.hd_exn (object_rows t) in
      assert (first = 3 && List.length (object_rows t) = capacity);
      assert (t.object_index = 0 && t.command_index = 0 && t.count = 0);
      assert (Poly.equal (hit ~hints t d ~x:(bounds.x + row.col) ~y:(bounds.y + row.row))
                (Some (Object 3)));
      assert (not (List.exists cells ~f:(fun c -> Poly.equal c.role Selection)));
      assert (List.exists cells ~f:(fun c -> String.equal c.text "For: Object 00"));
      let t = apply t [ Focus; Character '2'; Scroll_down ] in
      assert (Poly.equal t.object_top (`Scroll 3) && Poly.equal t.command_top (`Scroll 2)
              && t.command_index = 0);
      (match input ~hints ~dimensions:d t Enter with
       | Invoke c -> assert (String.equal c.id "Action 00")
       | _ -> assert false);
      let t = apply t [ Character '3'; Character 'j'; Character 'k' ] in
      assert (t.command_index = 2 && Poly.equal t.command_top (`Follow 2));
      let t = apply t [ Character '2'; Character 'k' ] in
      assert (t.command_index = 0 && Poly.equal t.command_top (`Follow 0));
      let t = apply t [ Scroll_down; Focus; Character '4'; Character 'j' ] in
      assert (t.object_index = 4 && Poly.equal t.object_top (`Follow 3));
      assert (Poly.equal t.command_top (`Follow 0));
      let t = apply t [ Character '9'; Character '9'; Scroll_down ] in
      assert (t.object_index = 4 && Poly.equal t.object_top (`Scroll (40 - capacity)));
      let t = apply t [ Character '/'; Scroll_up ] in
      assert (Poly.equal t.object_top (`Scroll (40 - capacity)));
      let filtered = apply t [ Text "39" ] in
      assert (filtered.object_index = 0 && Poly.equal filtered.object_top (`Follow 0));
      assert (List.length (objects filtered) = 1))
  ;;

  let%test_unit "hint choice changes idle help but keeps filters and messages" =
    let text hints t =
      snd (page ~hints t { width = 80; height = 24 })
      |> List.map ~f:(fun cell -> cell.text)
      |> String.concat ~sep:"\n"
    in
    List.iter [ true; false ] ~f:(fun hints ->
      let contains t substring = String.is_substring (text hints t) ~substring in
      assert (Bool.equal (contains state "[/ filter]") hints);
      assert (Bool.equal (contains state "Tab switch pane") hints);
      let editing = stay (input state (Character '/')) in
      assert (contains editing "Filter: ▏");
      let committed = finish_filter (stay (input editing (Text "39"))) in
      assert (contains committed "Filter: 39");
      assert (contains { committed with message = "Owner unavailable" } "Owner unavailable"))
  ;;

  let%test_unit "the first Esc after a filtered action returns to inspection" =
    let apply keys t = List.fold keys ~init:t ~f:(fun t key -> stay (input t key)) in
    let editing = apply [ H.Character '/'; Text "39" ] state in
    (match choose editing (Command 7) with
     | Invoke command ->
       let returned = commit editing command in
       assert (returned.command_index = 7 && Poly.equal returned.query (Some "39"));
       assert (Poly.equal (input returned Escape) Close)
     | _ -> assert false);
    let committed = stay (input editing Escape) in
    assert (List.length (objects committed) = 1);
    assert (Poly.equal (input committed Escape) Close);
    let actions = stay (input editing Focus) in
    assert (Poly.equal actions.query (Some "39"));
    match input actions Enter with
    | Invoke command -> assert (Poly.equal (input (commit actions command) Escape) Close)
    | _ -> assert false
  ;;
end

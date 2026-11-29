open! Core
open Silver_protocol
open Bonsai_term
module H = Workspace_host
module P = Silver_workspaces
module S = Syntax_highlight
module Role = Host_view.Role

(* Rendered-cell checks for syntax highlighting in the bundle preview and the path
   artifact view. Each painted cell is classified by comparing its ANSI rendering with
   the attributes each style would produce, and printed as one code per cell. *)

let artifacts = [| "manifest.json"; "rtl/top.v"; "README.txt" |]

let host ?(preset = Appearance.Preset.Instrument) scheme =
  let host, _, _ = Host_view.refinement_fixture P.Overview.definition in
  { host with appearance = { Appearance.default with preset; scheme }; main_hints = false }
;;

let bundle ~index : Artifact_view.Bundle.t =
  { attempt = "attempt-1"
  ; identity = "sha256:feed"
  ; project = Project_id.of_string "project"
  ; artifacts = Array.map artifacts ~f:Artifact_id.of_string
  ; index
  ; files_top = 0
  ; focus = Preview
  ; loading = false
  ; error = None
  ; generation = 0
  ; awaiting_g = false
  ; search_edit = None
  ; search_query = ""
  ; search_notice = None
  ; search_match = None
  }
;;

let describe id = Artifact_id.to_string id, "Bundle file"

let render_bundle ?preset ?(scheme = Appearance.Scheme.silver_dark) ?query ?current ~width
  ~height ~index content =
  let host = host ?preset scheme in
  let appearance = H.effective_appearance host in
  let layout = Artifact_view.Bundle.layout ~appearance ~width ~height in
  let text = Artifact_view.Path_text.create content in
  let viewport = Artifact_view.Path_text.pane_viewport text layout.preview in
  let b = bundle ~index in
  Option.iter query ~f:(fun query -> b.search_query <- query);
  Option.iter current ~f:(fun row -> b.search_match <- Some (viewport.rows, row));
  let view =
    Host_view.render_bundle_artifact
      host
      ~width
      ~height
      b
      ~describe
      ~truncated:false
      viewport
  in
  appearance, layout.preview, view
;;

let cell_with caps view ~x ~y =
  let buffer = Buffer.create 64 in
  let cell = View.crop ~l:x ~t:y view in
  Notty.Render.to_buffer buffer caps (0, 0) (1, 1) (View.Private.notty_image cell);
  Buffer.contents buffer
;;

(* Categories that share a palette slot share attributes, so cells are classified by
   slot: 'k' keyword and literal ink (metric, bold), 'n' number (metric), 's' string
   (success), 'u' punctuation and comments (muted), 'w' keys/properties/types
   (warning), 'f' functions (accent), 'm' modules (selective). *)
let classes : (char * S.Category.t) list =
  [ 'k', Keyword; 'n', Number; 's', String; 'u', Punctuation; 'w', Property
  ; 'f', Function; 'm', Module
  ]
;;

(* '.' plain, 'M' search match, '?' anything else; [role] is the row's role. *)
let classify appearance ~role view ~x ~y =
  let actual = cell_with Notty.Cap.ansi view ~x ~y in
  let glyph = String.rstrip (cell_with Notty.Cap.dumb view ~x ~y) in
  let glyph = if String.is_empty glyph then " " else glyph in
  let expected attrs = cell_with Notty.Cap.ansi (View.text ~attrs glyph) ~x:0 ~y:0 in
  let candidates =
    ('.', Role.attrs appearance role)
    :: ('M', Role.attrs appearance Matched @ [ Attr.bg (Role.backdrop appearance role) ])
    :: List.map classes ~f:(fun (code, category) ->
      code, Host_view.syntax_attrs appearance ~role category)
  in
  List.find_map candidates ~f:(fun (code, attrs) ->
    if String.equal actual (expected attrs) then Some code else None)
  (* Row padding beyond the text is not a token. *)
  |> Option.value ~default:(if String.equal glyph " " then ' ' else '?')
;;

(* Screen cell of the first text row (below the status row) of [pane]. *)
let text_origin (pane : Artifact_view.Pane.t) =
  let g = pane.geometry in
  ( pane.x + g.border + g.horizontal_padding
  , pane.y + g.border + g.vertical_padding + Artifact_view.Pane.title_rows pane + 1 )
;;

(* The preview's text rows, each followed by its cell codes. *)
let print_rows ?(selected = []) appearance (pane : Artifact_view.Pane.t) view ~rows =
  let x0, y0 = text_origin pane in
  let width = Artifact_view.Pane.text_width pane in
  List.iter (List.range 0 rows) ~f:(fun row ->
    let y = y0 + row in
    let role = if List.mem selected row ~equal:Int.equal then Role.Selection else Foreground in
    let text =
      String.concat
        (List.init width ~f:(fun i ->
           let glyph = String.rstrip (cell_with Notty.Cap.dumb view ~x:(x0 + i) ~y) in
           if String.is_empty glyph then " " else glyph))
    in
    let codes = String.init width ~f:(fun i -> classify appearance ~role view ~x:(x0 + i) ~y) in
    print_endline (String.rstrip text);
    print_endline (String.rstrip codes))
;;

let manifest =
  {|{
  "name": "core", "count": 12, "ok": true, "note": null,
  "path": "src/a\tb.v"
}|}
;;

let%expect_test "JSON preview colours keys, strings, numbers, literals and punctuation" =
  let appearance, pane, view = render_bundle ~width:80 ~height:10 ~index:0 manifest in
  print_rows appearance pane view ~rows:4;
  [%expect {|
    {
    u................................................
      "name": "core", "count": 12, "ok": true, "note"
    ..wwwwwwu.ssssssu.wwwwwwwu.nnu.wwwwu.kkkku.wwwwww
    : null,
    u.kkkku..........................................
      "path": "src/a\tb.v"
    ..wwwwwwu.ssssssnnssss...........................
    |}]
;;

let%expect_test "highlighting survives wrapping onto continuation rows" =
  let content =
    {|{"description": "a long string value that has to wrap onto the next rows", "n": 1}|}
  in
  let appearance, pane, view = render_bundle ~width:40 ~height:16 ~index:0 content in
  print_rows appearance pane view ~rows:3;
  [%expect {|
    {"description": "a long string value
    uwwwwwwwwwwwwwu.ssssssssssssssssssss
     that has to wrap onto the next rows
    ssssssssssssssssssssssssssssssssssss
    ", "n": 1}
    su.wwwu.nu..........................
    |}]
;;

let%expect_test "search matches override highlighting; the current row keeps colours" =
  let appearance, pane, view =
    render_bundle ~width:80 ~height:10 ~index:0 ~query:"core" ~current:1 manifest
  in
  (* Row 1 is the current match: plain cells take the Selection role, tokens keep their
     ink over the Selection backdrop in bold (so the number reads as 'k'), and "core"
     takes Matched. *)
  print_rows appearance pane view ~rows:3 ~selected:[ 1 ];
  [%expect {|
    {
    u................................................
      "name": "core", "count": 12, "ok": true, "note"
    ..wwwwwwu.sMMMMsu.wwwwwwwu.kku.wwwwu.kkkku.wwwwww
    : null,
    u.kkkku..........................................
    |}]
;;

let%expect_test "unknown file types stay plain" =
  let appearance, pane, view = render_bundle ~width:80 ~height:10 ~index:2 manifest in
  print_rows appearance pane view ~rows:3;
  [%expect {|
    {
    .................................................
      "name": "core", "count": 12, "ok": true, "note"
    .................................................
    : null,
    .................................................
    |}]
;;

let%expect_test "Verilog block comments span rows in the path artifact view" =
  let content =
    "/* blackbox\n   macro */\nmodule top (input wire clk);\n  sky130_inv u0 (.A(clk));\nendmodule"
  in
  let host = host Appearance.Scheme.silver_light in
  let appearance = H.effective_appearance host in
  let pane = Artifact_view.Path_text.layout ~appearance ~width:50 ~height:9 in
  let text = Artifact_view.Path_text.create content in
  let viewport = Artifact_view.Path_text.pane_viewport text pane in
  let view =
    Host_view.render_path_artifact
      host
      ~width:50
      ~height:9
      ~label:"rtl/top.v"
      ~preparation:true
      ~truncated:false
      viewport
  in
  print_rows appearance pane view ~rows:4;
  [%expect {|
    /* blackbox
    uuuuuuuuuuu...................................
       macro */
    uuuuuuuuuuu...................................
    module top (input wire clk);
    kkkkkk.mmm.ukkkkk.wwww....uu..................
      sky130_inv u0 (.A(clk));
    ..mmmmmmmmmm....uuwu...uuu....................
    |}]
;;

let%expect_test "colours come from the active palette in light and dark schemes" =
  let key_cell ?preset scheme =
    let appearance, pane, view = render_bundle ?preset ~scheme ~width:80 ~height:10 ~index:0 manifest in
    let x0, y0 = text_origin pane in
    let x = x0 + 2
    and y = y0 + 1 in
    let p = Appearance.Scheme.palette scheme in
    let attrs =
      [ Attr.fg (Role.color p.warning); Attr.bg (Role.backdrop appearance Foreground) ]
    in
    let actual = cell_with Notty.Cap.ansi view ~x ~y in
    actual, String.equal actual (cell_with Notty.Cap.ansi (View.text ~attrs "\"") ~x:0 ~y:0)
  in
  let dark, dark_ok = key_cell Appearance.Scheme.silver_dark
  and light, light_ok = key_cell Appearance.Scheme.silver_light
  and studio, studio_ok = key_cell ~preset:Studio Appearance.Scheme.silver_light in
  print_s
    [%sexp
      { dark_key_is_palette_warning = (dark_ok : bool)
      ; light_key_is_palette_warning = (light_ok : bool)
      ; studio_key_uses_card_backdrop = (studio_ok : bool)
      ; schemes_differ = (not (String.equal dark light) : bool)
      ; studio_differs_from_instrument = (not (String.equal studio light) : bool)
      }];
  [%expect {|
    ((dark_key_is_palette_warning true) (light_key_is_palette_warning true)
     (studio_key_uses_card_backdrop true) (schemes_differ true)
     (studio_differs_from_instrument true))
    |}];
  (* Every scheme: each token takes its palette slot over the row backdrop. *)
  let mismatches =
    List.filter Appearance.Scheme.all ~f:(fun scheme ->
      let appearance, pane, view =
        render_bundle ~scheme ~width:80 ~height:10 ~index:0 manifest
      in
      let p = Appearance.Scheme.palette scheme in
      let x0, y0 = text_origin pane in
      let y = y0 + 1 in
      let bg = Attr.bg (Role.backdrop appearance Foreground) in
      (* [  "name": "core", "count": 12, "ok": true, ...] *)
      List.exists
        [ 2, "\"", [ Attr.fg (Role.color p.warning); bg ]
        ; 8, ":", [ Attr.fg (Role.color p.muted); bg ]
        ; 10, "\"", [ Attr.fg (Role.color p.success); bg ]
        ; 27, "1", [ Attr.fg (Role.color p.metric); bg ]
        ; 37, "t", [ Attr.fg (Role.color p.metric); bg; Attr.bold ]
        ]
        ~f:(fun (x, glyph, attrs) ->
          not
            (String.equal
               (cell_with Notty.Cap.ansi view ~x:(x0 + x) ~y)
               (cell_with Notty.Cap.ansi (View.text ~attrs glyph) ~x:0 ~y:0))))
  in
  print_s
    [%sexp
      { schemes = (List.length Appearance.Scheme.all : int)
      ; mismatches = (List.map mismatches ~f:Appearance.Scheme.key : string list)
      }];
  [%expect {| ((schemes 71) (mismatches ())) |}]
;;

(* Compact JSON is shown re-indented; rows, counts, search and highlighting all refer to
   the displayed (formatted) lines, and [p] toggles back to the raw text. *)
module Formatting = struct
  let minified = {|{"name":"core","sizes":[1,-1.5e+10],"ok":true,"empty":{}}|}

  let render ?query ~text ~width ~height () =
    let host = host Appearance.Scheme.silver_dark in
    let appearance = H.effective_appearance host in
    let layout = Artifact_view.Bundle.layout ~appearance ~width ~height in
    let viewport = Artifact_view.Path_text.pane_viewport text layout.preview in
    let b = bundle ~index:0 in
    Option.iter query ~f:(fun query ->
      (* As main.ml's [find]: the first displayed row containing the query. *)
      b.search_query <- query;
      Array.findi viewport.rows ~f:(fun _ row ->
        String.is_substring (String.lowercase row) ~substring:(String.lowercase query))
      |> Option.iter ~f:(fun (index, _) -> b.search_match <- Some (viewport.rows, index)));
    let view =
      Host_view.render_bundle_artifact
        host
        ~width
        ~height
        b
        ~describe
        ~truncated:false
        viewport
    in
    appearance, layout.preview, view
  ;;

  let print_view view =
    Host_view.plain_text view
    |> String.split_lines
    |> List.iter ~f:(fun line -> print_endline (String.rstrip line))
  ;;

  let%expect_test "minified JSON shows indented, highlighted and counted by display line" =
    let text = Artifact_view.Path_text.create ~name:"manifest.json" minified in
    let appearance, pane, view = render ~text ~width:80 ~height:14 () in
    print_view view;
    [%expect {|
      preparation bundle · attempt attempt-1
      Bundle: sha256:feed
      ╭ files 1/3 ─────────────╮ ╭ preview · manifest.json ──────────────────────────╮
      │> manifest.json         │ │ Bundle file · Lines 1–8 of 9 · formatted          │
      │  rtl/top.v             │ │ {                                                 │
      │  README.txt            │ │   "name": "core",                                 │
      │                        │ │   "sizes": [                                      │
      │                        │ │     1,                                            │
      │                        │ │     -1.5e+10                                      │
      │                        │ │   ],                                              │
      │                        │ │   "ok": true,                                     │
      │                        │ │   "empty": {}                                     │
      ╰────────────────────────╯ ╰───────────────────────────────────────────────────╯
      Esc back | Tab/h/l focus | j/k scroll | gg/G | / find | n/N next | p raw
      |}];
    print_rows appearance pane view ~rows:4;
    [%expect {|
      {
      u................................................
        "name": "core",
      ..wwwwwwu.ssssssu................................
        "sizes": [
      ..wwwwwwwu.u.....................................
          1,
      ....nu...........................................
      |}]
  ;;

  let%expect_test "search lands on formatted lines" =
    let text = Artifact_view.Path_text.create ~name:"manifest.json" minified in
    let appearance, pane, view = render ~query:"-1.5" ~text ~width:80 ~height:14 () in
    print_rows appearance pane view ~rows:6 ~selected:[ 4 ];
    [%expect {|
      {
      u................................................
        "name": "core",
      ..wwwwwwu.ssssssu................................
        "sizes": [
      ..wwwwwwwu.u.....................................
          1,
      ....nu...........................................
          -1.5e+10
      ....MMMMkkkk
        ],
      ..uu.............................................
      |}]
  ;;

  let%expect_test "p toggles to the raw text and back" =
    let text = Artifact_view.Path_text.create ~name:"manifest.json" minified in
    assert (Artifact_view.Path_text.toggle_format text);
    let _, _, view = render ~text ~width:80 ~height:8 () in
    print_view view;
    [%expect {|
      preparation bundle · attempt attempt-1
      Bundle: sha256:feed
      ╭ files 1/3 ─────────────╮ ╭ preview · manifest.json ──────────────────────────╮
      │> manifest.json         │ │ Bundle file · Lines 1–2 of 2                      │
      │  rtl/top.v             │ │ {"name":"core","sizes":[1,-1.5e+10],"ok":true,"em │
      │  README.txt            │ │ pty":{}}                                          │
      ╰────────────────────────╯ ╰───────────────────────────────────────────────────╯
      Esc back | Tab/h/l focus | j/k scroll | gg/G | / find | n/N next | p format
      |}];
    assert (Artifact_view.Path_text.toggle_format text);
    let _, _, view = render ~text ~width:80 ~height:8 () in
    print_view view;
    [%expect {|
      preparation bundle · attempt attempt-1
      Bundle: sha256:feed
      ╭ files 1/3 ─────────────╮ ╭ preview · manifest.json ──────────────────────────╮
      │> manifest.json         │ │ Bundle file · Lines 1–2 of 9 · formatted          │
      │  rtl/top.v             │ │ {                                                 │
      │  README.txt            │ │   "name": "core",                                 │
      ╰────────────────────────╯ ╰───────────────────────────────────────────────────╯
      Esc back | Tab/h/l focus | j/k scroll | gg/G | / find | n/N next | p raw
      |}]
  ;;

  let%expect_test "pretty, non-JSON and invalid files are shown as written" =
    List.iter
      [ "manifest.json", "{\n  \"a\": 1\n}"
      ; "notes.txt", minified
      ; "broken.json", {|{"a":1,,"b":2}|}
      ]
      ~f:(fun (name, content) ->
        let text = Artifact_view.Path_text.create ~name content in
        assert (not (Artifact_view.Path_text.toggle_format text));
        let host = host Appearance.Scheme.silver_dark in
        let appearance = H.effective_appearance host in
        let pane = Artifact_view.Path_text.layout ~appearance ~width:60 ~height:6 in
        let viewport = Artifact_view.Path_text.pane_viewport text pane in
        Host_view.render_path_artifact
          host
          ~width:60
          ~height:6
          ~label:name
          ~preparation:true
          ~truncated:false
          viewport
        |> print_view);
    [%expect {|
      preparation bundle artifact
      ╭ manifest.json ───────────────────────────────────────────╮
      │ Lines 1–1 of 3                                           │
      │ {                                                        │
      ╰──────────────────────────────────────────────────────────╯
      Esc back | j/k scroll | PgUp/PgDn page | Home/End
      preparation bundle artifact
      ╭ notes.txt ───────────────────────────────────────────────╮
      │ Lines 1–1 of 2                                           │
      │ {"name":"core","sizes":[1,-1.5e+10],"ok":true,"empty":{} │
      ╰──────────────────────────────────────────────────────────╯
      Esc back | j/k scroll | PgUp/PgDn page | Home/End
      preparation bundle artifact
      ╭ broken.json ─────────────────────────────────────────────╮
      │ Lines 1–1 of 1                                           │
      │ {"a":1,,"b":2}                                           │
      ╰──────────────────────────────────────────────────────────╯
      Esc back | j/k scroll | PgUp/PgDn page | Home/End
      |}]
  ;;

  let%expect_test "a cut-off minified file is formatted best-effort and says so" =
    let text =
      Artifact_view.Path_text.create ~name:"manifest.json" {|{"a":[1,2],"b":{"c":"cut|}
    in
    let host = host Appearance.Scheme.silver_light in
    let appearance = H.effective_appearance host in
    let pane = Artifact_view.Path_text.layout ~appearance ~width:60 ~height:12 in
    let viewport = Artifact_view.Path_text.pane_viewport text pane in
    Host_view.render_path_artifact
      host
      ~width:60
      ~height:12
      ~label:"manifest.json"
      ~preparation:true
      ~truncated:true
      viewport
    |> print_view;
    [%expect {|
      preparation bundle artifact
      ╭ manifest.json ───────────────────────────────────────────╮
      │ Lines 1–7 of 7 · formatted (incomplete) · Truncated at 1 │
      │ {                                                        │
      │   "a": [                                                 │
      │     1,                                                   │
      │     2                                                    │
      │   ],                                                     │
      │   "b": {                                                 │
      │     "c": "cut                                            │
      ╰──────────────────────────────────────────────────────────╯
      Esc back | j/k scroll | PgUp/PgDn page | Home/End | p raw
      |}]
  ;;
end

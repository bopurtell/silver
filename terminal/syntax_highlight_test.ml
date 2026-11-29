open! Core
module S = Syntax_highlight

let show = S.annotate

let%expect_test "language detection goes by file name" =
  List.iter
    [ "dune"; "src/dune"; "dune-project"; "lib/core.ml"; "core.mli"; "rtl/top.v"
    ; "top.sv"; "manifest.json"; "constraints.sdc"; "flow.tcl"; "info.yaml"; "ci.yml"
    ; "README.md"; "Makefile"; ".json"; "notes"
    ]
    ~f:(fun name ->
      print_s [%sexp (name : string), (S.Language.of_name name : S.Language.t option)]);
  [%expect {|
    (dune (Dune))
    (src/dune (Dune))
    (dune-project (Dune))
    (lib/core.ml (Ocaml))
    (core.mli (Ocaml))
    (rtl/top.v (Verilog))
    (top.sv (Verilog))
    (manifest.json (Json))
    (constraints.sdc (Tcl))
    (flow.tcl (Tcl))
    (info.yaml (Yaml))
    (ci.yml (Yaml))
    (README.md ())
    (Makefile ())
    (.json ())
    (notes ())
    |}]
;;

let%expect_test "ocaml" =
  show
    Ocaml
    {|open! Core
(* A comment (* nested *)
   still a comment *) let x = 42
let rec add ~left ?(right = 0x1F) () = left + right
type 'a t = Leaf | Node of 'a t * 'a t
let s = "tab\t" ^ {id|quoted "raw"|id} ^ String.make 1 'c'
let multi = "first
second\n" in Some (List.map xs ~f:(fun x -> x.field, 1.5e-3, true))|};
  [%expect {|
    <kw|open><op|!> <mod|Core>
    <com|(* A comment (* nested *)>
    <com|   still a comment *)> <kw|let> x <op|=> <num|42>
    <kw|let> <kw|rec> <fn|add> <prop|~left> <op|?><p|(>right <op|=> <num|0x1F><p|)> <p|(><p|)> <op|=> left <op|+> right
    <kw|type> <ty|'a> <ty|t> <op|=> <ctor|Leaf> <p||> <ctor|Node> <kw|of> <ty|'a> t <op|*> <ty|'a> t
    <kw|let> s <op|=> <str|"><str|tab><esc|\t><str|"> <op|^> <str|{id|quoted "raw"|id}> <op|^> <mod|String><p|.><fn|make> <num|1> <str|'c'>
    <kw|let> multi <op|=> <str|"><str|first>
    <str|second><esc|\n><str|"> <kw|in> <ctor|Some> <p|(><mod|List><p|.><fn|map> xs <prop|~f:><p|(><kw|fun> x <op|->> x<p|.><prop|field><p|,> <num|1.5e-3><p|,> <const|true><p|)><p|)>
    |}]
;;

let%expect_test "dune and sexp" =
  show
    Dune
    {|(library
 (name terminal_presentation) ; trailing comment
 (flags (:standard -w +a))
 (libraries core "quoted\"lib")
 #| block
    comment |# (preprocess (pps ppx_jane)))
(rule (action (run %{exe:main.exe} 42)))|};
  [%expect {|
    <p|(><kw|library>
     <p|(><prop|name> terminal_presentation<p|)> <com|; trailing comment>
     <p|(><prop|flags> <p|(><const|:standard> -w +a<p|)><p|)>
     <p|(><prop|libraries> core <str|"><str|quoted><esc|\"><str|lib"><p|)>
     <com|#| block>
    <com|    comment |#> <p|(><prop|preprocess> <p|(><prop|pps> ppx_jane<p|)><p|)><p|)>
    <p|(><kw|rule> <p|(><prop|action> <p|(><prop|run> <const|%{exe:main.exe}> <num|42><p|)><p|)><p|)>
    |}]
;;

let%expect_test "json keys versus values" =
  show
    Json
    {|{
  "name": "core",
  "count": -12.5e3, "ok": true, "missing": null,
  "list": ["a\n", 1, false],
  "nested": {"key" : "value"}
}|};
  [%expect {xxx|
    <p|{>
      <prop|"name"><p|:> <str|"><str|core"><p|,>
      <prop|"count"><p|:> <num|-12.5e3><p|,> <prop|"ok"><p|:> <const|true><p|,> <prop|"missing"><p|:> <const|null><p|,>
      <prop|"list"><p|:> <p|[><str|"><str|a><esc|\n><str|"><p|,> <num|1><p|,> <const|false><p|]><p|,>
      <prop|"nested"><p|:> <p|{><prop|"key"> <p|:> <str|"><str|value"><p|}>
    <p|}>
    |xxx}]
;;

let%expect_test "verilog" =
  show
    Verilog
    {|`timescale 1ns/1ps
(* blackbox *)
module top #(parameter WIDTH = 8) (
  input  wire             clk, // clock
  output reg [WIDTH-1:0]  q
);
  /* block
     comment */ assign q = 8'hFF + 4'b10_x1 + 'd3;
  sky130_fd_sc_hd__inv_1 u_inv (.A(clk), .Y(n1));
  fifo #(.DEPTH(4)) u_fifo ();
  always @(posedge clk) $display("q=%d\n", q);
  function automatic logic [3:0] f(input int a); endfunction
endmodule|};
  [%expect {|
    <kw|`timescale> <num|1ns><op|/><num|1ps>
    <prop|(* blackbox *)>
    <kw|module> <mod|top> <op|#><p|(><kw|parameter> WIDTH <op|=> <num|8><p|)> <p|(>
      <kw|input>  <ty|wire>             clk<p|,> <com|// clock>
      <kw|output> <ty|reg> <p|[>WIDTH<op|-><num|1><p|:><num|0><p|]>  q
    <p|)><p|;>
      <com|/* block>
    <com|     comment */> <kw|assign> q <op|=> <num|8'hFF> <op|+> <num|4'b10_x1> <op|+> <num|'d3><p|;>
      <mod|sky130_fd_sc_hd__inv_1> u_inv <p|(><p|.><prop|A><p|(>clk<p|)><p|,> <p|.><prop|Y><p|(>n1<p|)><p|)><p|;>
      <mod|fifo> <op|#><p|(><p|.><prop|DEPTH><p|(><num|4><p|)><p|)> u_fifo <p|(><p|)><p|;>
      <kw|always> <op|@><p|(><kw|posedge> clk<p|)> <fn|$display><p|(><str|"><str|q=%d><esc|\n><str|"><p|,> q<p|)><p|;>
      <kw|function> <kw|automatic> <ty|logic> <p|[><num|3><p|:><num|0><p|]> <fn|f><p|(><kw|input> <ty|int> a<p|)><p|;> <kw|endfunction>
    <kw|endmodule>
    |}]
;;

let%expect_test "sdc and tcl" =
  show
    Tcl
    {|# Clock constraints
create_clock -name clk -period 10.0 [get_ports clk]
set_input_delay 2 -clock clk [all_inputs] ; # trailing
set period $::env(PERIOD)
puts "period is ${period}
still string"
set_output_delay \
  -max 1.5 [all_outputs]|};
  [%expect {|
    <com|# Clock constraints>
    <fn|create_clock> <prop|-name> clk <prop|-period> <num|10.0> <p|[><fn|get_ports> clk<p|]>
    <fn|set_input_delay> <num|2> <prop|-clock> clk <p|[><fn|all_inputs><p|]> <p|;> <com|# trailing>
    <kw|set> period <const|$::env(PERIOD)>
    <kw|puts> <str|"><str|period is ><const|${period}>
    <str|still string">
    <fn|set_output_delay> \
      <prop|-max> <num|1.5> <p|[><fn|all_outputs><p|]>
    |}]
;;

let%expect_test "yaml" =
  show
    Yaml
    {|# TinyTapeout info
---
project:
  title: "Counter"   # quoted
  author: Someone
  tiles: 1x2
  clock_hz: 50000000
  enabled: true
  language: Verilog
  source_files:
    - "project.v"
    - counter.v
  description: |
    A block scalar
      spanning lines: not keys
  flow: [a, b: 1]
pinout: {ui: 'in', uo: out}
anchor: &base !tag value|};
  [%expect {xxx|
    <com|# TinyTapeout info>
    <p|--->
    <prop|project><p|:>
      <prop|title><p|:> <str|"><str|Counter">   <com|# quoted>
      <prop|author><p|:> <str|Someone>
      <prop|tiles><p|:> <str|1x2>
      <prop|clock_hz><p|:> <num|50000000>
      <prop|enabled><p|:> <const|true>
      <prop|language><p|:> <str|Verilog>
      <prop|source_files><p|:>
        <p|-> <str|"><str|project.v">
        <p|-> <str|counter.v>
      <prop|description><p|:> <op||>
        <str|A block scalar>
          <str|spanning lines: not keys>
      <prop|flow><p|:> <p|[><str|a><p|,> <prop|b><p|:> <num|1><p|]>
    <prop|pinout><p|:> <p|{><prop|ui><p|:> <str|'in'><p|,> <prop|uo><p|:> <str|out><p|}>
    <prop|anchor><p|:> <const|&base> <ty|!tag> <str|value>
    |xxx}]
;;

let%expect_test "states carry multi-line constructs into later lines" =
  let lines = [| "(* open"; "still comment"; "*) let x = 1" |] in
  let document = S.Document.create Ocaml lines in
  (* Asking for a later line first computes the entry states it needs. *)
  print_s [%sexp (S.Document.spans document 2 : S.Span.t list)];
  print_s [%sexp (S.Document.spans document 1 : S.Span.t list)];
  [%expect {|
    (((start 0) (stop 2) (category Comment))
     ((start 3) (stop 6) (category Keyword))
     ((start 9) (stop 10) (category Operator))
     ((start 11) (stop 12) (category Number)))
    (((start 0) (stop 13) (category Comment)))
    |}];
  print_s
    [%sexp
      (S.clip [ { start = 2; stop = 10; category = String } ] ~offset:4 ~length:4
       : S.Span.t list)];
  [%expect {| (((start 0) (stop 4) (category String))) |}]
;;

open! Core
module J = Json_format

(* Whitespace outside strings removed: formatting must preserve this exactly. *)
let tokens text =
  let buffer = Buffer.create (String.length text) in
  let in_string = ref false
  and escaped = ref false in
  String.iter text ~f:(fun c ->
    if !in_string
    then (
      Buffer.add_char buffer c;
      if !escaped
      then escaped := false
      else if Char.equal c '\\'
      then escaped := true
      else if Char.equal c '"'
      then in_string := false)
    else if Char.equal c '"'
    then (
      in_string := true;
      Buffer.add_char buffer c)
    else if not (String.mem " \t\r\n" c)
    then Buffer.add_char buffer c);
  Buffer.contents buffer
;;

let show text =
  match J.reformat text with
  | None -> print_endline "<raw>"
  | Some (formatted, outcome) ->
    assert (String.equal (tokens formatted) (tokens text));
    print_s [%sexp (outcome : J.outcome)];
    print_endline (String.rstrip ~drop:(Char.equal '\n') formatted)
;;

let%expect_test "minified nesting, empty containers and verbatim scalars" =
  show
    {|{"name":"core","sizes":[1,-1.5e+10,0.25E-3],"empty":{},"none":[],"ok":true,"n":null,"nested":{"deep":[{"a":[]}]}}|};
  [%expect {|
    Complete
    {
      "name": "core",
      "sizes": [
        1,
        -1.5e+10,
        0.25E-3
      ],
      "empty": {},
      "none": [],
      "ok": true,
      "n": null,
      "nested": {
        "deep": [
          {
            "a": []
          }
        ]
      }
    }
    |}]
;;

let%expect_test "strings keep braces, commas, quotes, escapes and unicode" =
  show {|["{a, b}: [c]","say \"hi\", ok","tab\t\u00e9\\","é界 ✓",{"k\"ey":"v,}"}]|};
  [%expect {|
    Complete
    [
      "{a, b}: [c]",
      "say \"hi\", ok",
      "tab\t\u00e9\\",
      "é界 ✓",
      {
        "k\"ey": "v,}"
      }
    ]
    |}]
;;

let%expect_test "already pretty files are left as written" =
  List.iter
    [ "{\n  \"a\": 1,\n  \"b\": [ 1, 2 ]\n}\n"
    ; (* Yojson keeps short lists on one line; a long string value is not compact. *)
      "{\n  \"files\": [ \"a.v\", \"b.v\" ],\n  \"description\": \""
      ^ String.make 200 'x'
      ^ "\"\n}\n"
    ]
    ~f:show;
  [%expect {|
    <raw>
    <raw>
    |}]
;;

let%expect_test "compact multi-line files with long dense lines are reformatted" =
  show ("{\"header\": 1,\n\"rows\": [" ^ String.concat ~sep:"," (List.init 60 ~f:Int.to_string) ^ "]}\n");
  [%expect {|
    Complete
    {
      "header": 1,
      "rows": [
        0,
        1,
        2,
        3,
        4,
        5,
        6,
        7,
        8,
        9,
        10,
        11,
        12,
        13,
        14,
        15,
        16,
        17,
        18,
        19,
        20,
        21,
        22,
        23,
        24,
        25,
        26,
        27,
        28,
        29,
        30,
        31,
        32,
        33,
        34,
        35,
        36,
        37,
        38,
        39,
        40,
        41,
        42,
        43,
        44,
        45,
        46,
        47,
        48,
        49,
        50,
        51,
        52,
        53,
        54,
        55,
        56,
        57,
        58,
        59
      ]
    }
    |}]
;;

let%expect_test "truncated input is formatted best-effort; invalid input stays raw" =
  show {|{"a":[1,2],"b":{"c":"unterminated, {str|};
  show {|{"a":[1,2],"b":tru|};
  show {|{"a":1,}|};
  show {|{"a" 1}|};
  show {|[1,2]]|};
  show {|{"a":1} {"b":2}|};
  show {|not json, really|};
  show {|{"a":01x}|};
  [%expect {|
    Incomplete
    {
      "a": [
        1,
        2
      ],
      "b": {
        "c": "unterminated, {str
    Incomplete
    {
      "a": [
        1,
        2
      ],
      "b": tru
    <raw>
    <raw>
    <raw>
    <raw>
    <raw>
    <raw>
    |}]
;;

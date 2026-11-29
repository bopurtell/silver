open! Core

(* Lexical highlighting for read-only artifact previews (preparation bundles and path
   artifacts). Categories and their colours follow Cobalt's editor: [Category] mirrors
   [Cobalt_highlight.Category], and [color] resolves each one through the same palette
   slot that [Editor_theme.of_scheme] hands Cobalt for the matching syntax role, so a
   file looks the same in the preview and in the embedded editor. Cobalt's tree-sitter
   provider is private and covers only OCaml and SystemVerilog; previews also need
   dune, JSON, SDC/Tcl and YAML, so these are small line lexers whose multi-line
   constructs (comments, strings, YAML block scalars) carry across lines in [State]. *)

module Category = struct
  type t =
    | Keyword
    | String
    | Escape
    | Number
    | Comment
    | Type
    | Constructor
    | Module
    | Function
    | Variable
    | Property
    | Operator
    | Punctuation
    | Constant
  [@@deriving sexp_of, equal, compare, enumerate]

  let tag = function
    | Keyword -> "kw"
    | String -> "str"
    | Escape -> "esc"
    | Number -> "num"
    | Comment -> "com"
    | Type -> "ty"
    | Constructor -> "ctor"
    | Module -> "mod"
    | Function -> "fn"
    | Variable -> "var"
    | Property -> "prop"
    | Operator -> "op"
    | Punctuation -> "p"
    | Constant -> "const"
  ;;
end

module Language = struct
  type t =
    | Ocaml
    | Dune
    | Json
    | Verilog
    | Tcl
    | Yaml
  [@@deriving sexp_of, equal, enumerate]

  (* By file name only, as Cobalt does: no content sniffing. *)
  let of_name name =
    let base =
      match String.rsplit2 (String.strip name) ~on:'/' with
      | Some (_, base) -> base
      | None -> String.strip name
    in
    match base with
    | "dune" | "dune-project" | "dune-workspace" -> Some Dune
    | _ ->
      (match String.rsplit2 base ~on:'.' with
       | None | Some ("", _) -> None
       | Some (_, extension) ->
         (match String.lowercase extension with
          | "ml" | "mli" -> Some Ocaml
          | "sexp" -> Some Dune
          | "json" -> Some Json
          | "v" | "vh" | "sv" | "svh" -> Some Verilog
          | "sdc" | "tcl" | "xdc" -> Some Tcl
          | "yaml" | "yml" -> Some Yaml
          | _ -> None))
  ;;
end

module Span = struct
  (* Half-open byte range of one logical line. *)
  type t =
    { start : int
    ; stop : int
    ; category : Category.t
    }
  [@@deriving sexp_of, equal]
end

module State = struct
  type sexp_mode =
    | Code
    | Text
    | Block_comment of int
  [@@deriving sexp_of, equal]

  type t =
    | Normal
    | Ocaml_comment of int
    | Ocaml_string
    | Ocaml_quoted of string
    | Verilog_comment
    | Sexp of
        { depth : int
        ; head : bool
        ; mode : sexp_mode
        }
    | Tcl_string
    | Tcl_continued
    | Yaml_block of int
  [@@deriving sexp_of, equal]

  let initial = Normal
end

(* Palette slots as [Editor_theme.of_scheme] passes them to Cobalt's [Theme.of_base16]
   (Keyword is base16 slot 14, String 11, Number/Constant 9, Comment 3, Type 10,
   Function 13, Module 12), with Cobalt's [syntax_role] folding (Property is Type;
   Constructor and Escape are Constant; Variable and Operator are plain foreground).
   Punctuation is plain in the editor; previews mute it so structure (JSON in
   particular) recedes behind keys and values. *)
let color (p : Theme_catalog.palette) : Category.t -> Theme_catalog.rgb = function
  | Keyword -> p.metric
  | String -> p.success
  | Number | Constant | Constructor | Escape -> p.metric
  | Comment | Punctuation -> p.muted
  | Type | Property -> p.warning
  | Function -> p.accent
  | Module -> p.selective
  | Variable | Operator -> p.foreground
;;

(* Silver's palettes give keywords, numbers and constants one slot; weight keeps
   keywords and literal constants (true, false, null) apart from numbers. *)
let bold : Category.t -> bool = function
  | Keyword | Constant -> true
  | _ -> false
;;

(* Lexer plumbing *)

type ctx =
  { text : string
  ; len : int
  ; mutable spans : Span.t list
  }

let add ctx start stop category =
  if stop > start then ctx.spans <- { Span.start; stop; category } :: ctx.spans
;;

let is_space c = Char.equal c ' ' || Char.equal c '\t' || Char.equal c '\r'
let is_digit = Char.is_digit
let is_lower c = Char.is_lowercase c || Char.equal c '_'
let is_ident c = Char.is_alphanum c || Char.equal c '_'

let rec skip ctx i ~f = if i < ctx.len && f ctx.text.[i] then skip ctx (i + 1) ~f else i
let skip_spaces ctx i = skip ctx i ~f:is_space
let at ctx i c = i < ctx.len && Char.equal ctx.text.[i] c
let char_at ctx i = if i < ctx.len then Some ctx.text.[i] else None

let starts ctx i prefix =
  let n = String.length prefix in
  i + n <= ctx.len && String.equal (String.sub ctx.text ~pos:i ~len:n) prefix
;;

let find ctx i pattern =
  if i >= ctx.len
  then None
  else (
    match String.substr_index ctx.text ~pos:i ~pattern with
    | Some j -> Some j
    | None -> None)
;;

let word ctx start stop = String.sub ctx.text ~pos:start ~len:(stop - start)

(* A double-quoted body from [i] (after any opening quote): backslash escapes take
   [Escape]. Returns the index after the closing quote, or [None] when the line ends
   first. *)
let quoted_body ctx i ~category =
  let rec loop start i =
    if i >= ctx.len
    then (
      add ctx start i category;
      None)
    else (
      match ctx.text.[i] with
      | '"' ->
        add ctx start (i + 1) category;
        Some (i + 1)
      | '\\' ->
        add ctx start i category;
        let stop = Int.min ctx.len (i + 2) in
        add ctx i stop Escape;
        loop stop stop
      | _ -> loop start (i + 1))
  in
  loop i i
;;

let operator_chars = "!$%&*+-./:<=>?@^|~#"
let is_operator c = String.mem operator_chars c

(* OCaml *)

let ocaml_keywords =
  String.Set.of_list
    [ "and"; "as"; "assert"; "begin"; "class"; "constraint"; "do"; "done"; "downto"
    ; "else"; "end"; "exception"; "external"; "for"; "fun"; "function"; "functor"; "if"
    ; "in"; "include"; "inherit"; "initializer"; "lazy"; "let"; "match"; "method"
    ; "module"; "mutable"; "new"; "nonrec"; "object"; "of"; "open"; "private"; "rec"
    ; "sig"; "struct"; "then"; "to"; "try"; "type"; "val"; "virtual"; "when"; "while"
    ; "with"; "lor"; "lxor"; "mod"; "land"; "lsl"; "lsr"; "asr"; "or"
    ]
;;

let ocaml ctx (state : State.t) =
  (* [prev] is the previous keyword when it was the previous token. *)
  let rec comment depth i =
    if i >= ctx.len
    then State.Ocaml_comment depth, i
    else if starts ctx i "(*"
    then comment (depth + 1) (i + 2)
    else if starts ctx i "*)"
    then if depth = 1 then State.Normal, i + 2 else comment (depth - 1) (i + 2)
    else comment depth (i + 1)
  and in_comment ~from depth i =
    let state, stop = comment depth i in
    add ctx from stop Comment;
    match state with
    | Normal -> code ~prev:None stop
    | state -> state
  and in_string i =
    match quoted_body ctx i ~category:String with
    | None -> State.Ocaml_string
    | Some stop -> code ~prev:None stop
  and in_quoted delimiter i =
    match find ctx i ("|" ^ delimiter ^ "}") with
    | None ->
      add ctx i ctx.len String;
      State.Ocaml_quoted delimiter
    | Some j ->
      let stop = j + String.length delimiter + 2 in
      add ctx i stop String;
      code ~prev:None stop
  and code ~prev i =
    if i >= ctx.len
    then State.Normal
    else (
      let c = ctx.text.[i] in
      if is_space c
      then code ~prev (i + 1)
      else if starts ctx i "(*"
      then in_comment ~from:i 1 (i + 2)
      else if Char.equal c '"'
      then (
        add ctx i (i + 1) String;
        in_string (i + 1))
      else if Char.equal c '{'
              &&
              let j = skip ctx (i + 1) ~f:is_lower in
              at ctx j '|'
      then (
        let j = skip ctx (i + 1) ~f:is_lower in
        in_quoted (word ctx (i + 1) j) i)
      else if Char.equal c '\''
      then (
        if at ctx (i + 1) '\\'
        then (
          match find ctx (i + 2) "'" with
          | Some j when j - i <= 10 ->
            add ctx i (j + 1) String;
            code ~prev:None (j + 1)
          | _ ->
            add ctx i (i + 1) Punctuation;
            code ~prev:None (i + 1))
        else if i + 2 < ctx.len && Char.equal ctx.text.[i + 2] '\''
        then (
          add ctx i (i + 3) String;
          code ~prev:None (i + 3))
        else if i + 1 < ctx.len && is_lower ctx.text.[i + 1]
        then (
          let stop = skip ctx (i + 1) ~f:is_ident in
          add ctx i stop Type;
          code
            ~prev:
              (match prev with
               | Some ("type" | "nonrec") -> prev
               | _ -> None)
            stop)
        else code ~prev:None (i + 1))
      else if is_digit c
      then (
        let rec number j =
          if j >= ctx.len
          then j
          else (
            let d = ctx.text.[j] in
            if is_ident d || Char.equal d '.'
            then number (j + 1)
            else if (Char.equal d '-' || Char.equal d '+')
                    && Char.equal (Char.lowercase ctx.text.[j - 1]) 'e'
                    && not (starts ctx i "0x" || starts ctx i "0X")
            then number (j + 1)
            else j)
        in
        let stop = number (i + 1) in
        add ctx i stop Number;
        code ~prev:None stop)
      else if Char.is_uppercase c
      then (
        let stop = skip ctx i ~f:(fun c -> is_ident c || Char.equal c '\'') in
        let category : Category.t =
          if at ctx stop '.'
             || Option.exists prev ~f:(fun k ->
               List.mem [ "module"; "open"; "include"; "functor" ] k ~equal:String.equal)
          then Module
          else Constructor
        in
        add ctx i stop category;
        code ~prev:None stop)
      else if is_lower c
      then (
        let stop = skip ctx i ~f:(fun c -> is_ident c || Char.equal c '\'') in
        let w = word ctx i stop in
        if Set.mem ocaml_keywords w
        then (
          add ctx i stop Keyword;
          code ~prev:(Some w) stop)
        else (
          let next = skip_spaces ctx stop in
          let category : Category.t option =
            if String.equal w "true" || String.equal w "false"
            then Some Constant
            else if i > 0 && Char.equal ctx.text.[i - 1] '.'
            then (
              (* [x.field] is a field; [Module.value] is a value, a function when
                 applied. *)
              let rec word_start j = if j > 0 && is_ident ctx.text.[j - 1] then word_start (j - 1) else j in
              let qualifier = word_start (i - 1) in
              if qualifier < i - 1 && Char.is_uppercase ctx.text.[qualifier]
              then (
                match char_at ctx next with
                | Some c
                  when next > stop
                       && (Char.is_alphanum c || String.mem "_(~?\"'[" c) -> Some Function
                | _ -> None)
              else Some Property)
            else (
              match prev with
              | Some ("type" | "nonrec") -> Some Type
              | Some ("val" | "external") -> Some Function
              | Some ("let" | "rec" | "and") when not (String.equal w "_") ->
                (match char_at ctx next with
                 | Some c
                   when is_lower c
                        || Char.equal c '('
                        || Char.equal c '~'
                        || Char.equal c '?'
                        || Char.equal c '\'' -> Some Function
                 | Some '=' ->
                   let after = skip_spaces ctx (next + 1) in
                   if starts ctx after "fun" then Some Function else None
                 | _ -> None)
              | _ -> None)
          in
          Option.iter category ~f:(add ctx i stop);
          code ~prev:None stop))
      else if (Char.equal c '~' || Char.equal c '?')
              && i + 1 < ctx.len
              && is_lower ctx.text.[i + 1]
      then (
        let stop = skip ctx (i + 1) ~f:is_ident in
        let stop = if at ctx stop ':' then stop + 1 else stop in
        add ctx i stop Property;
        code ~prev:None stop)
      else if is_operator c
      then (
        let stop = skip ctx i ~f:is_operator in
        let w = word ctx i stop in
        let category : Category.t =
          match w with
          | "." | ":" | "|" -> Punctuation
          | _ -> Operator
        in
        add ctx i stop category;
        (* [open!] and [let+] still introduce what follows. *)
        let prev = if String.length w = 1 then prev else None in
        code ~prev stop)
      else if String.mem "()[]{};," c
      then (
        add ctx i (i + 1) Punctuation;
        code ~prev:None (i + 1))
      else code ~prev:None (i + 1))
  in
  match state with
  | Ocaml_comment depth -> in_comment ~from:0 depth 0
  | Ocaml_string -> in_string 0
  | Ocaml_quoted delimiter -> in_quoted delimiter 0
  | _ -> code ~prev:None 0
;;

(* Verilog and SystemVerilog *)

let verilog_keywords =
  String.Set.of_list
    [ "module"; "macromodule"; "endmodule"; "interface"; "endinterface"; "package"
    ; "endpackage"; "program"; "endprogram"; "class"; "endclass"; "extends"
    ; "implements"; "function"; "endfunction"; "task"; "endtask"; "begin"; "end"
    ; "input"; "output"; "inout"; "ref"; "parameter"; "localparam"; "defparam"
    ; "genvar"; "assign"; "deassign"; "initial"; "final"; "always"; "always_ff"
    ; "always_comb"; "always_latch"; "posedge"; "negedge"; "edge"; "if"; "else"
    ; "case"; "casex"; "casez"; "endcase"; "default"; "for"; "foreach"; "while"; "do"
    ; "repeat"; "forever"; "break"; "continue"; "return"; "generate"; "endgenerate"
    ; "typedef"; "enum"; "struct"; "union"; "packed"; "const"; "import"; "export"
    ; "modport"; "new"; "this"; "super"; "assert"; "assume"; "cover"; "property"
    ; "endproperty"; "sequence"; "endsequence"; "disable"; "iff"; "inside"; "with"
    ; "unique"; "unique0"; "priority"; "automatic"; "static"; "fork"; "join"
    ; "join_any"; "join_none"; "wait"; "force"; "release"; "virtual"; "extern"; "pure"
    ; "timeunit"; "timeprecision"; "specify"; "endspecify"; "primitive"
    ; "endprimitive"; "table"; "endtable"; "or"; "and"; "not"; "buf"
    ]
;;

let verilog_types =
  String.Set.of_list
    [ "wire"; "reg"; "logic"; "bit"; "byte"; "int"; "integer"; "shortint"; "longint"
    ; "real"; "realtime"; "shortreal"; "time"; "tri"; "tri0"; "tri1"; "triand"
    ; "trior"; "wand"; "wor"; "uwire"; "supply0"; "supply1"; "signed"; "unsigned"
    ; "string"; "void"; "event"; "chandle"; "var"
    ]
;;

let verilog_directives =
  String.Set.of_list
    [ "include"; "define"; "ifdef"; "ifndef"; "elsif"; "else"; "endif"; "undef"
    ; "timescale"; "default_nettype"; "resetall"; "celldefine"; "endcelldefine"
    ; "line"; "pragma"; "begin_keywords"; "end_keywords"; "undefineall"
    ]
;;

let is_verilog_ident c = is_ident c || Char.equal c '$'

let verilog ctx (state : State.t) =
  (* A function/task header keeps its context across return types and widths. *)
  let keep prev =
    match prev with
    | Some ("function" | "task" | "automatic" | "static") -> prev
    | _ -> None
  in
  let rec block_comment i =
    match find ctx i "*/" with
    | None ->
      add ctx i ctx.len Comment;
      State.Verilog_comment
    | Some j ->
      add ctx i (j + 2) Comment;
      code ~prev:None (j + 2)
  and code ~prev i =
    if i >= ctx.len
    then State.Normal
    else (
      let c = ctx.text.[i] in
      if is_space c
      then code ~prev (i + 1)
      else if starts ctx i "//"
      then (
        add ctx i ctx.len Comment;
        State.Normal)
      else if starts ctx i "/*"
      then block_comment i
      else if Char.equal c '"'
      then (
        match quoted_body ctx (i + 1) ~category:String with
        | None ->
          add ctx i (i + 1) String;
          State.Normal
        | Some stop ->
          add ctx i (i + 1) String;
          code ~prev:None stop)
      else if starts ctx i "(*"
              && (not (at ctx (i + 2) ')'))
              && not (i > 0 && Char.equal ctx.text.[i - 1] '@')
      then (
        let stop = Option.value_map (find ctx (i + 2) "*)") ~default:ctx.len ~f:(( + ) 2) in
        add ctx i stop Property;
        code ~prev:None stop)
      else if Char.equal c '`'
      then (
        let stop = skip ctx (i + 1) ~f:is_ident in
        let category : Category.t =
          if Set.mem verilog_directives (word ctx (i + 1) stop) then Keyword else Constant
        in
        add ctx i (Int.max stop (i + 1)) category;
        code ~prev:None (Int.max stop (i + 1)))
      else if Char.equal c '$' && i + 1 < ctx.len && is_lower ctx.text.[i + 1]
      then (
        let stop = skip ctx (i + 1) ~f:is_verilog_ident in
        add ctx i stop Function;
        code ~prev:None stop)
      else if is_digit c
              || (Char.equal c '\''
                  && Option.exists (char_at ctx (i + 1)) ~f:(fun d ->
                    String.mem "sSbBoOdDhH01xXzZ" d))
      then (
        let digits j = skip ctx j ~f:(fun c -> is_digit c || Char.equal c '_') in
        let j = if is_digit c then digits i else i in
        let j =
          if at ctx j '.' && Option.exists (char_at ctx (j + 1)) ~f:is_digit
          then digits (j + 1)
          else j
        in
        let j =
          if (at ctx j 'e' || at ctx j 'E')
             && Option.exists (char_at ctx (j + 1)) ~f:(fun d ->
               is_digit d || Char.equal d '-' || Char.equal d '+')
          then digits (j + 2)
          else j
        in
        let j =
          if at ctx j '\''
          then (
            let k = j + 1 in
            let k = if at ctx k 's' || at ctx k 'S' then k + 1 else k in
            match char_at ctx k with
            | Some b when String.mem "bBoOdDhH" b ->
              let k = skip_spaces ctx (k + 1) in
              skip ctx k ~f:(fun c -> Char.is_hex_digit c || String.mem "xXzZ?_" c)
            | Some b when String.mem "01xXzZ" b -> k + 1
            | _ -> j)
          else j
        in
        (* Time literals: 10ns, 1.5ps. *)
        let j =
          List.find_map [ "fs"; "ps"; "ns"; "us"; "ms"; "s" ] ~f:(fun unit ->
            if starts ctx j unit
               && not
                    (Option.exists
                       (char_at ctx (j + String.length unit))
                       ~f:is_verilog_ident)
            then Some (j + String.length unit)
            else None)
          |> Option.value ~default:j
        in
        let stop = Int.max j (i + 1) in
        add ctx i stop Number;
        code ~prev:(keep prev) stop)
      else if Char.is_alpha c || Char.equal c '_'
      then (
        let stop = skip ctx i ~f:is_verilog_ident in
        let w = word ctx i stop in
        if Set.mem verilog_keywords w
        then (
          add ctx i stop Keyword;
          code ~prev:(Some w) stop)
        else if Set.mem verilog_types w
        then (
          add ctx i stop Type;
          code ~prev stop)
        else (
          let next = skip_spaces ctx stop in
          let category : Category.t option =
            if String.equal w "null"
            then Some Constant
            else (
              match prev with
              | Some ("module" | "macromodule" | "interface" | "package" | "program")
                -> Some Module
              | Some ("class" | "typedef") -> Some Type
              | Some ("function" | "task" | "automatic" | "static")
                when at ctx next '(' || at ctx next ';' -> Some Function
              | _ ->
                if i > 0 && Char.equal ctx.text.[i - 1] '.'
                then Some Property
                else if at ctx next '#'
                then Some Module
                else if Option.exists (char_at ctx next) ~f:(fun c ->
                          Char.is_alpha c || Char.equal c '_')
                then (
                  (* [type instance (] is an instantiation. *)
                  let after = skip ctx next ~f:is_verilog_ident in
                  let instance = word ctx next after in
                  if at ctx (skip_spaces ctx after) '('
                     && not
                          (Set.mem verilog_keywords instance
                           || Set.mem verilog_types instance)
                  then Some Module
                  else None)
                else None)
          in
          Option.iter category ~f:(add ctx i stop);
          code ~prev:(if Option.is_some category then None else keep prev) stop))
      else if Char.equal c '\\'
      then (
        let stop = skip ctx i ~f:(Fn.non is_space) in
        code ~prev:None stop)
      else if Char.equal c '\'' && at ctx (i + 1) '{'
      then (
        add ctx i (i + 2) Punctuation;
        code ~prev:None (i + 2))
      else if is_operator c && not (Char.equal c '.' || Char.equal c ':')
      then (
        let stop =
          skip ctx i ~f:(fun c ->
            is_operator c && not (Char.equal c '.' || Char.equal c ':' || Char.equal c '$'))
        in
        let stop = Int.max stop (i + 1) in
        add ctx i stop Operator;
        code ~prev stop)
      else if String.mem "()[]{};:,." c
      then (
        add ctx i (i + 1) Punctuation;
        code ~prev:(if String.mem "[]:" c then keep prev else None) (i + 1))
      else code ~prev:None (i + 1))
  in
  match state with
  | Verilog_comment -> block_comment 0
  | _ -> code ~prev:None 0
;;

(* Dune and other s-expressions: the first atom of a top-level form is the stanza
   (Keyword); the head of a nested form is a field (Property). *)

let is_number_word w =
  (not (String.is_empty w))
  && (is_digit w.[0]
      || ((Char.equal w.[0] '-' || Char.equal w.[0] '.')
          && String.length w > 1
          && is_digit w.[1]))
  && Option.is_some (Float.of_string_opt (String.filter w ~f:(Fn.non (Char.equal '_'))))
;;

let sexp ctx (state : State.t) =
  let rec block depth ~nesting i =
    if i >= ctx.len
    then (
      add ctx 0 ctx.len Comment;
      State.Sexp { depth; head = false; mode = Block_comment nesting })
    else if starts ctx i "|#"
    then
      if nesting = 1
      then (
        add ctx 0 (i + 2) Comment;
        code ~depth ~head:false (i + 2))
      else block depth ~nesting:(nesting - 1) (i + 2)
    else if starts ctx i "#|"
    then block depth ~nesting:(nesting + 1) (i + 2)
    else block depth ~nesting (i + 1)
  and block_from depth ~nesting i =
    (* Comment spans start at [i]; [block] assumes line start, so shift it. *)
    let rec scan nesting j =
      if j >= ctx.len
      then (
        add ctx i ctx.len Comment;
        State.Sexp { depth; head = false; mode = Block_comment nesting })
      else if starts ctx j "|#"
      then
        if nesting = 1
        then (
          add ctx i (j + 2) Comment;
          code ~depth ~head:false (j + 2))
        else scan (nesting - 1) (j + 2)
      else if starts ctx j "#|"
      then scan (nesting + 1) (j + 2)
      else scan nesting (j + 1)
    in
    scan nesting (i + 2)
  and text depth i =
    match quoted_body ctx i ~category:String with
    | None -> State.Sexp { depth; head = false; mode = Text }
    | Some stop -> code ~depth ~head:false stop
  and code ~depth ~head i =
    if i >= ctx.len
    then State.Sexp { depth; head; mode = Code }
    else (
      let c = ctx.text.[i] in
      if is_space c
      then code ~depth ~head (i + 1)
      else if Char.equal c ';'
      then (
        add ctx i ctx.len Comment;
        State.Sexp { depth; head; mode = Code })
      else if starts ctx i "#|"
      then block_from depth ~nesting:1 i
      else if starts ctx i "#;"
      then (
        add ctx i (i + 2) Comment;
        code ~depth ~head (i + 2))
      else if Char.equal c '"'
      then (
        add ctx i (i + 1) String;
        text depth (i + 1))
      else if Char.equal c '('
      then (
        add ctx i (i + 1) Punctuation;
        code ~depth:(depth + 1) ~head:true (i + 1))
      else if Char.equal c ')'
      then (
        add ctx i (i + 1) Punctuation;
        code ~depth:(Int.max 0 (depth - 1)) ~head:false (i + 1))
      else (
        let stop =
          skip ctx i ~f:(fun c -> not (is_space c || String.mem "();\"" c))
        in
        let w = word ctx i stop in
        let category : Category.t option =
          if String.is_prefix w ~prefix:":" || String.is_substring w ~substring:"%{"
          then Some Constant
          else if head
          then Some (if depth <= 1 then Keyword else Property)
          else if String.equal w "true" || String.equal w "false"
          then Some Constant
          else if is_number_word w
          then Some Number
          else None
        in
        Option.iter category ~f:(add ctx i stop);
        code ~depth ~head:false stop))
  in
  match state with
  | Sexp { depth; head = _; mode = Block_comment nesting } -> block depth ~nesting 0
  | Sexp { depth; head = _; mode = Text } -> text depth 0
  | Sexp { depth; head; mode = Code } -> code ~depth ~head 0
  | _ -> code ~depth:0 ~head:false 0
;;

(* JSON (and JSONC line comments). Strings cannot span lines. *)

let json ctx =
  let rec code i =
    if i < ctx.len
    then (
      let c = ctx.text.[i] in
      if is_space c
      then code (i + 1)
      else if Char.equal c '"'
      then (
        (* A key is the string a colon follows. *)
        let saved = ctx.spans in
        let stop = quoted_body ctx (i + 1) ~category:String in
        let stop = Option.value stop ~default:ctx.len in
        if at ctx (skip_spaces ctx stop) ':'
        then (
          ctx.spans <- saved;
          add ctx i stop Property)
        else add ctx i (i + 1) String;
        code stop)
      else if starts ctx i "//"
      then add ctx i ctx.len Comment
      else if is_digit c || Char.equal c '-'
      then (
        let stop =
          skip ctx (i + 1) ~f:(fun c -> is_digit c || String.mem ".eE+-" c)
        in
        add ctx i stop Number;
        code stop)
      else if Char.is_alpha c
      then (
        let stop = skip ctx i ~f:Char.is_alpha in
        (match word ctx i stop with
         | "true" | "false" | "null" -> add ctx i stop Constant
         | _ -> ());
        code stop)
      else if String.mem "{}[]:," c
      then (
        add ctx i (i + 1) Punctuation;
        code (i + 1))
      else code (i + 1))
  in
  code 0;
  State.Normal
;;

(* SDC and Tcl: the first word of a command is the command (Function, or Keyword for
   Tcl's own control words); -flags are options (Property); $variables are Constant. *)

let tcl_keywords =
  String.Set.of_list
    [ "set"; "unset"; "proc"; "if"; "else"; "elseif"; "then"; "foreach"; "for"
    ; "while"; "return"; "break"; "continue"; "switch"; "expr"; "source"; "global"
    ; "upvar"; "uplevel"; "variable"; "namespace"; "package"; "catch"; "error"
    ; "eval"; "incr"; "append"; "lappend"; "puts"; "list"; "dict"; "string"
    ]
;;

let tcl ctx (state : State.t) =
  let variable i =
    if at ctx (i + 1) '{'
    then Option.value_map (find ctx (i + 1) "}") ~default:ctx.len ~f:(( + ) 1)
    else (
      let rec name j =
        let j = skip ctx j ~f:is_ident in
        if starts ctx j "::" then name (j + 2) else j
      in
      let j = name (i + 1) in
      if at ctx j '('
      then Option.value_map (find ctx j ")") ~default:ctx.len ~f:(( + ) 1)
      else j)
  in
  let rec in_string i =
    let rec loop start i =
      if i >= ctx.len
      then (
        add ctx start i String;
        State.Tcl_string)
      else (
        match ctx.text.[i] with
        | '"' ->
          add ctx start (i + 1) String;
          code ~command:false (i + 1)
        | '\\' ->
          add ctx start i String;
          let stop = Int.min ctx.len (i + 2) in
          add ctx i stop Escape;
          loop stop stop
        | '$' when i + 1 < ctx.len && (is_ident ctx.text.[i + 1] || at ctx (i + 1) '{')
          ->
          add ctx start i String;
          let stop = variable i in
          add ctx i stop Constant;
          loop stop stop
        | _ -> loop start (i + 1))
    in
    loop i i
  and code ~command i =
    if i >= ctx.len
    then
      if ctx.len > 0 && Char.equal ctx.text.[ctx.len - 1] '\\'
      then State.Tcl_continued
      else State.Normal
    else (
      let c = ctx.text.[i] in
      if is_space c
      then code ~command (i + 1)
      else if Char.equal c '#' && command
      then (
        add ctx i ctx.len Comment;
        State.Normal)
      else if Char.equal c ';' || Char.equal c '['
      then (
        add ctx i (i + 1) Punctuation;
        code ~command:true (i + 1))
      else if String.mem "]{}" c
      then (
        add ctx i (i + 1) Punctuation;
        code ~command:false (i + 1))
      else if Char.equal c '"'
      then (
        add ctx i (i + 1) String;
        in_string (i + 1))
      else if Char.equal c '$'
      then (
        let stop = Int.max (variable i) (i + 1) in
        add ctx i stop Constant;
        code ~command:false stop)
      else if Char.equal c '\\'
      then (
        let stop = Int.min ctx.len (i + 2) in
        if stop < ctx.len then add ctx i stop Escape;
        code ~command stop)
      else (
        let stop =
          skip ctx i ~f:(fun c -> not (is_space c || String.mem "[]{};\"$\\" c))
        in
        let w = word ctx i stop in
        let category : Category.t option =
          if command
          then Some (if Set.mem tcl_keywords w then Keyword else Function)
          else if String.length w > 1
                  && Char.equal w.[0] '-'
                  && Char.is_alpha w.[1]
          then Some Property
          else if is_number_word w
          then Some Number
          else None
        in
        Option.iter category ~f:(add ctx i stop);
        code ~command:false stop))
  in
  match state with
  | Tcl_string -> in_string 0
  | Tcl_continued -> code ~command:false 0
  | _ -> code ~command:true 0
;;

(* YAML: keys are Property, plain scalars are String (or Number/Constant when they
   read as one), block scalars ([|] and [>]) colour their more-indented lines. *)

let yaml_constants =
  String.Set.of_list
    [ "true"; "false"; "yes"; "no"; "on"; "off"; "null"; "~" ]
;;

let yaml ctx (state : State.t) =
  let indent = skip ctx 0 ~f:(Char.equal ' ') in
  let blank = indent >= ctx.len || skip_spaces ctx indent >= ctx.len in
  (* A plain scalar ends at a comment ([ #]) or the line end. *)
  let scalar_end ?(flow = false) i =
    let rec loop j =
      if j >= ctx.len
      then j
      else if Char.equal ctx.text.[j] '#' && j > 0 && is_space ctx.text.[j - 1]
      then j
      else if flow && String.mem ",]}" ctx.text.[j]
      then j
      else loop (j + 1)
    in
    let j = loop i in
    let rec trim j = if j > i && is_space ctx.text.[j - 1] then trim (j - 1) else j in
    trim j
  in
  let classify start stop =
    let w = word ctx start stop in
    let category : Category.t =
      if Set.mem yaml_constants (String.lowercase w)
      then Constant
      else if is_number_word w || String.is_prefix w ~prefix:"0x"
      then Number
      else String
    in
    add ctx start stop category
  in
  let quoted i =
    if Char.equal ctx.text.[i] '"'
    then (
      add ctx i (i + 1) String;
      Option.value (quoted_body ctx (i + 1) ~category:String) ~default:ctx.len)
    else (
      let stop = Option.value_map (find ctx (i + 1) "'") ~default:ctx.len ~f:(( + ) 1) in
      add ctx i stop String;
      stop)
  in
  let comment i =
    let i = skip_spaces ctx i in
    if at ctx i '#' then add ctx i ctx.len Comment
  in
  let rec flow i =
    if i < ctx.len
    then (
      let c = ctx.text.[i] in
      if is_space c
      then flow (i + 1)
      else if Char.equal c '#'
      then add ctx i ctx.len Comment
      else if String.mem "[]{},:" c
      then (
        add ctx i (i + 1) Punctuation;
        flow (i + 1))
      else if Char.equal c '"' || Char.equal c '\''
      then flow (quoted i)
      else (
        let stop = scalar_end ~flow:true i in
        let stop = Int.max stop (i + 1) in
        (match String.index (word ctx i stop) ':' with
         | Some k when k > 0 ->
           add ctx i (i + k) Property;
           add ctx (i + k) (i + k + 1) Punctuation;
           let v = skip_spaces ctx (i + k + 1) in
           if v < stop then classify v stop
         | _ -> classify i stop);
        flow stop))
  in
  let value ~key_indent i : State.t =
    let i = skip_spaces ctx i in
    if i >= ctx.len
    then Normal
    else (
      let c = ctx.text.[i] in
      if Char.equal c '#'
      then (
        add ctx i ctx.len Comment;
        Normal)
      else if (Char.equal c '|' || Char.equal c '>')
              && (let j = skip ctx (i + 1) ~f:(fun c -> String.mem "+-0123456789" c) in
                  let j = skip_spaces ctx j in
                  j >= ctx.len || at ctx j '#')
      then (
        let j = skip ctx (i + 1) ~f:(fun c -> String.mem "+-0123456789" c) in
        add ctx i j Operator;
        comment j;
        Yaml_block key_indent)
      else if Char.equal c '[' || Char.equal c '{'
      then (
        flow i;
        Normal)
      else (
        let rec decorations i =
          let i = skip_spaces ctx i in
          match char_at ctx i with
          | Some ('&' | '*') ->
            let stop = skip ctx i ~f:(Fn.non is_space) in
            add ctx i stop Constant;
            decorations stop
          | Some '!' ->
            let stop = skip ctx i ~f:(Fn.non is_space) in
            add ctx i stop Type;
            decorations stop
          | _ -> i
        in
        let i = decorations i in
        if i >= ctx.len
        then Normal
        else if Char.equal ctx.text.[i] '"' || Char.equal ctx.text.[i] '\''
        then (
          comment (quoted i);
          Normal)
        else (
          let stop = scalar_end i in
          classify i stop;
          comment stop;
          Normal))
    )
  in
  let normal () : State.t =
    if blank
    then (
      comment 0;
      Normal)
    else if at ctx indent '#'
    then (
      add ctx indent ctx.len Comment;
      Normal)
    else if indent = 0
            && (starts ctx 0 "---" || starts ctx 0 "...")
            && (ctx.len = 3 || is_space ctx.text.[3])
    then (
      add ctx 0 3 Punctuation;
      comment 3;
      Normal)
    else (
      let rec dashes i =
        if at ctx i '-' && (i + 1 >= ctx.len || is_space ctx.text.[i + 1])
        then (
          add ctx i (i + 1) Punctuation;
          dashes (skip_spaces ctx (i + 1)))
        else i
      in
      let i = dashes indent in
      if i >= ctx.len
      then Normal
      else (
        (* Find a mapping key: a quoted scalar or plain text before [: ]. *)
        let key_stop =
          if Char.equal ctx.text.[i] '"' || Char.equal ctx.text.[i] '\''
          then (
            let saved = ctx.spans in
            let stop = quoted i in
            ctx.spans <- saved;
            let colon = skip_spaces ctx stop in
            if at ctx colon ':' then Some (stop, colon) else None)
          else if String.mem "[{&*!|>" ctx.text.[i]
          then None
          else (
            let rec search j =
              if j >= ctx.len
              then None
              else if Char.equal ctx.text.[j] '#' && is_space ctx.text.[j - 1]
              then None
              else if Char.equal ctx.text.[j] ':'
                      && (j + 1 >= ctx.len || is_space ctx.text.[j + 1])
              then (
                let rec trim k =
                  if k > i && is_space ctx.text.[k - 1] then trim (k - 1) else k
                in
                Some (trim j, j))
              else search (j + 1)
            in
            search i)
        in
        match key_stop with
        | Some (stop, colon) ->
          add ctx i stop Property;
          add ctx colon (colon + 1) Punctuation;
          value ~key_indent:indent (colon + 1)
        | None -> value ~key_indent:(Int.max 0 (indent - 1)) i))
  in
  match state with
  | Yaml_block parent when blank -> State.Yaml_block parent
  | Yaml_block parent when indent > parent ->
    add ctx indent ctx.len String;
    State.Yaml_block parent
  | _ -> normal ()
;;

let line (language : Language.t) (state : State.t) text =
  let ctx = { text; len = String.length text; spans = [] } in
  let next =
    match language with
    | Ocaml -> ocaml ctx state
    | Dune -> sexp ctx state
    | Json -> json ctx
    | Verilog -> verilog ctx state
    | Tcl -> tcl ctx state
    | Yaml -> yaml ctx state
  in
  ( List.sort ctx.spans ~compare:(fun (a : Span.t) b -> Int.compare a.start b.start)
  , next )
;;

(* Entry states per logical line, computed on demand and only as far as the deepest
   line requested, so a 1 MiB preview opened at its top only lexes what it shows. *)
module Document = struct
  type t =
    { language : Language.t
    ; lines : string array
    ; states : State.t array
    ; mutable known : int
    ; mutable memo : (int * Span.t list) option
    }

  let create language lines =
    let states = Array.create ~len:(Array.length lines + 1) State.initial in
    { language; lines; states; known = 0; memo = None }
  ;;

  let language t = t.language

  let entry_state t index =
    while t.known < index do
      let _, next = line t.language t.states.(t.known) t.lines.(t.known) in
      t.states.(t.known + 1) <- next;
      t.known <- t.known + 1
    done;
    t.states.(index)
  ;;

  (* Spans of one logical line; consecutive wrapped rows reuse the last result. *)
  let spans t index =
    if index < 0 || index >= Array.length t.lines
    then []
    else (
      match t.memo with
      | Some (cached, spans) when cached = index -> spans
      | _ ->
        let state = entry_state t index in
        let spans, next = line t.language state t.lines.(index) in
        if t.known = index
        then (
          t.states.(index + 1) <- next;
          t.known <- index + 1);
        t.memo <- Some (index, spans);
        spans)
  ;;
end

(* Clip a line's spans to the row that starts at byte [offset] and is [length] bytes
   long, in row-relative offsets. *)
let clip spans ~offset ~length =
  List.filter_map spans ~f:(fun (span : Span.t) ->
    let start = Int.max span.start offset
    and stop = Int.min span.stop (offset + length) in
    if stop > start
    then Some { span with start = start - offset; stop = stop - offset }
    else None)
;;

(* How a preview row paints: search matches over syntax spans over plain text. *)
module Style = struct
  type t =
    | Plain
    | Match
    | Syntax of Category.t
  [@@deriving sexp_of, equal]
end

(* Runs of one style across [text]. [syntax] and [matches] (as [(pos, len)]) are byte
   ranges of [text]; both fall on UTF-8 character boundaries, so every run does too. *)
let segments text ~syntax ~matches =
  let length = String.length text in
  if length = 0 || (List.is_empty syntax && List.is_empty matches)
  then [ Style.Plain, text ]
  else (
    let styles = Array.create ~len:length Style.Plain in
    let paint start stop style =
      for i = Int.max 0 start to Int.min length stop - 1 do
        styles.(i) <- style
      done
    in
    List.iter syntax ~f:(fun (span : Span.t) ->
      paint span.start span.stop (Style.Syntax span.category));
    List.iter matches ~f:(fun (pos, len) -> paint pos (pos + len) Style.Match);
    let rec runs start i acc =
      if i >= length
      then List.rev ((styles.(start), String.sub text ~pos:start ~len:(i - start)) :: acc)
      else if Style.equal styles.(i) styles.(start)
      then runs start (i + 1) acc
      else runs i (i + 1) ((styles.(start), String.sub text ~pos:start ~len:(i - start)) :: acc)
    in
    runs 0 1 [])
;;

(* Testing: each line with its spans bracketed as [<tag|text>]. *)
let annotate language text =
  let lines = String.split_lines text in
  let (_ : State.t) =
    List.fold lines ~init:State.initial ~f:(fun state text ->
      let spans, next = line language state text in
      let buffer = Buffer.create (String.length text * 2) in
      let offset =
        List.fold spans ~init:0 ~f:(fun offset (span : Span.t) ->
          Buffer.add_string buffer (String.sub text ~pos:offset ~len:(span.start - offset));
          Buffer.add_string
            buffer
            (sprintf
               "<%s|%s>"
               (Category.tag span.category)
               (String.sub text ~pos:span.start ~len:(span.stop - span.start)));
          span.stop)
      in
      Buffer.add_string buffer (String.drop_prefix text offset);
      print_endline (Buffer.contents buffer);
      next)
  in
  ()
;;

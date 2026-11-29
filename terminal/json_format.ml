open! Core

(* Lossless re-indentation of compact JSON for artifact previews. Tokens are copied
   byte for byte (strings with their escapes, numbers and literals as spelled, keys in
   their order); only whitespace between tokens changes. The layout is the common
   two-space style ([json.dumps(indent=2)]): one member per line, ["key": value], and
   empty containers kept as [{}] and [[]]. *)

type outcome =
  | Complete
  | Incomplete (* the text ends inside a value, as a preview cut at 1 MiB does *)
[@@deriving sexp_of, equal]

type token =
  | Open of char
  | Close of char
  | Comma
  | Colon
  | Scalar of int * int (* byte range: a string, number or literal *)

let is_space c = Char.equal c ' ' || Char.equal c '\t' || Char.equal c '\n' || Char.equal c '\r'

let is_number s =
  let n = String.length s in
  let i = ref 0 in
  let digits () =
    let start = !i in
    while !i < n && Char.is_digit s.[!i] do
      incr i
    done;
    !i > start
  in
  if !i < n && Char.equal s.[!i] '-' then incr i;
  let ok = digits () in
  let ok =
    ok
    &&
    if !i < n && Char.equal s.[!i] '.'
    then (
      incr i;
      digits ())
    else true
  in
  let ok =
    ok
    &&
    if !i < n && (Char.equal s.[!i] 'e' || Char.equal s.[!i] 'E')
    then (
      incr i;
      if !i < n && (Char.equal s.[!i] '+' || Char.equal s.[!i] '-') then incr i;
      digits ())
    else true
  in
  ok && !i = n
;;

(* A scalar cut off by the end of the text may be any prefix of a valid one. *)
let is_scalar_prefix s =
  List.exists [ "true"; "false"; "null" ] ~f:(fun literal -> String.is_prefix literal ~prefix:s)
  || String.for_all s ~f:(fun c -> Char.is_digit c || String.mem "-+.eE" c)
;;

exception Invalid

(* Tokens and whether the text ended inside a value. Raises [Invalid] for anything
   that is not (a prefix of) one JSON value. *)
let tokenize text =
  let n = String.length text in
  let tokens = Queue.create () in
  (* Container stack and the grammar position within the innermost one. *)
  let stack = Stack.create () in
  let expect = ref `Value in
  let finished = ref false in
  let value_done () =
    if Stack.is_empty stack then (finished := true; expect := `End)
    else expect := `Comma_or_close
  in
  let rec loop i =
    if i >= n
    then i
    else (
      let c = text.[i] in
      if is_space c
      then loop (i + 1)
      else if !finished
      then raise Invalid
      else (
        match c with
        | '{' | '[' ->
          (match !expect with
           | `Value | `Value_or_close -> ()
           | _ -> raise Invalid);
          Stack.push stack c;
          Queue.enqueue tokens (Open c);
          expect := if Char.equal c '{' then `Key_or_close else `Value_or_close;
          loop (i + 1)
        | '}' | ']' ->
          let opener = if Char.equal c '}' then '{' else '[' in
          (match Stack.top stack, !expect with
           | Some top, (`Comma_or_close | `Key_or_close | `Value_or_close)
             when Char.equal top opener -> ()
           | _ -> raise Invalid);
          ignore (Stack.pop_exn stack : char);
          Queue.enqueue tokens (Close c);
          value_done ();
          loop (i + 1)
        | ',' ->
          if not (Poly.equal !expect `Comma_or_close) then raise Invalid;
          Queue.enqueue tokens Comma;
          expect
          := if Option.equal Char.equal (Stack.top stack) (Some '{') then `Key else `Value;
          loop (i + 1)
        | ':' ->
          if not (Poly.equal !expect `Colon) then raise Invalid;
          Queue.enqueue tokens Colon;
          expect := `Value;
          loop (i + 1)
        | '"' ->
          let key =
            match !expect with
            | `Key | `Key_or_close -> true
            | `Value | `Value_or_close -> false
            | _ -> raise Invalid
          in
          let rec close j =
            if j >= n
            then None
            else (
              match text.[j] with
              | '"' -> Some (j + 1)
              | '\\' -> close (j + 2)
              | '\n' -> raise Invalid
              | _ -> close (j + 1))
          in
          (match close (i + 1) with
           | None ->
             Queue.enqueue tokens (Scalar (i, n));
             n
           | Some stop ->
             Queue.enqueue tokens (Scalar (i, stop));
             if key then expect := `Colon else value_done ();
             loop stop)
        | _ ->
          (match !expect with
           | `Value | `Value_or_close -> ()
           | _ -> raise Invalid);
          let rec scan j =
            if j < n && not (is_space text.[j] || String.mem "{}[],:\"" text.[j])
            then scan (j + 1)
            else j
          in
          let stop = scan i in
          let word = String.sub text ~pos:i ~len:(stop - i) in
          let valid =
            is_number word || List.mem [ "true"; "false"; "null" ] word ~equal:String.equal
          in
          if valid
          then (
            Queue.enqueue tokens (Scalar (i, stop));
            value_done ();
            loop stop)
          else if stop = n && is_scalar_prefix word
          then (
            Queue.enqueue tokens (Scalar (i, stop));
            n)
          else raise Invalid))
  in
  let stop = loop 0 in
  let tokens = Queue.to_array tokens in
  if Array.is_empty tokens then raise Invalid;
  let complete = stop >= n && !finished in
  tokens, if complete then Complete else Incomplete
;;

let format text =
  match tokenize text with
  | exception Invalid -> None
  | tokens, outcome ->
    let buffer = Buffer.create (String.length text * 2) in
    let depth = ref 0 in
    let newline () =
      Buffer.add_char buffer '\n';
      Buffer.add_string buffer (String.make (2 * !depth) ' ')
    in
    let count = Array.length tokens in
    Array.iteri tokens ~f:(fun index token ->
      let next = if index + 1 < count then Some tokens.(index + 1) else None in
      match token with
      | Open c ->
        Buffer.add_char buffer c;
        (match next with
         | Some (Close _) -> ()
         | _ ->
           incr depth;
           newline ())
      | Close c ->
        (match if index > 0 then Some tokens.(index - 1) else None with
         | Some (Open _) -> ()
         | _ ->
           decr depth;
           newline ());
        Buffer.add_char buffer c
      | Comma ->
        Buffer.add_char buffer ',';
        newline ()
      | Colon -> Buffer.add_string buffer ": "
      | Scalar (start, stop) -> Buffer.add_substring buffer text ~pos:start ~len:(stop - start));
    (* A cut-off text may end inside a string; add nothing there. *)
    (match outcome with
     | Complete -> Buffer.add_char buffer '\n'
     | Incomplete -> ());
    Some (Buffer.contents buffer, outcome)
;;

(* Reformat only compact text, so files that are already laid out (by any pretty
   printer, including Yojson's, which keeps short lists on one line) display exactly as
   written. Compact means one line holding a container with members, or any line over
   [long] bytes holding at least three of [{], [[], [,] or [:] outside strings — a pretty
   line with one long string value has at most one. *)
let long = 120

let compact text =
  let structural line =
    let in_string = ref false
    and escaped = ref false
    and count = ref 0 in
    String.iter line ~f:(fun c ->
      if !in_string
      then
        if !escaped
        then escaped := false
        else if Char.equal c '\\'
        then escaped := true
        else if Char.equal c '"'
        then in_string := false
        else ()
      else if Char.equal c '"'
      then in_string := true
      else if String.mem "{[,:" c
      then incr count);
    !count
  in
  let lines = String.split_lines text |> List.filter ~f:(fun l -> not (String.is_empty (String.strip l))) in
  match lines with
  | [ line ] -> structural line > 0
  | lines -> List.exists lines ~f:(fun line -> String.length line > long && structural line >= 3)
;;

(* [Some (formatted, outcome)] when [text] is compact JSON (or a cut-off prefix of it). *)
let reformat text = if compact text then format text else None

(* The canonical form, equality, order and hashing (spec §12). They take every
   value: nothing here recurses, and the pending work is a list of what is
   open, so a value of any depth has them. *)

(* What is still to be written: the rest of a container and its closer. *)
type work =
  | Value of Value.t
  | Items of Value.t list * string
  | Fields of (string * Value.t) list

let by_key (a, _) (b, _) = String.compare a b

let rec go o = function
  | [] -> ()
  | Value v :: rest -> (
      Output.sync o;
      match v with
      | Number n -> Output.text o n; go o rest
      | String s -> Output.quoted o s; go o rest
      | Bytes s -> Output.bytes o s; go o rest
      | Array (xs, _) -> Output.char o '['; items o xs "]" rest
      | Record (fs, _) -> Output.char o '{'; fields o (List.stable_sort by_key fs) rest
      | Variant (t, args, _) -> (
          Output.text o t;
          match args with
          | [] -> go o rest
          | [ (Record _ as r) ] -> go o (Value r :: rest)
          | args -> Output.char o '('; items o args ")" rest))
  | Items (xs, closer) :: rest ->
      if xs <> [] then Output.char o ',';
      items o xs closer rest
  | Fields fs :: rest ->
      if fs <> [] then Output.char o ',';
      fields o fs rest

and items o xs closer rest =
  match xs with
  | [] -> Output.text o closer; go o rest
  | x :: xs -> go o (Value x :: Items (xs, closer) :: rest)

and fields o fs rest =
  match fs with
  | [] -> Output.char o '}'; go o rest
  | (k, x) :: fs ->
      Output.key o k;
      Output.char o ':';
      go o (Value x :: Fields fs :: rest)

(* Writes the canonical form into a sink, in pieces. *)
let write sink v =
  let o = Output.make (Some sink) in
  go o [ Value v ];
  ignore (Output.finish o)

let canonical v =
  let o = Output.make None in
  go o [ Value v ];
  Output.finish o

(* The SHA-256 digest, in hex, of the canonical forms joined by commas. *)
let hash_all (vs : Value.t list) =
  let digest = ref (Digestif.SHA256.init ()) in
  let o = Output.make (Some (Function (fun s -> digest := Digestif.SHA256.feed_string !digest s))) in
  List.iteri
    (fun i v ->
      if i > 0 then Output.char o ',';
      go o [ Value v ])
    vs;
  ignore (Output.finish o);
  Digestif.SHA256.(to_hex (get !digest))

let hash v = hash_all [ v ]

(* The order of the canonical forms' bytes: -1, 0 or 1. *)
let compare a b = if a == b then 0 else Int.compare (String.compare (canonical a) (canonical b)) 0

let equals a b = a == b || (Value.length a = Value.length b && String.equal (canonical a) (canonical b))

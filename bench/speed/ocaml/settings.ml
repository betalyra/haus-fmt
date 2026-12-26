(* The settings, from the environment (HAUS_BENCH_*, ../../README.md): the
   other languages' names. The benchmark is run in its own directory. *)

open Haus

exception Stopped of string

(* What stops the benchmark: a wrong setting, a missing file, a check that failed. *)
let fail fmt = Printf.ksprintf (fun message -> raise (Stopped message)) fmt

(* An error of haus says what was being read or written. *)
let about what f =
  try f () with
  | Error.Haus_error e -> fail "%s: %s" what (Error.to_string e)
  | Decode.Failed e -> fail "%s: %s at %s: %s" what e.code e.path e.message

let read path = try In_channel.with_open_bin path In_channel.input_all with Sys_error e -> fail "%s" e
let read_value path = about path (fun () -> Parser.parse (read path))

let field (v : Value.t) key = match v with Record (fields, _) -> List.assoc_opt key fields | _ -> None

let text path key v =
  match field v key with Some (String s) -> s | _ -> fail "%s: no string %s" path key

let items path key v =
  match field v key with Some (Array (xs, _)) -> xs | _ -> fail "%s: no array %s" path key

(* Not measured: public GitHub events with user names in them (personal data). *)
let excluded = "gh-archive"

type t = {
  out : string;
  sources : string list;
  time_ms : int;
  warmup_ms : int;
  quick : bool;
  tasks : string list option;  (** only these tasks, by id; no results are written *)
  tag : string option;  (** results as speed-ocaml.<tag>.json: for comparing two builds *)
}

(* The names of the corpus sources in the manifest, in its order. *)
let manifest_sources () =
  let path = "../../sources.haus" in
  List.map (text path "name") (items path "corpus" (read_value path))

let from_env () =
  let env name = Option.map (String.split_on_char ',') (Sys.getenv_opt name) in
  let milliseconds name default =
    match Sys.getenv_opt name with
    | None -> default
    | Some s -> (
      match int_of_string_opt s with Some n when n > 0 -> n | _ -> fail "%s: not a number of milliseconds: %s" name s)
  in
  let all = manifest_sources () in
  let sources = Option.value (env "HAUS_BENCH_SOURCES") ~default:(List.filter (( <> ) excluded) all) in
  List.iter
    (fun name ->
      if name = excluded then fail "%s is not measured: personal data" name;
      if not (List.mem name all) then fail "no corpus source %s in sources.haus" name)
    sources;
  let quick = match Sys.getenv_opt "HAUS_BENCH_QUICK" with None | Some ("" | "0") -> false | Some _ -> true in
  {
    out = Option.value (Sys.getenv_opt "HAUS_BENCH_OUT") ~default:"../../.out";
    sources;
    time_ms = milliseconds "HAUS_BENCH_TIME_MS" (if quick then 300 else 3000);
    warmup_ms = milliseconds "HAUS_BENCH_WARMUP_MS" (if quick then 100 else 1000);
    quick;
    tasks = env "HAUS_BENCH_TASKS";
    tag = Sys.getenv_opt "HAUS_BENCH_TAG";
  }

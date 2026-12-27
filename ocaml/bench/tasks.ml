(* The tasks, in the other languages' order, and how they are timed. *)

open Haus

type t = {
  id : string;
  group : string;  (** parse, typed or write *)
  input : string;  (** corpus or per doc *)
  format : string;  (** json or haus *)
  impl : string;  (** the library calls, as the report shows them *)
  bytes : int;  (** read or written by one run *)
  run : unit -> int;  (** gives a size, which goes into the checksum *)
}

let sum f = List.fold_left (fun n x -> n + f x) 0
let sum2 f = List.fold_left2 (fun n x y -> n + f x y) 0

let all (c : Corpus.t) =
  let json_bytes = sum (fun (d : Corpus.document) -> String.length d.json) c.documents in
  let haus_bytes = sum (fun (d : Corpus.document) -> String.length d.haus) c.documents in
  let all_json = String.length c.all_json and all_haus = String.length c.all_haus in
  let decode def value = match Corpus.decode def value with Decoded.Any _ -> 1 | _ -> 2 in
  let write_docs write () = sum (fun v -> String.length (write v)) c.values in
  let write_typed () = sum2 (fun def d -> String.length (Corpus.typed_write def d)) c.defs c.decoded in
  let task id group input format impl bytes run = { id; group; input; format; impl; bytes; run } in
  let reads = "Yojson.Safe.from_string" and writes = "Yojson.Safe.to_string" in
  [
    task "parse-corpus-json" "parse" "corpus" "json" reads all_json (fun () ->
        match Yojson.Safe.from_string c.all_json with `List xs -> List.length xs | _ -> 0);
    task "parse-corpus-haus" "parse" "corpus" "haus" "Parser.parse_all" all_haus (fun () ->
        List.length (Parser.parse_all c.all_haus));
    task "parse-doc-json" "parse" "per doc" "json" reads json_bytes (fun () ->
        sum (fun (d : Corpus.document) -> if Yojson.Safe.from_string d.json = `Null then 0 else 1) c.documents);
    task "parse-doc-haus" "parse" "per doc" "haus" "Parser.parse" haus_bytes (fun () ->
        sum (fun (d : Corpus.document) -> match Parser.parse d.haus with Array _ -> 0 | _ -> 1) c.documents);
    task "typed-corpus-haus" "typed" "corpus" "haus" "Parser.parse_all + Decode.decode_value" all_haus (fun () ->
        sum2 decode c.defs (Parser.parse_all c.all_haus));
    task "typed-doc-haus" "typed" "per doc" "haus" "Parser.parse + Decode.decode_value" haus_bytes (fun () ->
        sum2 (fun def (d : Corpus.document) -> decode def (Parser.parse d.haus)) c.defs c.documents);
    task "write-corpus-json" "write" "corpus" "json" writes all_json (fun () ->
        String.length (Yojson.Safe.to_string c.json_all));
    task "write-corpus-haus" "write" "corpus" "haus" "Layout.write_all minimised (stream)" all_haus (fun () ->
        String.length (Corpus.write_stream c.values));
    task "write-doc-json" "write" "per doc" "json" writes json_bytes (fun () ->
        sum (fun j -> String.length (Yojson.Safe.to_string j)) c.json_values);
    task "write-doc-haus-minimised" "write" "per doc" "haus" "Layout.write minimised" haus_bytes
      (write_docs Corpus.minimised);
    task "write-doc-haus-compact" "write" "per doc" "haus" "Layout.write compact" (write_docs Corpus.compact ())
      (write_docs Corpus.compact);
    task "write-doc-haus-typed" "write" "per doc" "haus" "Decode.encode + Layout.write minimised (typed)" (write_typed ())
      write_typed;
  ]

type row = { task : t; docs : int; mean_ms : float; p75_ms : float; p99_ms : float; samples : int }

let mb_s r = float_of_int r.task.bytes /. 1000. /. r.mean_ms
let us_per_doc r = r.mean_ms *. 1000. /. float_of_int r.docs

(* The [q] quantile of sorted values, interpolated between the nearest ranks. *)
let quantile sorted q =
  let at = q *. float_of_int (Array.length sorted - 1) in
  let low = sorted.(int_of_float at) and high = sorted.(int_of_float (Float.ceil at)) in
  low +. ((high -. low) *. (at -. Float.floor at))

let now_ms () = Unix.gettimeofday () *. 1000.

(* The time of [n] runs, in milliseconds. *)
let time task n =
  let start = now_ms () in
  for _ = 1 to n do
    ignore (Sys.opaque_identity (task.run ()))
  done;
  now_ms () -. start

(* Times a task: a full collection, warm-up for [warmup_ms], then samples of
   equal batches that together take about [time_ms]. The mean is the total
   time over the total runs; p75 and p99 are over the samples, each the mean
   of its batch. *)
let measure (s : Settings.t) docs task =
  Gc.compact ();
  let start = now_ms () in
  let rec warm_up runs =
    ignore (time task 1);
    let elapsed = now_ms () -. start in
    if elapsed < float_of_int s.warmup_ms then warm_up (runs + 1) else elapsed /. float_of_int runs
  in
  let per_run = warm_up 1 in
  let samples = if s.quick then 10 else 30 in
  let batch = max 1 (Float.to_int (Float.round (float_of_int s.time_ms /. float_of_int samples /. per_run))) in
  let means = Array.init samples (fun _ -> time task batch /. float_of_int batch) in
  let mean_ms = Array.fold_left ( +. ) 0. means /. float_of_int samples in
  Array.sort Float.compare means;
  { task; docs; mean_ms; p75_ms = quantile means 0.75; p99_ms = quantile means 0.99; samples }

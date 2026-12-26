(* Speed of the haus OCaml implementation against Yojson, on the corpus `bench
   convert` exported (bench/.out/<source>/corpus), the same documents every
   other language reads. The tasks, the checks before the timing and the
   settings are those of the other languages (bench/README.md, "Speed
   (OCaml)"). Results: bench/.out/<source>/speed-ocaml.json. *)

open Settings

(* The machine, from bench/speed/machine.sh, as the results record it. *)
let machine () : Yojson.Safe.t =
  let lines = In_channel.input_all (Unix.open_process_in "sh ./machine.sh") |> String.trim |> String.split_on_char '\n' in
  match lines with
  | [ cpu; cores; memory_gb; os ] ->
    `Assoc
      [
        ("cpu", `String cpu);
        ("cores", `Int (int_of_string cores));
        ("memory_gb", `Int (int_of_string memory_gb));
        ("os", `String os);
        ("runtime", `String (Printf.sprintf "ocaml %s (ocamlopt)" Sys.ocaml_version));
        ("gc", `Bool true);
      ]
  | _ -> fail "machine.sh: %s" (String.concat " | " lines)

(* A row, in the shape every language writes (`SpeedRow` in bench/size/src/results.ts). *)
let row_json (r : Tasks.row) : Yojson.Safe.t =
  let t = r.task in
  `Assoc
    [
      ("group", `String t.group);
      ("input", `String t.input);
      ("format", `String t.format);
      ("impl", `String t.impl);
      ("bytes", `Int t.bytes);
      ("docs", `Int r.docs);
      ("hz", `Float (1000. /. r.mean_ms));
      ("mean_ms", `Float r.mean_ms);
      ("p75_ms", `Float r.p75_ms);
      ("p99_ms", `Float r.p99_ms);
      ("samples", `Int r.samples);
      ("mb_s", `Float (Tasks.mb_s r));
      ("us_per_doc", `Float (Tasks.us_per_doc r));
    ]

let bench s machine source =
  let corpus = Corpus.load s source in
  let tasks = Tasks.all corpus in
  (* Each task once, untimed: the same sum in every run of the benchmark. *)
  let checksum = Tasks.sum (fun (t : Tasks.t) -> t.run ()) tasks in
  let chosen =
    match s.tasks with None -> tasks | Some ids -> List.filter (fun (t : Tasks.t) -> List.mem t.id ids) tasks
  in
  if chosen = [] then fail "no task of these: the ids are %s" (String.concat ", " (List.map (fun (t : Tasks.t) -> t.id) tasks));
  Printf.printf "\n%s: OCaml %s%s\n%!" source Sys.ocaml_version (if s.quick then " (quick)" else "");
  let measured t =
    let r = Tasks.measure s (List.length corpus.documents) t in
    let name = String.concat " | " [ t.group; t.input; t.impl ] in
    Printf.printf "%-68s %8.1f MB/s %9.2f µs/doc  p99 %.3f ms\n%!" name (Tasks.mb_s r) (Tasks.us_per_doc r) r.p99_ms;
    r
  in
  let rows = List.map measured chosen in
  if s.tasks <> None then Printf.printf "%s: only some tasks (HAUS_BENCH_TASKS): no results written\n" source
  else begin
    let name = match s.tag with None -> "speed-ocaml.json" | Some tag -> Printf.sprintf "speed-ocaml.%s.json" tag in
    let path = Filename.concat (Filename.concat s.out source) name in
    let results : Yojson.Safe.t =
      `Assoc
        [
          ("lang", `String "ocaml");
          ("harness", `String "own timer (Unix.gettimeofday): warm-up, then equal batches");
          ("machine", machine);
          ("options", `Assoc [ ("time_ms", `Int s.time_ms); ("warmup_ms", `Int s.warmup_ms); ("quick", `Bool s.quick) ]);
          ("documents", `List (List.map (fun (d : Corpus.document) -> `String d.id) corpus.documents));
          ("jsonNotStable", `Int corpus.json_not_stable);
          ("rows", `List (List.map row_json rows));
          ("checksum", `Int checksum);
        ]
    in
    Out_channel.with_open_bin path (fun ch -> Yojson.Safe.pretty_to_channel ch results);
    Printf.printf "Yojson wrote %d documents back as another document; wrote %s\n%!" corpus.json_not_stable path
  end

let () =
  try
    let settings = Settings.from_env () in
    let machine = machine () in
    List.iter (bench settings machine) settings.sources
  with Settings.Stopped message ->
    prerr_endline ("error: " ^ message);
    exit 1

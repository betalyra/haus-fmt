(* Unit tests for what the conformance suites don't cover: values built in
   code, limits, depth, sinks, secrets, the stream reader, hashing, options. *)

open Haus

let failures = ref 0
let passed = ref 0

let ok name cond =
  if cond then incr passed
  else begin
    incr failures;
    Printf.printf "FAIL %s\n%!" name
  end

let code f = match f () with _ -> "ok" | exception Error.Haus_error e -> e.code
let place f = match f () with _ -> None | exception Error.Haus_error e -> Some e.place

let num text = Value.number text
let n = num "1"
let n_tree = Decode.Int "1"

let () =
  (* constructors (spec §11 "Values built in code") *)
  ok "number normalizes 1E+05" ((match num "1E+05" with Value.Number s -> s | _ -> "") = "1e5");
  ok "number normalizes -0x0" ((match num "-0x0" with Value.Number s -> s | _ -> "") = "-0");
  ok "number 0b101" ((match num "0b1_01" with Value.Number s -> s | _ -> "") = "5");
  ok "number 01 rejected" (code (fun () -> num "01") = "invalid-number");
  ok "number NaN rejected" (code (fun () -> num "NaN") = "invalid-number");
  ok "number empty rejected" (code (fun () -> num "") = "invalid-number");
  ok "number with space rejected" (code (fun () -> num " 1") = "invalid-number");
  ok "number huge exponent refused" (code (fun () -> num "3E70955681357760880162") = "exponent-too-large");
  ok "number 1e6144 built" (code (fun () -> num "1e6144") = "ok");
  ok "number 1001 digits refused" (code (fun () -> num (String.make 1001 '7')) = "number-too-long");
  ok "number 1000 digits built" (code (fun () -> num (String.make 1000 '7')) = "ok");
  ok "number: a hex literal whose decimal form has 1000 digits is built"
    (code (fun () -> num ("0x" ^ String.make 829 'f')) = "ok");
  ok "number: hex past the limit refused" (code (fun () -> num ("0x" ^ String.make 900 'f')) = "number-too-long");
  ok "number: hex with 100,000 leading zeros is 1" ((match num ("0x" ^ String.make 100_000 '0' ^ "1") with Value.Number s -> s | _ -> "") = "1");
  (* spec §7, "Work": a long hex literal is counted before it is converted *)
  let timed f = let t0 = Unix.gettimeofday () in let r = f () in (r, Unix.gettimeofday () -. t0) in
  let c, t = timed (fun () -> code (fun () -> num ("0x" ^ String.make 200_000 'f'))) in
  ok "number: 0x and 200,000 f refused at once" (c = "number-too-long" && t < 0.5);
  let c, t = timed (fun () -> code (fun () -> Parser.parse ("0x" ^ String.make 200_000 'f'))) in
  ok "parse: 0x and 200,000 f is number-too-long at once" (c = "number-too-long" && t < 0.5);
  let c, t = timed (fun () -> code (fun () -> Parser.parse ("[" ^ String.concat "," (List.init 2000 (fun _ -> "0x" ^ String.make 829 'f')) ^ "]"))) in
  ok "parse: 2000 hex literals of 829 digits" (c = "ok" && t < 5.);
  let all_f = "164234964807013028240249441062194481953144051752131477468311245646927324254404654772745904\
     991605240992921002852135344761002405681372336240870169765953973393094296632765013362813020\
     432606625105383474587438786740548166732265307106883232362781112099779703125409164605006026\
     534576320722199331277510996380688506951414287508848272078297365385569618566122144141954400\
     755826896743108898288587874761216724554699771858107112562234232948645902318315401631619183\
     911286592604964139905911776715064657973419327991091490555226633581310625704030770858688577\
     686208120337410217424770322420297186704445945167884103430816997616560035488653171055424185\
     809713956922054293830378903440588851880145740571301935777430587586878950249156453176414254\
     731831060300029768390406158020882745188672430615119994225045597252611017846707424211105293\
     945013943871139451848545539069888856779961794922368444726560389164764991761007570217245649\
     524005137037477216664129769956010017114026614917086286635032197456350937956758343625740535\
     554113535" in
  let pattern = "729933176920057893793255881600301358393097004232344212949639360910058300727863043469383459\
     615511498875786452141159108607816703330874448061838780207756749240230511011394432946342379\
     306715707347911403254180333568730171668842048585016972687617241531717897276710719587919909\
     368144237052558562861593069426005755241191662465253440385616548949130488562647274756341897\
     311902077929205403254352726179628423542699042510796463510670352682203809232095651700831154\
     580061109201428986376021382030910771081414046109803876035259391149340091408590585386225994\
     548753593044152066120854238940381566797218652123138854102951557254134955402384194366605405\
     158268236764954757152962520988359852627773187589201313471583035796291126882100540629213811\
     151512259725550898987938501957133333537380186490242202797780605677620210395315836230906617\
     167971559017808263543156290244003958525119675901714148049929778300672362542655071933822781\
     036723734733670678093769212495536783016870027201334635176603957465470365240010489060016168\
     409788" in
  let pow16_828 = "102646853004383142650155900663871551220715032345082173417694528529329577659002909232966190\
     619753275620575626782584590475626503550857710150543856103721233370683935395478133351758137\
     770379140690864671617149241712842604207665816941802020226738195062362314453380727878128766\
     584110200451374582048444372737930316844633929693030170048935853365981011603826340088721500\
     472391810464443061430367421725760452846687357411316945351396395592903688948947126019761989\
     944554120378102587441194860446915411233387079994432181597016645988319141065019231786680361\
     053880075210881385890481451512685741690278715729927564644260623510350022180408231909640116\
     131071223076283933643986814650368032425091087857063709860894117241799343905722783235258909\
     207394412687518605244003848763051715742920269134449996390653498282881886154192140131940808\
     715633714919462157405340961918680535487476121826480277954100243227978119850629731385778530\
     952503210648423260415081106222506260696266634323178929146895123410219336222973964766087834\
     72132096" in
  (* hex and binary literals converted to decimal 32 bits at a time (spec §7,
     "Work"): the values above are Python's int(s, 16); every length is
     checked against a slow reference, one digit at a time in base 10 *)
  let hex = Number.to_decimal 16 and bin = Number.to_decimal 2 in
  ok "hex: 829 f" (hex (String.make 829 'f') = all_f);
  ok "hex: 829 F (upper case)" (hex (String.make 829 'F') = all_f);
  let pat = String.sub (String.concat "" (List.init 52 (fun _ -> "0123456789abcdef"))) 0 829 in
  ok "hex: 829 digits 0123456789abcdef…" (hex pat = pattern);
  ok "hex: the same in upper case" (hex (String.uppercase_ascii pat) = pattern);
  ok "hex: 1 and 828 zeros is 16^828" (hex ("1" ^ String.make 828 '0') = pow16_828);
  ok "hex: leading zeros" (hex ("000" ^ String.make 829 'f') = all_f);
  ok "bin: 1 and 99 zeros is 2^99" (bin ("1" ^ String.make 99 '0') = "633825300114114700748351602688");
  ok "hex: 0, 00000000 and 000000000 are 0" (hex "0" = "0" && hex "00000000" = "0" && hex "000000000" = "0");
  ok "hex: ffffffff and 100000000" (hex "ffffffff" = "4294967295" && hex "100000000" = "4294967296");
  let reference base digits =
    let d = Array.make ((2 * String.length digits) + 2) 0 in
    (* little-endian decimal digits; n in use *)
    let n = ref 1 in
    String.iter
      (fun c ->
        let v = int_of_string ("0x" ^ String.make 1 c) in
        let carry = ref v in
        for i = 0 to !n - 1 do
          let x = (d.(i) * base) + !carry in
          d.(i) <- x mod 10;
          carry := x / 10
        done;
        while !carry > 0 do
          d.(!n) <- !carry mod 10;
          carry := !carry / 10;
          incr n
        done)
      digits;
    String.init !n (fun i -> Char.chr (48 + d.(!n - 1 - i)))
  in
  let seed = ref 12345 in
  let random_digit base =
    seed := ((!seed * 1103515245) + 12345) land 0x3fffffff;
    "0123456789abcdefABCDEF".[(!seed lsr 8) mod (if base = 16 then 22 else 2)]
  in
  let bad = ref [] in
  for len = 1 to 832 do
    let s = String.init len (fun _ -> random_digit 16) in
    let f = String.make len 'f' in
    if hex s <> reference 16 s || hex f <> reference 16 f then bad := len :: !bad
  done;
  List.iter
    (fun len ->
      let s = String.init len (fun _ -> random_digit 2) in
      if bin s <> reference 2 s || bin (String.make len '1') <> reference 2 (String.make len '1') then bad := -len :: !bad)
    (List.init 300 (fun i -> i + 1) @ List.init 30 (fun i -> 3300 + i));
  ok "hex of 1..832 digits, binary of 1..300 and 3300..3329 digits match the reference"
    (!bad = [] || (List.iter (Printf.printf "  length %d\n") !bad; false));
  (* spec §7: duplicate keys found with a sorted set, whatever the keys *)
  let keys = List.init 200_000 (fun i -> Printf.sprintf "k%07d" i) in
  let c, t = timed (fun () -> code (fun () -> Parser.parse ("{" ^ String.concat "," (List.map (fun k -> k ^ ":1") keys) ^ "}"))) in
  ok "parse: a record of 200,000 keys" (c = "ok" && t < 5.);
  let c, t = timed (fun () -> code (fun () -> Value.record (List.map (fun k -> (k, n)) keys))) in
  ok "constructor: a record of 200,000 keys" (c = "ok" && t < 5.);
  (* the text limit of values built in code (spec §7.2): the canonical form and
     two more characters *)
  let mi16 = 16 * 1024 * 1024 in
  ok "a string whose length is the text limit" (code (fun () -> Value.string (String.make (mi16 - 4) 'a')) = "ok");
  ok "a string one longer refused" (code (fun () -> Value.string (String.make (mi16 - 3) 'a')) = "text-too-long");
  ok "bytes over the text limit refused" (code (fun () -> Value.bytes (String.make (mi16 / 2) 'a')) = "text-too-long");
  let at n = Limits.make ~max_text_length:n () in
  ok "each constructor takes limits"
    (code (fun () -> Value.array ~limits:(at 7) [ n; n ]) = "ok"
    && code (fun () -> Value.array ~limits:(at 6) [ n; n ]) = "text-too-long"
    && code (fun () -> Value.variant ~limits:(at 6) "None" []) = "ok"
    && code (fun () -> Value.variant ~limits:(at 5) "None" []) = "text-too-long"
    && code (fun () -> Value.number ~limits:(at 3) "1") = "ok"
    && code (fun () -> Value.number ~limits:(at 2) "1") = "text-too-long"
    && code (fun () -> Value.number ~limits:(Limits.make ~max_number_length:1001 ()) (String.make 1001 '7')) = "ok");
  ok "the recorded length is that of the canonical form"
    (List.for_all
       (fun text ->
         let v = Parser.parse text in
         Value.length v = Utf8.length (Canonical.canonical v))
       [ "[]"; "{}"; "[1,[2,3]]"; "{ b: 1, a: [] }"; "A"; "A(1, 2)"; "A { x: 1 }"; "A({})"; "A([])"; "x\"0aff\"";
         "\"\\u{1B}\\u{7F}\\u{85}\\u{202E}\\u{2028}é😀\\n\\t\\r\\\"\\\\\\u{0}\""; "{ \"a b\": 1, \"\\u{2028}\": \"x\" }" ]);
  let rec ring = n :: n :: ring in
  ok "a list without an end is refused"
    (code (fun () -> Value.array ring) = "text-too-long" && code (fun () -> Value.variant "T" ring) = "text-too-long");
  ok "depth of T { a: 1 } is 1, of T({ a: [] }) 2"
    (Value.depth (Value.variant "T" [ Value.record [ ("a", n) ] ]) = 1
    && Value.depth (Value.variant "T" [ Value.record [ ("a", Value.array []) ] ]) = 2
    && Value.depth (Value.variant "T" []) = 0
    && Value.depth (Value.variant "T" [ n; n ]) = 1);
  ok "tag lower rejected" (code (fun () -> Value.variant "lower" []) = "invalid-tag");
  ok "tag A-B rejected" (code (fun () -> Value.variant "A-B" []) = "invalid-tag");
  ok "tag with a lone surrogate's bytes is invalid-tag" (code (fun () -> Value.variant "\xed\xa0\x80" []) = "invalid-tag");
  ok "tag A + lone surrogate is invalid-tag" (code (fun () -> Value.variant "A\xed\xa0\x80" []) = "invalid-tag");
  ok "tag of invalid UTF-8 is invalid-tag" (code (fun () -> Value.variant "\xff" []) = "invalid-tag");
  ok "string bad utf8" (code (fun () -> Value.string "\xff") = "cannot-encode");
  ok "key twice" (code (fun () -> Value.record [ ("a", n); ("a", n) ]) = "duplicate-key");
  ok "key bad utf8" (code (fun () -> Value.record [ ("\xc0", n) ]) = "cannot-encode");

  (* writers write every value (spec §11): one parsed with larger limits too *)
  let large = Limits.make ~max_number_length:3000 ~max_exponent:100_000 () in
  let big = Parser.parse ~limits:large (String.make 1001 '7') in
  ok "1001 digits: canonical and compact"
    (Canonical.canonical big = String.make 1001 '7' && Layout.write Layout.Compact big = String.make 1001 '7');
  ok "1e9999 written" (Layout.write Layout.Compact (Parser.parse ~limits:large "1e9999") = "1e9999");
  (* the depth of values built in code *)
  let rec nest k v = if k = 0 then v else nest (k - 1) (Value.array [ v ]) in
  ok "depth 256 built and written" (code (fun () -> Layout.write Layout.Pretty (nest 256 n)) = "ok");
  ok "depth 257 refused" (code (fun () -> nest 257 n) = "nesting-too-deep");
  let rec nest_payload k v = if k = 0 then v else nest_payload (k - 1) (Value.variant "S" [ Value.record [ ("a", v) ] ]) in
  ok "record payloads: one level each (256)" (code (fun () -> nest_payload 256 n) = "ok");
  ok "record payloads: 257 refused" (code (fun () -> nest_payload 257 n) = "nesting-too-deep");
  ok "empty array is a level" (code (fun () -> nest 256 (Value.array [])) = "nesting-too-deep");

  (* a value whose arrays share each other is measured as it is written *)
  let rec dag k v = if k = 0 then v else dag (k - 1) (Value.array [ v; v ]) in
  let c, t = timed (fun () -> code (fun () -> dag 40 n)) in
  ok "DAG: the first array over the text limit is refused where it is built" (c = "text-too-long" && t < 0.1);
  ok "DAG: 2^22 leaves built" (code (fun () -> dag 22 n) = "ok" && Value.length (dag 22 n) = (1 lsl 24) - 3);
  let d = dag 20 n in
  let written = ref 0 and largest = ref 0 in
  let sink = Output.Function (fun s -> written := !written + String.length s; largest := max !largest (String.length s)) in
  Canonical.write sink d;
  ok "DAG: written in small pieces" (!written = Value.length d && !largest < 64 * 1024);

  (* the text limit of formatted text (spec §11, "Sizes"), and sinks *)
  let small = Limits.make ~max_text_length:20 () in
  let stream = Layout.options ~stream:true () in
  ok "pretty over the limit is at $" (place (fun () -> Layout.write ~limits:small Layout.Pretty (Value.array [ nest 3 n ])) = Some (Error.Path "$"));
  ok "compact from a value has no limit" (code (fun () -> Layout.write ~limits:small Layout.Compact (Value.string (String.make 100 'a'))) = "ok");
  ok "the formatter has one in every layout"
    (List.for_all (fun style -> code (fun () -> Layout.format ~limits:small style "[[1], [2], [3]]") = "text-too-long") [ Layout.Pretty ]
    && code (fun () -> Layout.format ~limits:(Limits.make ~max_text_length:5 ()) Layout.Compact "[1,2]") = "text-too-long"
    && code (fun () -> Layout.format ~limits:(Limits.make ~max_text_length:7 ()) Layout.Compact "[1,2]") = "ok");
  let got = Buffer.create 16 in
  let long_item = Value.string (String.make 30 'a') in
  ok "over the limit in a stream: at $[1], the item before is written"
    (place (fun () -> Layout.write_all_to (Buffer got) ~limits:small ~options:stream Layout.Pretty [ n; long_item ]) = Some (Error.Path "$[1]")
    && Buffer.contents got = "1,");
  let deep_value = Parser.parse ~limits:(Limits.make ~max_depth:100_000 ()) (String.make 100_000 '[' ^ String.make 100_000 ']') in
  let c, t = timed (fun () -> code (fun () -> Layout.write Layout.Pretty deep_value)) in
  ok "pretty: 100,000 levels are refused before they are indented" (c = "text-too-long" && t < 5.);
  let everything = Parser.parse_all "{ a: \"\"\"\n  x \"y\\\"\"\" \\t\n\n  é\u{1F600}\n  \"\"\", b: [1, x\"00ff\"], \"c d\": T(1, U { v: {} }) }, 2, A, \"\\u{2028}\"" in
  List.iter
    (fun style ->
      let whole = Layout.write_all ~options:stream style everything in
      let pieces = Buffer.create 16 in
      Layout.write_all_to (Function (Buffer.add_string pieces)) ~options:stream style everything;
      ok "a sink gets the same text, which reads back"
        (Buffer.contents pieces = whole && List.for_all2 Canonical.equals everything (Parser.parse_all whole)))
    [ Layout.Pretty; Layout.Compact; Layout.Minimised ];
  let huge = Value.string (String.concat "" (List.init 100_000 (fun i -> if i mod 7 = 0 then "\n \xe2\x80\xa8\"\"\"" else "aé\xf0\x9f\x98\x80 "))) in
  List.iter
    (fun style ->
      let text = Layout.write style huge in
      ok "a long string written in pieces reads back" (Canonical.equals huge (Parser.parse text)))
    [ Layout.Pretty; Layout.Compact ];
  let path = Filename.temp_file "haus-ocaml" ".haus" in
  Out_channel.with_open_bin path (fun oc -> Canonical.write (Channel oc) huge);
  ok "a channel gets the canonical form" (In_channel.with_open_bin path In_channel.input_all = Canonical.canonical huge);
  Sys.remove path;

  (* what the printer shows of a decoded tree: no secret, at any place *)
  let secret x = Decode.Secret { reveal = (fun () -> x) } in
  let shown = Decoded.to_string (Decode.Case ("Some", [ Decode.Rec [ ("k", secret (Decode.Str "sk-1")); ("n", Decode.Int "1") ] ], true)) in
  ok "a printed tree hides a secret inside" (shown = "Some { k: <redacted>, n: 1 }");
  ok "a printed tree: text that isn't UTF-8" (Decoded.to_string (Decode.Str "a\xff") = "\"a\xEF\xBF\xBD\"");
  let rec forever = Decode.Arr [ forever ] in
  let rec endless = Decode.Int "1" :: endless in
  ok "printing ends for a tree that holds itself"
    (String.ends_with ~suffix:"…" (Decoded.to_string forever) && String.ends_with ~suffix:"…" (Decoded.to_string (Decode.Arr endless)));
  let any = Option.get (Schema.find (Schema.check_text "type T = Any") "T") in
  let encode_error ?(reveal_secrets = true) ?(d = any) x =
    match Decode.encode ~reveal_secrets d x with _ -> ("ok", "", "") | exception Decode.Failed e -> (e.code, e.path, e.message)
  in
  let code_and_path (c, p, _) = (c, p) in
  ok "encoding ends for a tree that holds itself"
    (code_and_path (encode_error forever) = ("nesting-too-deep", "$") && code_and_path (encode_error (Decode.Arr endless)) = ("text-too-long", "$"));
  let rec always = Decode.Secret { reveal = (fun () -> always) } in
  ok "encoding ends for a secret that holds itself" (code_and_path (encode_error always) = ("nesting-too-deep", "$"));
  let in_secret x =
    let c, p, m = encode_error (Decode.Rec [ ("k", secret x) ]) in
    c = "invalid-secret" && p = "$.k" && not (List.exists (fun part -> part = "sk-123") (String.split_on_char ' ' m))
  in
  ok "a wrong number, tag or text in a revealed secret is invalid-secret, never shown"
    (in_secret (Decode.Dec "sk-123") && in_secret (Decode.Case ("sk-123", [], false)) && in_secret (Decode.Str "\xff")
    && in_secret (Decode.Unknown ("sk-123", []))
    && in_secret (Decode.Rec [ ("sk-123", n_tree); ("sk-123", n_tree) ]));
  ok "outside a secret the constructors' codes"
    (code_and_path (encode_error (Decode.Arr [ Decode.Dec "01" ])) = ("invalid-number", "$[0]")
    && code_and_path (encode_error (Decode.Case ("lower", [], false))) = ("invalid-tag", "$")
    && code_and_path (encode_error (Decode.Str "\xff")) = ("cannot-encode", "$")
    && code_and_path (encode_error (Decode.Int "1.5")) = ("cannot-encode", "$"));
  ok "a secret isn't written without reveal_secrets"
    (code_and_path (encode_error ~reveal_secrets:false (Decode.Arr [ secret (Decode.Int "1") ])) = ("cannot-encode", "$[0]"));

  (* encoding checks a tree against the type (spec §15, "Encoding") *)
  let sc =
    Schema.check_text
      {|type Base = { id: Int }
type C = closed { ...Base, inner?: closed { a: Int }, k?: Secret (closed { a: Int }) }
type V = < K closed { a: Int } | O { a: Int } >
type O = { id: Int }
type Log = Stream C
type F = { x: Float64, y?: Float32 }
type P = closed < P Int >
  by "test"
  where P(n): n >= 1 otherwise "not positive"
  ok P(1)
  bad P(0)
type S = { k: Maybe (Secret String), n?: Int, p?: Secret P }
type M = Map (Secret Int)
type G a = { x: a }|}
  in
  let encoded ?reveal_secrets ?path name x =
    match Decode.encode ?reveal_secrets ?path (Option.get (Schema.find sc name)) x with
    | v -> ("ok", Canonical.canonical v, "")
    | exception Decode.Failed e -> (e.code, e.path, e.message)
  in
  let text s = Decode.Any (Parser.parse s) in
  let hides (_, _, m) =
    let rec at i = i + 7 > String.length m || (String.sub m i 7 <> "hunter2" && at (i + 1)) in
    at 0
  in
  let wrong ?(reveal_secrets = true) name x code path =
    let e = encoded ~reveal_secrets name x in
    let c, p, m = e in
    ok (Printf.sprintf "encode %s: %s at %s, got %s at %s: %s" name code path c p m) ((c, p) = (code, path) && hides e)
  in
  let written name x want =
    let c, v, _ = encoded ~reveal_secrets:true name x in
    ok (Printf.sprintf "encode %s: %s, got %s %s" name want c v) (c = "ok" && v = want)
  in
  wrong "C" (text "{ id: 1, extra: 2 }") "unknown-field" "$.extra";
  wrong "C" (Decode.Rec [ ("id", n_tree); ("extra", n_tree) ]) "unknown-field" "$.extra";
  wrong "C" (text "{ id: 1, inner: { a: 1, extra: 2 } }") "unknown-field" "$.inner.extra";
  wrong "V" (text "K { a: 1, extra: 2 }") "unknown-field" "$.extra";
  wrong "C" (text "{ id: 1, k: { a: 1, hunter2: 2 } }") "invalid-secret" "$.k";
  written "V" (text "O { a: 1, extra: 2 }") "O{a:1}";
  written "O" (Decode.Rec [ ("id", n_tree); ("extra", n_tree) ]) "{id:1}";
  ok "encode: an item of a stream, at its index"
    (match encoded ~path:[ Decode.I 3 ] "Log" (text "{ id: 1, extra: 2 }") with "unknown-field", "$[3].extra", _ -> true | _ -> false);
  wrong "O" (Decode.Rec [ ("id", Decode.Str "1") ]) "cannot-encode" "$.id";
  wrong "O" (Decode.Arr []) "cannot-encode" "$";
  wrong "O" (Decode.Rec []) "cannot-encode" "$";
  wrong "V" (Decode.Case ("K", [], false)) "cannot-encode" "$";
  wrong "P" (Decode.Case ("P", [ Decode.Int "0" ], false)) "cannot-encode" "$";
  wrong "G" (Decode.Rec [ ("x", n_tree) ]) "wrong-arity" "$";
  written "P" (Decode.Case ("P", [ n_tree ], false)) "P(1)";
  written "F" (Decode.Rec [ ("x", Decode.Dec "0.10"); ("y", Decode.Dec "2097152.25") ]) "{x:0.1,y:2097152.2}";
  written "O" (Decode.Rec [ ("id", Decode.Int "-0") ]) "{id:0}";
  (* a secret, held in a Secret or not, and what may be one *)
  let hunter2 = Decode.Str "hunter2" in
  let some x = Decode.Case ("Some", [ x ], false) in
  let k x = Decode.Rec [ ("k", x) ] in
  written "S" (k (some (secret hunter2))) {|{k:Some("hunter2")}|};
  written "S" (k (some hunter2)) {|{k:Some("hunter2")}|};
  wrong ~reveal_secrets:false "S" (k (some (secret hunter2))) "cannot-encode" "$.k[0]";
  wrong ~reveal_secrets:false "S" (k (some hunter2)) "cannot-encode" "$.k[0]";
  wrong ~reveal_secrets:false "M" (Decode.Map [ ("a", Decode.Dec "hunter2") ]) "cannot-encode" "$.a";
  wrong ~reveal_secrets:false "O" (Decode.Rec [ ("id", secret n_tree) ]) "cannot-encode" "$.id";
  wrong "M" (Decode.Map [ ("a", Decode.Dec "hunter2") ]) "invalid-secret" "$.a";
  wrong "M" (Decode.Map [ ("a", Decode.Rec [ ("hunter2", Decode.Dec "x") ]) ]) "invalid-secret" "$.a";
  wrong "S" (k hunter2) "cannot-encode" "$.k";
  wrong "S" (k (Decode.Dec "hunter2")) "invalid-number" "$.k";
  wrong "S" (k (Decode.Rec [ ("hunter2", Decode.Dec "x") ])) "invalid-number" "$.k";
  wrong "S" (Decode.Rec [ ("k", Decode.Case ("None", [], false)); ("p", Decode.Case ("P", [ Decode.Int "0" ], false)) ]) "invalid-secret" "$.p";

  (* canonical, hash, equals and compare at any depth *)
  let rec unsafe_nest k v = if k = 0 then v else unsafe_nest (k - 1) (Value.Unsafe.array [ v ]) in
  let deep = unsafe_nest 1_000_000 n in
  ok "canonical at depth 10^6" (String.length (Canonical.canonical deep) = 2_000_001);
  ok "equals at depth 10^6" (Canonical.equals deep deep);

  (* hashing *)
  ok "hash_all [] is sha256 of empty" (Canonical.hash_all [] = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
  ok "hash_all [v] = hash v" (Canonical.hash_all [ n ] = Canonical.hash n);
  ok "hash of 1,\"a\",Order{id:255}"
    (Canonical.hash_all (Parser.parse_all "1, \"a\", Order { id: 0xFF },")
    = Digestif.SHA256.(to_hex (digest_string "1,\"a\",Order{id:255}")));

  (* limits and options *)
  ok "unsupported depth" (code (fun () -> Limits.make ~max_depth:(Limits.max_supported_depth + 1) ()) = "unsupported-depth");
  ok "negative depth" (code (fun () -> Limits.make ~max_depth:(-1) ()) = "unsupported-depth");
  let flat = Limits.make ~max_depth:0 () in
  ok "depth 0" (List.length (Parser.parse_all ~limits:flat "1") = 1);
  ok "depth 0, nested" (code (fun () -> Parser.parse_all ~limits:flat "[]") = "nesting-too-deep");
  ok "hex limit 829" (Limits.hex_digits Limits.default = 829);
  ok "negative indent rejected" (match Layout.options ~indent:(-1) () with _ -> false | exception Invalid_argument _ -> true);
  let lim = Limits.make ~max_depth:Limits.max_supported_depth () in
  let text = String.make Limits.max_supported_depth '[' ^ String.make Limits.max_supported_depth ']' in
  ok "parse at the maximum supported depth" (code (fun () -> Parser.parse ~limits:lim text) = "ok");
  ok "configured depth 3" (code (fun () -> Parser.parse ~limits:(Limits.make ~max_depth:3 ()) "[[[[1]]]]") = "nesting-too-deep");
  let five = Limits.make ~max_text_length:5 () in
  let at_five text = match Parser.parse ~limits:five text with _ -> ("ok", None) | exception Error.Haus_error e -> (e.code, Some e.place) in
  ok "a text of the limit" (at_five "12345" = ("ok", None) && at_five "\xef\xbb\xbf12345" = ("ok", None) && at_five "\"😀é\"\n" = ("ok", None));
  ok "a longer text, before any syntax error" (at_five "[1,,2]" = ("text-too-long", Some (Error.At (1, 1))));
  ok "a longer text after a byte order mark" (at_five "\xef\xbb\xbf123456" = ("text-too-long", Some (Error.At (1, 2))));
  ok "an invalid byte within the limit, and after it"
    (fst (at_five "12345\xff") = "invalid-utf8" && fst (at_five "123456\xff") = "text-too-long");
  let l20 = Limits.make ~max_number_length:20 () in
  ok "number limit 20: hex limit 15" (Limits.hex_digits l20 = 15
                                     && code (fun () -> Parser.parse ~limits:l20 ("0x" ^ String.make 15 'f')) = "ok"
                                     && code (fun () -> Parser.parse ~limits:l20 ("0x" ^ String.make 16 'f')) = "number-too-long");
  let feed r parts =
    let count = ref 0 in
    let each _ = incr count in
    List.iter (fun part -> Stream.push r part each) parts;
    Stream.finish r each;
    !count
  in

  (* the stream reader: strict mode and one value at a time *)
  let r = Stream.create ~strict:true () in
  let got = ref 0 in
  Stream.push r "1, [2" (fun _ -> incr got);
  ok "stream gives completed values" (!got = 1);
  ok "stream strict truncated" (code (fun () -> feed r [ "]" ]) = "stream-truncated");
  ok "stream BOM then BOM is a mistake" (code (fun () -> feed (Stream.create ()) [ "\xef\xbb"; "\xbf\xef\xbb\xbf1" ]) = "expected-value");
  let single = Seq.map (String.make 1) (String.to_seq "1,#haus 2") in
  ok "#haus ends the stream at once"
    (List.for_all (fun pieces -> let r = Stream.create () in code (fun () -> List.iter (fun p -> Stream.push r p ignore) pieces) = "version-directive")
       [ [ "#haus" ]; [ "#h"; "aus" ]; [ "\xef\xbb"; "\xbf#hau"; "s\xff" ] ]);
  ok "#haus after a comma" (code (fun () -> Seq.length (Stream.values single)) = "expected-value");
  (* values come before the error, the stream's or the source's *)
  let rec broken = function [] -> fun () -> raise Exit | x :: rest -> fun () -> Seq.Cons (x, broken rest) in
  let taken seq =
    let rec go n seq = match seq () with Seq.Nil -> (n, "end") | Seq.Cons (_, rest) -> go (n + 1) rest | exception Exit -> (n, "source") | exception Error.Haus_error e -> (n, e.code) in
    go 0 seq
  in
  ok "values before the source's error" (taken (Stream.values (broken [ "1, 2"; ", 3" ])) = (2, "source"));
  ok "values before a bad byte in the same piece" (taken (Stream.values (Seq.return "1, 2, \xff")) = (2, "invalid-utf8"));
  ok "an exception of the caller ends the reading"
    (let r = Stream.create () in
     (try Stream.push r "1, 2," (fun _ -> raise Exit) with Exit -> ());
     match Stream.push r "3," ignore with () -> false | exception Invalid_argument _ -> true);
  (* a long item in many pieces is held once, whatever the pieces *)
  let item = 4_000_000 in
  let before = Gc.((quick_stat ()).top_heap_words) in
  let r = Stream.create () in
  Stream.push r "\"" ignore;
  for _ = 1 to item do Stream.push r "a" ignore done;
  let grown = (Gc.((quick_stat ()).top_heap_words) - before) * (Sys.word_size / 8) in
  ok "an open item takes about its own length" (grown < 8 * item);
  let c, t = timed (fun () -> code (fun () -> Stream.push r "\"," ignore)) in
  ok "and is read when its comma comes" (c = "ok" && t < 1.);
  let schema_err s =
    try ignore (Schema.check_text s); ("ok", 0, 0)
    with Error.Haus_error { code; place = Error.At (l, c); _ } -> (code, l, c)
  in
  ok "schema #haus" (schema_err "#haus 2\ntype A = Int" = ("version-directive", 1, 1));
  ok "schema BOM #haus" (schema_err "\xef\xbb\xbf#haus 2\ntype A = Int" = ("version-directive", 1, 2));
  ok "schema #haus2" (schema_err "#haus2\ntype A = Int" = ("version-directive", 1, 1));
  ok "schema #hausfoo" (schema_err "#hausfoo\ntype A = Int" = ("version-directive", 1, 1));
  ok "schema #not-haus" (schema_err "#not-haus\ntype A = Int" = ("schema-syntax", 1, 1));
  ok "schema BOM #not-haus" (schema_err "\xef\xbb\xbf#not-haus\ntype A = Int" = ("schema-syntax", 1, 2));
  ok "schema space #haus" (schema_err " #haus 2\ntype A = Int" = ("schema-syntax", 1, 2));
  ok "schema comment #haus" (schema_err "// c\n#haus 2\ntype A = Int" = ("schema-syntax", 2, 1));
  ok "a bar alone" (schema_err "type A = < | >" = ("schema-syntax", 1, 14) && schema_err "type A = closed < | >" = ("schema-syntax", 1, 21));
  ok "open is no type parameter"
    (List.for_all (fun s -> let c, _, _ = schema_err s in c = "schema-syntax") [ "type A open = Int"; "type A = open"; "type A = Array open" ]
     && schema_err "type A = { open: Int }" = ("ok", 0, 0));
  ok "import after a definition" (schema_err "type A = Int\nimport std/time (Date)" = ("schema-syntax", 2, 1));
  ok "a raw separator in a schema" (schema_err "// \xe2\x80\xa8\ntype A = Int" = ("control-character", 1, 4));
  ok "schema attr #haus" (schema_err "@deprecated(#haus 2)\ntype A = Int" = ("expected-value", 1, 13));

  (* writers from values *)
  let v = Parser.parse "{ b: 0xFF, a: x\"0A FF\", s: \"x\\ny\", p: P(1, 2) }" in
  ok "compact from value" (Layout.write Layout.Compact v = "{ b: 255, a: x\"0aff\", s: \"x\\ny\", p: P(1, 2) }");
  ok "minimised from value" (Layout.write Layout.Minimised v = "{b:255,a:x\"0aff\",s:\"x\\ny\",p:P(1,2)}");
  ok "pretty from value"
    (Layout.write Layout.Pretty v = "{\n  b: 255,\n  a: x\"0aff\",\n  s: \"\"\"\n    x\n    y\n    \"\"\",\n  p: P(1, 2),\n}");
  ok "write_all stream" (Layout.write_all Layout.Compact [ n; n ] = "1,\n1,\n");
  ok "write_all empty" (Layout.write_all Layout.Pretty [] = "");
  (* the stream option (spec §11): a comma after a single value too *)
  ok "an indent above 16 is rejected"
    (match Layout.options ~indent:17 () with _ -> false | exception Invalid_argument _ -> true);
  ok "write_all one value" (Layout.write_all Layout.Compact [ n ] = "1\n");
  List.iter
    (fun (style, name) ->
      ok ("write_all stream, one value, " ^ name) (Layout.write_all ~options:stream style [ n ] = "1,\n");
      ok ("write_all stream, none, " ^ name) (Layout.write_all ~options:stream style [] = "");
      ok ("format stream, one item, " ^ name) (Layout.format ~options:stream style "1 // c" = (if style = Layout.Pretty then "1, // c\n" else "1,\n")))
    [ (Layout.Pretty, "pretty"); (Layout.Compact, "compact"); (Layout.Minimised, "minimised") ];
  ok "hex limit 0 for a number limit of 0" (Limits.hex_digits (Limits.make ~max_number_length:0 ()) = 0);

  (* decoding: the caps of a check, messages, encoding a DAG (spec §7, §9.8, §14) *)
  let sc =
    Schema.check_text
      "type M = Map Int\ntype O = { a?: Int }\ntype V = closed < A >\ntype G a = { x: a }\ntype K = Maybe (Secret String)\ntype R = Result (Secret Int) { z: Int }\ntype MM = Map (Map Int)"
  in
  let def n = Option.get (Schema.find sc n) in
  let decode_error name v = match Decode.decode_value (def name) v with Ok _ -> ("ok", "") | Error e -> (e.code, e.message) in
  let mentions s sub =
    let n = String.length sub in
    let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in
    go 0
  in
  ok "around a secret an error names only the kind"
    (List.for_all
       (fun (name, v, want) ->
         let c, m = decode_error name v in
         c = want && not (mentions m "Sk123"))
       [
         ("K", Value.string "Sk123", "type-mismatch");
         ("K", Value.variant "Sk123" [], "unknown-tag");
         ("K", Value.variant "Some" [ Value.variant "Sk123" []; n ], "wrong-payload");
         ("R", Value.variant "Sk123" [ n ], "unknown-tag");
       ]);
  ok "elsewhere it quotes the tag" (mentions (snd (decode_error "V" (Value.variant "Sk123" []))) "Sk123");
  ok "a type with parameters describes no value"
    (fst (decode_error "G" n) = "wrong-arity"
    && match Decode.read_text ~first:true ~hints:false (def "G") "1" (fun _ _ -> ()) with [ Decode.Err e ] -> e.code = "wrong-arity" | _ -> false);
  let long_key = String.make 1_000_000 'k' in
  let inner = Value.record (List.init 300 (fun i -> (Printf.sprintf "e%d" i, Value.string "x"))) in
  let nested = Value.record [ (long_key, inner) ] in
  (match Decode.decode_value (def "MM") nested with
  | Error e -> ok "a decode's error has its keys whole" (e.path = "$." ^ long_key ^ ".e0")
  | Ok _ -> ok "a decode's error has its keys whole" false);
  let issues, t =
    timed (fun () -> Decode.read_text ~first:false ~hints:false (def "MM") (Canonical.canonical nested) (fun _ _ -> ()))
  in
  ok "a check's issues have them cut"
    (t < 1. && List.length issues = 201
    && match issues with Decode.Err e :: _ -> e.path = "$[\"" ^ String.make 39 'k' ^ "…\"].e0" | _ -> false);
  let deep = Parser.parse ~limits:(Limits.make ~max_depth:300 ()) (String.make 300 '[' ^ String.make 300 ']') in
  ok "a value deeper than the limit isn't decoded" (fst (decode_error "M" deep) = "nesting-too-deep");
  let many_bad = "{" ^ String.concat "," (List.init 1000 (fun i -> Printf.sprintf "k%d: \"x\"" i)) ^ "}" in
  let issues = Decode.read_text ~first:false ~hints:true (def "M") many_bad (fun _ _ -> ()) in
  let errs = List.length (List.filter (function Decode.Err _ -> true | _ -> false) issues) in
  ok "check: stops after 200 errors and says so"
    (errs = 200 && List.exists (function Decode.Stopped _ -> true | _ -> false) issues);
  let many_hints = "{" ^ String.concat "," (List.init 1000 (fun i -> Printf.sprintf "k%d: 1" i)) ^ "}" in
  let issues = Decode.read_text ~first:false ~hints:true (def "O") many_hints (fun _ _ -> ()) in
  ok "check: 200 hints, the others counted"
    (List.length (List.filter (function Decode.Hint _ -> true | _ -> false) issues) = 200
    && List.mem (Decode.Stopped "800 more hints not shown") issues);
  let long_tag = "T" ^ String.make 100_000 'x' in
  (match Decode.decode_value (def "V") (Value.variant long_tag []) with
  | Error e -> ok "decode: a tag in a message is quoted" (e.code = "unknown-tag" && String.length e.message < 120)
  | Ok _ -> ok "decode: a tag in a message is quoted" false);
  let rec ddag k v = if k = 0 then v else ddag (k - 1) (Decode.Arr [ v; v ]) in
  ok "encode: a decoded tree that shares parts is measured as it is written"
    (match Decode.encode ~limits:(Limits.make ~max_text_length:1000 ()) any (ddag 60 (Decode.Int "1")) with
    | _ -> false
    | exception Decode.Failed e -> e.code = "text-too-long" && e.path = "$");
  let length_limit n x = match Decode.encode ~limits:(Limits.make ~max_text_length:n ()) any x with _ -> true | exception Decode.Failed _ -> false in
  ok "encode: exactly the text limit is written"
    (List.for_all
       (fun x ->
         let exact = Value.length (Decode.encode any x) + 2 in
         length_limit exact x && not (length_limit (exact - 1) x))
       [
         Decode.Arr [ n_tree; n_tree ]; Decode.Rec [ ("a b", n_tree); ("c", n_tree) ]; Decode.Rec []; Decode.Arr [];
         Decode.Case ("T", [ Decode.Rec [ ("a", n_tree) ] ], false); Decode.Case ("T", [ n_tree; n_tree ], false);
         Decode.Time ("Date", "2026-01-01"); Decode.Any (Value.array [ n ]); Decode.Unknown ("T", [ n ]); Decode.Float (Float.nan, false);
       ]);

  (* loading patterns (rules.md §9.6): hostile uses within the budget load fast *)
  let rule_type body = Printf.sprintf "type T = closed < T String >\n  by \"test\"\n  where T(s):\n    s is %s\n  ok T(\"a\")\n  bad T(\"b\")\n" body in
  let cp_text c = let b = Buffer.create 4 in Buffer.add_utf_8_uchar b (Uchar.of_int c); Buffer.contents b in
  let loads label rules limit =
    let r, t = timed (fun () -> Rule_batch.run 0 rules "") in
    Printf.printf "time: %s: %.3f s\n" label t;
    ok label (r = [ "00000 load ok" ] && t < limit)
  in
  loads "a 1024-way alternation loads"
    (rule_type (String.concat " | " (List.init 1024 (fun i -> "\"" ^ cp_text (0x100 + i) ^ "\"")))) 1.0;
  loads "1024 positions of one set of 14 runs (15,729,670) load"
    ("chars c = " ^ String.concat " | " (List.init 14 (fun i -> "\"" ^ cp_text (0x100 + (2 * i)) ^ "\"")) ^ "\n"
    ^ rule_type "c*255 c*255 c*255 c*255 c*4") 1.0;
  loads "a capture around 256 positions loads" (rule_type "{x: \"a\"*255 \"b\"}") 0.5;
  loads "(digit | \"-\")* repeated: 1024 positions" (rule_type "(digit | \"-\")*255 (digit | \"-\")*255 \"x\"") 1.0;
  (* matching: a set of many runs is searched by halves *)
  let many = "chars c = " ^ String.concat " | " (List.init 2000 (fun i -> "\"" ^ cp_text (0x1000 + (2 * i)) ^ "\"")) ^ "\n" ^ rule_type "c*" in
  let long = String.concat "" (List.init 200_000 (fun i -> cp_text (0x1000 + (2 * (i mod 2000))))) in
  let r, t = timed (fun () -> Rule_batch.run 0 many ("T " ^ Rule_batch.hex long)) in
  Printf.printf "time: matching 200,000 characters of a set of 2000 runs: %.3f s\n" t;
  ok "matching 200,000 characters of a set of 2000 runs" (r = [ "00000 load ok"; "00000 0 ok" ] && t < 2.);

  (* packages (packages.md §2, §3) *)
  let pkg schema = Packages.make ~manifest:{|{ name: "@acme/ids", version: "1.0.0" }|} ~schema () in
  let a = pkg "type Id = Int" and b = pkg "type Id = String" in
  let compile_with given = code (fun () -> Packages.compile ~given (Packages.Text "type Root = Int")) in
  ok "a package value and a folder's copy with other files are duplicate-package"
    (compile_with { Packages.direct = [ a ]; found = [ b ]; skipped = [] } = "duplicate-package");
  ok "a package given by its directory is used instead of a folder's copy"
    (compile_with { Packages.direct = [ { a with by_dir = true } ]; found = [ b ]; skipped = [] } = "ok");
  let tree schema =
    Packages.read_tree ~display:"tree"
      (Packages.files_tree [ ("package.haus", {|{ name: "@acme/ids", version: "1.0.0" }|}); ("schema.haus", schema) ])
  in
  ok "a package given as a tree is used instead of a folder's copy"
    (compile_with { Packages.direct = [ tree "type Id = Int" ]; found = [ b ]; skipped = [] } = "ok");
  ok "a package given as a tree and a value with other files are duplicate-package"
    (compile_with { Packages.direct = [ tree "type Id = Int"; b ]; found = []; skipped = [] } = "duplicate-package");
  ok "a tree without schema.haus is import-not-found"
    (code (fun () -> Packages.read_tree ~display:"t" (Packages.files_tree [ ("package.haus", {|{ name: "@acme/ids", version: "1.0.0" }|}) ]))
    = "import-not-found");
  ok "a schema text has the ids ./schema#T"
    (match Packages.find (Packages.compile (Packages.Text "type Root = Int")) "Root" with
    | Some d -> d.Types.id = "./schema#Root"
    | None -> false);
  ok "the scope @haus-fmt/ is reserved"
    (code (fun () -> Packages.make ~manifest:{|{ name: "@haus-fmt/uuid", version: "1.0.0" }|} ~schema:"" ()) = "package-manifest");

  (* the program's codecs (packages.md §7) *)
  let same = { Decode.cdecode = (fun x -> Ok x); cencode = Fun.id } in
  let text = "import std/time (Date)\ntype Entry = { d: Date }\ntype Log = Stream Entry\ntype Pair a = { a: a }\ntype P = Pair Int\n" in
  let with_codecs ids =
    match Packages.compile ~codecs:(List.map (fun id -> (id, same)) ids) (Packages.Text text) with
    | c -> List.map (fun (w : Schema.warning) -> w.wcode) c.warnings
    | exception Invalid_argument m -> [ m ]
  in
  ok "codecs: a type of the schema, of a standard module and of the prelude" (with_codecs [ "./schema#Entry"; "std/time#Date"; "std/uuid#Uuid"; "prelude#Decimal" ] = []);
  ok "codecs: two for one id are refused" (with_codecs [ "./schema#Entry"; "./schema#Entry" ] = [ "a codec is set for ./schema#Entry: two codecs for one id" ]);
  ok "codecs: a Stream has none" (with_codecs [ "./schema#Log" ] = [ "a codec is set for ./schema#Log: Log is a Stream: set the codec for Entry" ]);
  List.iter
    (fun id -> ok ("codecs: none for the generic " ^ id) (match with_codecs [ id ] with [ m ] -> m <> "unused-codec" | _ -> false))
    [ "./schema#Pair"; "prelude#Maybe"; "prelude#Array" ];
  ok "codecs: unused-codec for an id that no type has" (with_codecs [ "./schema#Entri"; "prelude#Nothing"; "x" ] = [ "unused-codec"; "unused-codec"; "unused-codec" ]);

  (* a schema of 20,000 types, each referring to the next, loads in time
     about linear in its text (spec §14, "Instances"; rules.md §9.6) *)
  let chain = String.concat "\n" (List.init 20_000 (fun i -> Printf.sprintf "type T%d = { next: T%d }" i (i + 1))) ^ "\ntype T20000 = Int\n" in
  let c, t = timed (fun () -> code (fun () -> Schema.check_text chain)) in
  Printf.printf "time: a chain of 20,000 types: %.3f s\n" t;
  ok "a chain of 20,000 types loads" (c = "ok" && t < 5.);
  let aliases = String.concat "\n" (List.init 20_000 (fun i -> Printf.sprintf "type A%d = A%d" i (i + 1))) ^ "\ntype A20000 = Int\n" in
  let c, t = timed (fun () -> code (fun () -> Schema.check_text aliases)) in
  Printf.printf "time: a chain of 20,000 aliases: %.3f s\n" t;
  ok "a chain of 20,000 aliases loads" (c = "ok" && t < 5.);

  (* the pretty layout is linear: a deep payload around a long string *)
  let deep_text = String.concat "" (List.init 250 (fun _ -> "A(1, ")) ^ "\"" ^ String.make 4_000_000 'x' ^ "\"" ^ String.make 250 ')' in
  let c, t = timed (fun () -> code (fun () -> Layout.format Layout.Pretty deep_text)) in
  ok "pretty: 250 payloads around 4 MB, linear" (c = "ok" && t < 2.);

  (* quoted text (spec §9, item 2) *)
  ok "quote: 40 characters shown whole" (Error.quote (String.make 40 'a') = String.make 40 'a');
  ok "quote: 41 cut at 39 and …" (Error.quote (String.make 41 'a') = String.make 39 'a' ^ "…");
  ok "quote: escapes count as shown" (Error.quote "a\027b" = "a\\u{1B}b");
  ok "quote: an escape that doesn't fit is cut whole"
    (Error.quote (String.make 36 'a' ^ "\027" ^ "bbbb") = String.make 36 'a' ^ "…");
  ok "quote: bytes that aren't UTF-8 are U+FFFD" (Error.quote "a\xffb\xc0" = "a\xEF\xBF\xBDb\xEF\xBF\xBD");
  ok "quote: bidi and U+2028 escaped" (Error.quote "\xe2\x80\xae\xe2\x80\xa8" = "\\u{202E}\\u{2028}");
  let long = String.make 50_000_000 'x' in
  let runs = List.init 5 (fun _ -> timed (fun () -> String.length (Error.quote long))) in
  (* the fastest: anything else that runs can take one of them longer *)
  ok "quote: constant cost on 50 MB" (List.for_all (fun (c, _) -> c = 42) runs && List.exists (fun (_, t) -> t < 0.01) runs);

  (* the load cost of a schema (spec §14): one budget for every file *)
  let p1024 = {|pattern p = "a"*255 "b"*255 "c"*255 "d"*255 "e"*4|} in
  let uses k = String.concat ",\n" (List.init k (fun i -> Printf.sprintf "    s is p otherwise \"m%d\"" i)) in
  let file ~name k = Printf.sprintf "%s\ntype %s = closed < %s String >\n  by \"test\"\n  where %s(s):\n%s\n  ok %s(\"a\")\n  bad %s(\"b\")\n" p1024 name name name (uses k) name name in
  let dir = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "haus-ocaml-unit-%d-%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday ()))) in
  Unix.mkdir dir 0o755;
  let write name text = Out_channel.with_open_bin (Filename.concat dir name) (fun oc -> output_string oc text) in
  (* the definition and each use cost 2,162,880 (rules.md §7.3): 7 fit, 8 don't *)
  write "b.schema.haus" (file ~name:"B" 3);
  write "a.schema.haus" ("import ./b (B)\n" ^ file ~name:"A" 3);
  write "alone.schema.haus" (file ~name:"A" 3);
  let compile f = code (fun () -> Packages.compile (Packages.Entry { file = Filename.concat dir f; root = None })) in
  ok "load cost: one file under the budget loads" (compile "alone.schema.haus" = "ok" && compile "b.schema.haus" = "ok");
  ok "load cost: two files together over 2^24 are schema-too-large" (compile "a.schema.haus" = "schema-too-large");
  ok "load cost: a definition and 6 uses load, 7 don't"
    (code (fun () -> Schema.check_text (file ~name:"T" 6)) = "ok" && code (fun () -> Schema.check_text (file ~name:"T" 7)) = "schema-too-large");
  ok "load cost: a standard module adds nothing"
    ((Schema.check_text "import std/time (Date)\nimport std/uuid (Uuid)\ntype T = { d: Date, u: Uuid }").cost.entries = 5);
  (* the chains of spec §14, "The load cost" *)
  let records n =
    "type R0 = { f0: Int }\n" ^ String.concat "" (List.init n (fun i -> Printf.sprintf "type R%d = { ...R%d, f%d: Int }\n" (i + 1) i (i + 1)))
  in
  ok "load cost: R1020 loads, R1021 doesn't"
    ((Schema.check_text (records 1020)).cost.entries = 523_773 && code (fun () -> Schema.check_text (records 1021)) = "schema-too-large");

  (* ids and messages of files (core §13.3, "Identity", "The root") *)
  let entry ?root f = Packages.compile (Packages.Entry { file = Filename.concat dir f; root = Option.map (Filename.concat dir) root }) in
  let id_of c n = Option.map (fun (d : Types.def) -> d.id) (Packages.find c n) in
  let message f = match f () with _ -> "" | exception Error.Haus_error e -> e.message in
  write "app.haus" "type Root = Int";
  ok "an entry file not named *.schema.haus keeps its whole name" (id_of (entry "app.haus") "Root" = Some "./app.haus#Root");
  Unix.mkdir (Filename.concat dir "x") 0o755;
  write "x/schema.haus" "type Root = Int";
  ok "a schema.haus with no package.haus beside it keeps its name"
    (id_of (entry ~root:"." "x/schema.haus") "Root" = Some "./x/schema.haus#Root");
  write "chain.schema.haus" "import ./mid (M)\ntype Root = M";
  write "mid.schema.haus" "import ./bad (B)\ntype M = B";
  write "bad.schema.haus" "type B = Int\ntype C = Nope";
  let m = message (fun () -> entry "chain.schema.haus") in
  ok "an error in a file imported through another names each import and place"
    (String.starts_with ~prefix:"./mid (1:1): ./bad (2:10): " m || (print_endline m; false));
  let contains s sub =
    let n = String.length sub in
    let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in
    go 0
  in
  write "deep.schema.haus" (Printf.sprintf "import ./%s/y (Y)\ntype Root = Y" (String.make 60 'd'));
  let m = message (fun () -> entry "deep.schema.haus") in
  ok "a relative import's path from the root is shown whole"
    (contains m (String.make 60 'd' ^ "/y.schema.haus") || (print_endline m; false));
  let m = message (fun () -> entry ~root:"." (String.concat "/" (List.init 200 (fun _ -> "dd")) ^ "/none.schema.haus")) in
  ok "an entry file that isn't there is named in a bounded message" (String.length m < 400);
  write "far.schema.haus" (Printf.sprintf "import ./%s (Y)\ntype Root = Y" (String.concat "/" (List.init 200 (fun _ -> "dd"))));
  let m = message (fun () -> entry "far.schema.haus") in
  ok "a relative import and its path are shown at up to 256 characters (spec §9, item 2)"
    (contains m "dd/dd" && contains m "…" && String.length m < 700 || (print_endline m; false));
  write "bad name.schema.haus" "type Root = Int";
  ok "an entry name that isn't a path name is import-not-found"
    (code (fun () -> entry "bad name.schema.haus") = "import-not-found");

  (* the limits of a build's files together (core §13.3, "Files and limits"),
     checked before the work they guard *)
  let open Packages in
  let sub name = Unix.mkdir (Filename.concat dir name) 0o755 in
  let at name = Filename.concat dir name in
  let build ?(limits = default_limits) ?(given = no_packages) f () = Packages.compile ~limits ~given (Entry { file = at f; root = None }) in
  let line f = match place f with Some (Error.At (l, _)) -> l | _ -> 0 in
  let padded text size = text ^ "\n//" ^ String.make (size - String.length text - 3) 'x' in
  let manifest i = Printf.sprintf {|{ name: "@acme/p%d", version: "1.0.0" }|} i in
  let imports n = String.concat "" (List.init n (fun i -> Printf.sprintf "import ./f%d (T%d)\n" i i)) in
  let mib = 1024 * 1024 in
  sub "sum";
  for i = 0 to 14 do write (Printf.sprintf "sum/f%d.schema.haus" i) (padded (Printf.sprintf "type T%d = Int" i) mib) done;
  sub "sum/dir.schema.haus";
  let entry_text = imports 15 ^ "import ./last (L)\nimport std/uuid (Uuid)\ntype Root = L" in
  let last over = padded "type L = Int" (mib - String.length entry_text + over) in
  write "sum/a.schema.haus" entry_text;
  write "sum/last.schema.haus" (last 0);
  ok "16 MiB of files load" (code (build "sum/a.schema.haus") = "ok");
  let small = Packages.make ~manifest:(manifest 0) ~schema:"type T = Int" () in
  ok "a package given counts, imported or not"
    (code (build ~given:{ no_packages with direct = [ small ] } "sum/a.schema.haus") = "too-many-files");
  write "sum/last.schema.haus" (last 1);
  ok "a byte more is too-many-files, at the import"
    (code (build "sum/a.schema.haus") = "too-many-files" && line (build "sum/a.schema.haus") = 16);
  (* the directory by the name of a file would be import-not-found *)
  write "sum/b.schema.haus" (imports 15 ^ "import ./last (L)\nimport ./dir (D)\ntype Root = L\n" ^ String.make 100 ' ');
  ok "nothing is read after the file over the limit"
    (code (build "sum/b.schema.haus") = "too-many-files"
    && code (build ~limits:{ default_limits with texts = 17 * mib } "sum/b.schema.haus") = "import-not-found");
  write "sum/last.schema.haus" (String.make (mib + 1) ' ');
  ok "a file over its own limit too is file-too-large" (code (build "sum/a.schema.haus") = "file-too-large");
  let text bytes = "type A = Int //" ^ String.make (bytes - 15) 'x' in
  let built text = code (fun () -> Packages.compile (Text text)) in
  ok "a text given in code of 1 MiB loads" (built (text mib) = "ok" && code (fun () -> Schema.check_text (text mib)) = "ok");
  ok "a byte more is file-too-large, whatever the limits"
    (built (text (mib + 1)) = "file-too-large"
    && built (text ((16 * mib) + 1)) = "file-too-large"
    && code (fun () -> Schema.check_text (text (mib + 1))) = "file-too-large"
    && code (fun () -> Packages.make ~manifest:"{ name: \"@a/b\", version: \"1.0.0\" }" ~schema:(text (mib + 1)) ()) = "file-too-large"
    && code (fun () -> Packages.compile ~limits:{ default_limits with schema_file = 2 * mib } (Text (text (mib + 1)))) = "file-too-large");
  (* the temporary directory stays: not its 16 MiB *)
  for i = 0 to 14 do write (Printf.sprintf "sum/f%d.schema.haus" i) "" done;
  let values = List.init 16 (fun i -> Packages.make ~manifest:(manifest i) ~schema:(padded "type T = Int" mib) ()) in
  let room = List.fold_left (fun n (p : Packages.pkg) -> n - String.length p.manifest) mib (List.tl values) in
  let beside size = code (fun () -> Packages.compile ~given:{ no_packages with direct = List.tl values } (Text (padded "type Root = Int" size))) in
  ok "a schema text counts" (beside room = "ok" && beside (room + 1) = "too-many-files");
  let given direct = code (fun () -> Packages.compile ~given:{ no_packages with direct } (Text "type Root = Int")) in
  ok "package values count, each once"
    (given (List.tl values @ List.tl values) = "ok" && given values = "too-many-files");

  (* packages read: each file and each entry counts *)
  let files = [ ("package.haus", manifest 0); ("schema.haus", "type T = Int") ] in
  let size = List.fold_left (fun n (_, t) -> n + String.length t) 0 files in
  sub "few"; sub "few/p";
  List.iter (fun (n, t) -> write ("few/p/" ^ n) t) files;
  let small_limits texts listed_entries = { default_limits with texts; listed_entries } in
  let ways =
    [
      ("read_dir", fun limits -> ignore (read_dir ~limits ~display:"p" (at "few/p")));
      ("read_tree", fun limits -> ignore (read_tree ~limits ~display:"p" (files_tree files)));
      ("read_folder", fun limits -> match read_folder ~limits (at "few") with [ _ ], [] -> () | _ -> failwith "skipped");
    ]
  in
  List.iter
    (fun (name, read) ->
      let code texts entries = code (fun () -> read (small_limits texts entries)) in
      ok (name ^ ": the limits of a build") (code size 2 = "ok" && code (size - 1) 2 = "too-many-files" && code size 1 = "too-many-files"))
    ways;
  let asked = ref [] and listed = ref 0 in
  let counted =
    {
      entries = (fun ~limit -> listed := limit; Some (List.map fst files));
      read = (fun ~limit n -> asked := (n, limit) :: !asked; (files_tree files).read ~limit n);
    }
  in
  let texts = String.length (manifest 0) + 5 in
  let c = code (fun () -> read_tree ~limits:(small_limits texts 2) ~display:"p" counted) in
  ok "a tree is asked for no more than the build may read"
    (c = "too-many-files" && !listed = 2
    && List.rev !asked = [ ("package.haus", texts); ("schema.haus", 5) ]);

  (* the entries of the directories an import is looked up in *)
  sub "wide"; sub "wide/sub";
  for i = 1 to 30 do write (Printf.sprintf "wide/sub/%d" i) "" done;
  write "wide/a.schema.haus" "import ./sub/x (X)\ntype Root = X";
  write "wide/sub/x.schema.haus" "type X = Int";
  let wide n = code (build ~limits:{ default_limits with listed_entries = n } "wide/a.schema.haus") in
  ok "the entries of the directories listed count together" (wide 33 = "ok" && wide 32 = "too-many-files" && wide 1 = "too-many-files");
  ok "a directory is listed no further than the entry over the limit"
    (Option.map List.length (list_dir ~limit:10 (at "wide/sub")) = Some 11);

  (* the number of schema files: after the checks of the path, before the
     file is opened (core §13.3, packages.relative.check-order) *)
  sub "many"; sub "many/p"; sub "many/dir.schema.haus";
  for i = 0 to 254 do write (Printf.sprintf "many/f%d.schema.haus" i) (Printf.sprintf "type T%d = Int\ntype U%d = Int" i i) done;
  write "many/late.schema.haus" "type L = Int";
  write "many/large.schema.haus" (String.make (mib + 1) ' ');
  write "many/p/package.haus" (manifest 0);
  write "many/p/x.schema.haus" "type X = Int";
  let one = { no_packages with direct = [ small ] } in
  List.iter
    (fun (import, want) ->
      write "many/a.schema.haus" ("import std/uuid (Uuid)\n" ^ imports 255 ^ import ^ "\ntype Root = Uuid");
      let got = code (build ~given:one "many/a.schema.haus") in
      ok (Printf.sprintf "%s after 256 files: %s, not %s" import want got) (got = want))
    [
      ("import ./f0 (U0)", "ok");
      ("import ./late (L)", "too-many-files");
      ("import ./dir (L)", "too-many-files");
      ("import ./large (L)", "too-many-files");
      ("import @acme/p0 (T)", "too-many-files");
      ("import ../late (L)", "import-outside-root");
      ("import ./missing (L)", "import-not-found");
      ("import ./p/x (X)", "package-path");
    ];

  (* R8 distinct default host types (private string, strict exact-spelling constructors) *)
  ok "Host.Decimal accepts exact normalized spellings"
    (Result.is_ok (Host.Decimal.make "19.90")
    && Result.is_ok (Host.Decimal.make "-0")
    && Result.is_ok (Host.Decimal.make "1e5")
    && Result.is_ok (Host.Decimal.make "1e-5")
    && Result.is_ok (Host.Decimal.make "1e0"));
  ok "Host.Decimal rejects non-normalized spellings without normalising"
    (Result.is_error (Host.Decimal.make "1E+05")
    && Result.is_error (Host.Decimal.make "1E5")
    && Result.is_error (Host.Decimal.make "1e+5")
    && Result.is_error (Host.Decimal.make "1e05")
    && Result.is_error (Host.Decimal.make "1e-0")
    && Result.is_error (Host.Decimal.make "1_000")
    && Result.is_error (Host.Decimal.make "0xFF")
    && Result.is_error (Host.Decimal.make "0b101")
    && Result.is_error (Host.Decimal.make "01")
    && Result.is_error (Host.Decimal.make ""));
  ok "Host.Decimal preserves scale and -0 in equality and coerces to string"
    (let a = Host.Decimal.make_exn "19.90" and b = Host.Decimal.make_exn "19.9" in
     not (Host.Decimal.equal a b) && (a :> string) = "19.90");
  ok "Host std/time strict constructors"
    (Result.is_ok (Host.Date.make "0000-02-29")
    && Result.is_error (Host.Date.make "2026-02-29")
    && Result.is_error (Host.Date.make "20261109")
    && Result.is_ok (Host.Time.make "14:30:00.250")
    && Result.is_error (Host.Time.make "23:59:60")
    && Result.is_ok (Host.DateTime.make "2026-11-09T14:30:00")
    && Result.is_error (Host.DateTime.make "2026-11-09t14:30:00")
    && Result.is_ok (Host.Instant.make "2026-11-09T14:30:00+00:00")
    && Result.is_error (Host.Instant.make "2026-11-09T14:30:00-00:00")
    && Result.is_ok (Host.ZonedDateTime.make "2027-03-29T10:00:00+01:00[Foo/Bar]")
    && Result.is_error (Host.ZonedDateTime.make "2024-01-01T00:00:00Z[Z]")
    && Result.is_ok (Host.Duration.make "PT0.000S")
    && Result.is_error (Host.Duration.make "-PT0S")
    && Result.is_ok (Host.YearMonth.make "0000-01")
    && Result.is_error (Host.YearMonth.make "2026-13")
    && Result.is_ok (Host.TimeZone.make "Foo/Bar")
    && Result.is_error (Host.TimeZone.make "Z"));
  ok "Host.Uuid accepts lowercase RFC 9562 only"
    (Result.is_ok (Host.Uuid.make "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")
    && Result.is_error (Host.Uuid.make "0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57")
    && Result.is_error (Host.Uuid.make "{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}")
    && Result.is_error (Host.Uuid.make ""));

  (* CVE-2026-18401 / 68494: 1-byte chunked streaming numbers respect limits *)
  (let lim = Limits.make ~max_text_length:32 ~max_number_length:10 () in
   let r = Stream.create ~limits:lim () in
   let fed = ref 0 and err = ref "" in
   (try
      for _ = 1 to 500 do
        incr fed;
        Stream.push r "9" ignore
      done
    with Error.Haus_error e -> err := e.code);
   ok "CVE-2026-18401: 1-byte chunked unterminated digits fail promptly" (!err = "text-too-long" && !fed <= 34);
   let num_lim = Limits.make ~max_text_length:1000 ~max_number_length:10 () in
   List.iter (fun text ->
     let sr = Stream.create ~limits:num_lim () in
     let c = code (fun () ->
       String.iter (fun ch -> Stream.push sr (String.make 1 ch) ignore) text;
       Stream.finish sr ignore) in
     ok ("CVE-2026-68494: 1-byte chunked number " ^ text) (c = "number-too-long"))
     ["99999999999,"; "99999999999"; "0xfffffffffff,"]);

  (* CVE-2026-89425: 1 MiB duplicate key keeps error message bounded *)
  (let huge = String.make 1_000_000 'a' in
   let text = "{ " ^ huge ^ ": 1, " ^ huge ^ ": 2 }" in
   let res =
     match Parser.parse text with
     | _ -> false
     | exception Error.Haus_error e -> e.code = "duplicate-key" && String.length e.message < 512
   in
   ok "CVE-2026-89425: 1 MiB duplicate key error is bounded" res);

  Printf.printf "unit: %d passed, %d failed\n" !passed !failures;
  if !failures > 0 then exit 1

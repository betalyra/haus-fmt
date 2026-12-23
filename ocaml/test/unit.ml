(* Unit tests for what the conformance suites don't cover: values built in
   code, writer limits, depth, the node limit, hashing details, options. *)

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

let num = Value.number
let n = num "1"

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
  ok "string of 16 Mi + 1 characters refused" (code (fun () -> Value.string (String.make ((16 * 1024 * 1024) + 1) 'a')) = "string-too-long");
  ok "bytes of 8 Mi + 1 refused" (code (fun () -> Value.bytes (String.make ((8 * 1024 * 1024) + 1) 'a')) = "string-too-long");
  ok "size of T { a: 1 } is 3" (Value.size (Value.variant "T" [ Value.record [ ("a", n) ] ]) = 3);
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

  (* writer limits (spec §11) *)
  (* a value parsed with larger limits keeps them; a writer with the
     default limits refuses it *)
  let large = Limits.make ~max_number_length:3000 ~max_exponent:100_000 () in
  let big = Parser.parse ~limits:large (String.make 1001 '7') in
  ok "1001 digits: canonical fine" (String.length (Canonical.canonical big) = 1001);
  ok "1001 digits: writer refuses" (code (fun () -> Layout.write Layout.Compact big) = "number-too-long");
  ok "1000 digits written" (code (fun () -> Layout.write Layout.Compact (num (String.make 1000 '7'))) = "ok");
  ok "hex 900 digits normalized past limit"
    (code (fun () -> Layout.write Layout.Compact (Parser.parse ~limits:large ("0x" ^ String.make 900 'f'))) = "number-too-long");
  ok "1e9999 writer refuses" (code (fun () -> Layout.write Layout.Compact (Parser.parse ~limits:large "1e9999")) = "exponent-too-large");
  ok "1e6144 written" (code (fun () -> Layout.write Layout.Compact (num "1e6144")) = "ok");
  ok "error at $" (place (fun () -> Layout.write Layout.Compact big) = Some (Error.Path "$"));
  ok "error at $[1]" (place (fun () -> Layout.write_all Layout.Compact [ n; big ]) = Some (Error.Path "$[1]"));
  ok "error at $[0] alone" (place (fun () -> Layout.write_all Layout.Compact [ big ]) = Some (Error.Path "$[0]"));
  let rec nest k v = if k = 0 then v else nest (k - 1) (Value.array [ v ]) in
  ok "depth 256 written" (code (fun () -> Layout.write Layout.Pretty (nest 256 n)) = "ok");
  ok "depth 257 refused" (code (fun () -> Layout.write Layout.Compact (nest 257 n)) = "nesting-too-deep");
  let rec nest_payload k v = if k = 0 then v else nest_payload (k - 1) (Value.variant "S" [ Value.record [ ("a", v) ] ]) in
  ok "record payloads: one level each (256)" (code (fun () -> Layout.write Layout.Compact (nest_payload 256 n)) = "ok");
  ok "record payloads: 257 refused" (code (fun () -> Layout.write Layout.Compact (nest_payload 257 n)) = "nesting-too-deep");
  ok "empty array is a level" (code (fun () -> Layout.write Layout.Compact (nest 256 (Value.array []))) = "nesting-too-deep");

  (* the node limit: a value whose arrays share each other *)
  let rec dag k v = if k = 0 then v else dag (k - 1) (Value.array [ v; v ]) in
  let c, t = timed (fun () -> code (fun () -> dag 40 n)) in
  ok "DAG: the first array over 64 Mi values is refused where it is built" (c = "too-many-nodes" && t < 0.1);
  ok "DAG: 2^26 - 1 values built" (code (fun () -> dag 25 n) = "ok" && Value.size (dag 25 n) = (1 lsl 26) - 1);
  let d = dag 20 n in
  ok "DAG canonical too-many-nodes" (code (fun () -> Canonical.canonical ~max_nodes:1_000_000 d) = "too-many-nodes");
  ok "DAG writer too-many-nodes" (code (fun () -> Layout.write ~limits:(Limits.make ~max_nodes:1000 ()) Layout.Compact d) = "too-many-nodes");
  ok "DAG hash_all at $[0]" (place (fun () -> Canonical.hash_all ~max_nodes:100 [ d ]) = Some (Error.Path "$[0]"));
  ok "T { a: 1 } is 3 values" (code (fun () -> Canonical.canonical ~max_nodes:3 (Value.variant "T" [ Value.record [ ("a", n) ] ])) = "ok"
                              && code (fun () -> Canonical.canonical ~max_nodes:2 (Value.variant "T" [ Value.record [ ("a", n) ] ])) = "too-many-nodes");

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
  ok "hex limit 829" (Limits.hex_digits Limits.default = 829);
  ok "negative indent rejected" (match Layout.options ~indent:(-1) () with _ -> false | exception Invalid_argument _ -> true);
  let lim = Limits.make ~max_depth:Limits.max_supported_depth () in
  let text = String.make Limits.max_supported_depth '[' ^ String.make Limits.max_supported_depth ']' in
  ok "parse at the maximum supported depth" (code (fun () -> Parser.parse ~limits:lim text) = "ok");
  ok "configured depth 3" (code (fun () -> Parser.parse ~limits:(Limits.make ~max_depth:3 ()) "[[[[1]]]]") = "nesting-too-deep");
  ok "configured string limit" (code (fun () -> Parser.parse ~limits:(Limits.make ~max_string_length:3 ()) "\"abcd\"") = "string-too-long");
  ok "configured key limit" (code (fun () -> Parser.parse ~limits:(Limits.make ~max_string_length:3 ()) "{ abcd: 1 }") = "key-too-long");
  ok "configured tag limit" (code (fun () -> Parser.parse ~limits:(Limits.make ~max_string_length:3 ()) "Abcd") = "tag-too-long");
  let l20 = Limits.make ~max_number_length:20 () in
  ok "number limit 20: hex limit 15" (Limits.hex_digits l20 = 15
                                     && code (fun () -> Parser.parse ~limits:l20 ("0x" ^ String.make 15 'f')) = "ok"
                                     && code (fun () -> Parser.parse ~limits:l20 ("0x" ^ String.make 16 'f')) = "number-too-long");
  let feed r parts = let vs = List.concat_map (Stream.push r) parts in vs @ Stream.finish r in

  (* the stream reader: strict mode and one value at a time *)
  let r = Stream.create ~strict:true () in
  let got = Stream.push r "1, [2" in
  ok "stream gives completed values" (List.length got = 1);
  ok "stream strict truncated" (code (fun () -> feed r [ "]" ]) = "stream-truncated");
  ok "stream BOM then BOM is a mistake" (code (fun () -> feed (Stream.create ()) [ "\xef\xbb"; "\xbf\xef\xbb\xbf1" ]) = "expected-value");
  ok "#haus after a comma" (code (fun () -> Stream.read_chunks "1,#haus 2" [ 1 ]) = "expected-value");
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
  let stream = Layout.options ~stream:true () in
  ok "write_all one value" (Layout.write_all Layout.Compact [ n ] = "1\n");
  List.iter
    (fun (style, name) ->
      ok ("write_all stream, one value, " ^ name) (Layout.write_all ~options:stream style [ n ] = "1,\n");
      ok ("write_all stream, none, " ^ name) (Layout.write_all ~options:stream style [] = "");
      ok ("format stream, one item, " ^ name) (Layout.format ~options:stream style "1 // c" = (if style = Layout.Pretty then "1, // c\n" else "1,\n")))
    [ (Layout.Pretty, "pretty"); (Layout.Compact, "compact"); (Layout.Minimised, "minimised") ];
  ok "hex limit 0 for a number limit of 0" (Limits.hex_digits (Limits.make ~max_number_length:0 ()) = 0);

  (* decoding: the caps of a check, messages, encoding a DAG (spec §7, §9.8, §14) *)
  let sc = Schema.check_text "type M = Map Int\ntype O = { a?: Int }\ntype V = closed < A >" in
  let def n = Option.get (Schema.find sc n) in
  let many_bad = "{" ^ String.concat "," (List.init 1000 (fun i -> Printf.sprintf "k%d: \"x\"" i)) ^ "}" in
  let issues = Decode.read_text ~first:false ~hints:true (def "M") many_bad (fun _ _ -> ()) in
  let errs = List.length (List.filter (function Decode.Err _ -> true | _ -> false) issues) in
  ok "check: stops after 100 errors and says so"
    (errs = 100 && List.exists (function Decode.Stopped _ -> true | _ -> false) issues);
  let many_hints = "{" ^ String.concat "," (List.init 1000 (fun i -> Printf.sprintf "k%d: 1" i)) ^ "}" in
  let issues = Decode.read_text ~first:false ~hints:true (def "O") many_hints (fun _ _ -> ()) in
  ok "check: 100 hints, the others counted"
    (List.length (List.filter (function Decode.Hint _ -> true | _ -> false) issues) = 100
    && List.mem (Decode.Stopped "900 more hints not shown") issues);
  let long_tag = "T" ^ String.make 100_000 'x' in
  (match Decode.decode_value (def "V") (Value.variant long_tag []) with
  | Error e -> ok "decode: a tag in a message is quoted" (e.code = "unknown-tag" && String.length e.message < 120)
  | Ok _ -> ok "decode: a tag in a message is quoted" false);
  let rec ddag k v = if k = 0 then v else ddag (k - 1) (Decode.Arr [ v; v ]) in
  ok "encode: a decoded tree that shares parts is counted (too-many-nodes)"
    (match Decode.encode ~limits:(Limits.make ~max_nodes:1000 ()) (ddag 60 (Decode.Int "1")) with
    | _ -> false
    | exception Decode.Failed e -> e.code = "too-many-nodes" && e.path = "$");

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
  let c, t = timed (fun () -> String.length (Error.quote long)) in
  ok "quote: constant cost on 50 MB" (c = 42 && t < 0.01);

  (* the load cost of a schema (rules.md §7.8): one budget for every file *)
  let p1024 = {|pattern p = "a"*255 "b"*255 "c"*255 "d"*255 "e"*4|} in
  let uses k = String.concat ",\n" (List.init k (fun i -> Printf.sprintf "    s is p otherwise \"m%d\"" i)) in
  let file ~name k = Printf.sprintf "%s\ntype %s = closed < %s String >\n  by \"test\"\n  where %s(s):\n%s\n  ok %s(\"a\")\n  bad %s(\"b\")\n" p1024 name name name (uses k) name name in
  let dir = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "haus-ocaml-unit-%d-%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday ()))) in
  Unix.mkdir dir 0o755;
  let write name text = Out_channel.with_open_bin (Filename.concat dir name) (fun oc -> output_string oc text) in
  (* each file: its definition and 3 uses, 4 × 2,099,206 = 8,396,824; both 16,793,648 *)
  write "b.schema.haus" (file ~name:"B" 3);
  write "a.schema.haus" ("import ./b (B)\n" ^ file ~name:"A" 3);
  write "alone.schema.haus" (file ~name:"A" 3);
  let compile f = code (fun () -> Packages.compile (Packages.Entry { file = Filename.concat dir f; root = None })) in
  ok "load cost: one file under the budget loads" (compile "alone.schema.haus" = "ok" && compile "b.schema.haus" = "ok");
  ok "load cost: two files together over 2^24 are rule-too-large" (compile "a.schema.haus" = "rule-too-large");
  (* a standard module's patterns count too: std/time costs 75,543; p costs 2,099,206, q (1016 positions, 2037 nodes) 2,066,549 *)
  let q = {|pattern q = "a"*255 "b"*255 "c"*255 "d"*251|} in
  let with_q = Printf.sprintf "%s\n%s\ntype T = closed < T String >\n  by \"test\"\n  where T(s):\n%s,\n    s is q otherwise \"q\"\n  ok T(\"a\")\n  bad T(\"b\")\n" p1024 q (uses 5) in
  ok "load cost: p and 5 uses, q and 1 use, 16,728,334, load"
    (match Schema.check_text with_q with
    | _ -> true
    | exception Error.Haus_error e -> print_endline (Error.to_string e); false);
  ok "load cost: with std/time (75,543) over 2^24"
    (code (fun () -> Schema.check_text ("import std/time (Date)\n" ^ with_q)) = "rule-too-large");
  ok "load cost of std/time is 75,543 and of std/uuid 3,790"
    (List.assoc_opt "time" !Schema.std_costs = Some 75_543 && List.assoc_opt "uuid" !Schema.std_costs = Some 3_790);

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
  write "bad name.schema.haus" "type Root = Int";
  ok "an entry name that isn't a path name is import-not-found"
    (code (fun () -> entry "bad name.schema.haus") = "import-not-found");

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

  Printf.printf "unit: %d passed, %d failed\n" !passed !failures;
  if !failures > 0 then exit 1

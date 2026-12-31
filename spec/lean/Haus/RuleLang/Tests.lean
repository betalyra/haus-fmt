import Haus.RuleLang.Whole

/-!
# Hand-written cases

The draft's examples, the corners its spike results decided, and the rules
of the live schemas (std/time, std/uuid, the official packages), run at
build time (`#guard`). `loads src` is the load verdict (`ok` or the error
code); `verdict src type s` checks `type(s)` and gives `ok` or the message.
-/

namespace Haus.RuleLang.Tests
open Haus

def loads (src : String) : String :=
  match load src.toList with
  | .ok _ => "ok"
  | .error e => e.code.name

def verdict (src type s : String) : String :=
  match load src.toList with
  | .ok R => (checkCase R type [.text s]).getD "ok"
  | .error e => s!"load {e.code.name}: {e.reason}"

/-- A rules file with one type `T` whose clause is `where T(s): CONDS`. -/
def withRule (defs conds : String) : String :=
  defs ++ "\ntype T = closed < T String >\n  by \"test\"\n  where T(s): " ++ conds ++ "\n  ok T(\"a\")\n  bad T(\"b\")\n"

def isOk (defs conds : String) : String := loads (withRule defs conds)

/-! ## The draft's std/time sketch, verbatim (examples added; the live file is further down) -/

def time : String := "
fn leap(y) = y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)
fn days_in(y, m) = if m == 2 then (if leap(y) then 29 else 28)
                   else if m in { 4, 6, 9, 11 } then 30 else 31

pattern date = {year: digit*4 in 0..9999} \"-\" {month: digit*2 in 1..12} \"-\" {day: digit*2 in 1..31}
  where day in 1..days_in(year, month)              otherwise \"the month has no such day\"
pattern clock = {hour: digit*2 in 0..23} \":\" {minute: digit*2 in 0..59} \":\" {second: digit*2 in 0..59}
                (\".\" digit*1..9)?
pattern num_offset = {sign: \"+\" | \"-\"} {hours: digit*2 in 0..23} \":\" {minutes: digit*2 in 0..59}
  where not (sign == \"-\" and hours == 0 and minutes == 0)   otherwise \"write Z, not -00:00\"
pattern offset = \"Z\" | num_offset

pattern zone_char = alnum | \".\" | \"_\" | \"+\" | \"-\"
pattern no_dot    = alnum | \"_\" | \"+\" | \"-\"
pattern zone_part = no_dot zone_char* | \".\" (no_dot zone_char* | \".\" zone_char zone_char*)   // not \".\" or \"..\"
pattern zone_name = {name: alpha zone_char* (\"/\" zone_part)*}
  where len(name) <= 255, name != \"Z\", name != \"z\"
pattern zone = zone_name | num_offset

type Date          = closed < Date String >    by \"x\" where Date(s): s is date otherwise \"no date\"   ok Date(\"2024-02-29\") bad Date(\"2025-02-29\")
type Time          = closed < Time String >    by \"x\" where Time(s): s is clock otherwise \"no time\"   ok Time(\"00:00:00\") bad Time(\"24:00:00\")
type DateTime      = closed < DateTime String > by \"x\" where DateTime(s): s is date \"T\" clock  ok DateTime(\"2024-02-29T00:00:00\") bad DateTime(\"x\")
type Instant       = closed < Instant String > by \"x\" where Instant(s): s is date \"T\" clock offset  ok Instant(\"2024-02-29T00:00:00Z\") bad Instant(\"x\")
type ZonedDateTime = closed < ZonedDateTime String > by \"x\"
  where ZonedDateTime(s): s is date \"T\" clock offset \"[\" zone \"]\"
  ok ZonedDateTime(\"2024-02-29T00:00:00Z[Europe/Lisbon]\") bad ZonedDateTime(\"x\")
type YearMonth     = closed < YearMonth String > by \"x\"
  where YearMonth(s): s is digit*4 \"-\" {month: digit*2 in 1..12}
  ok YearMonth(\"2024-02\") bad YearMonth(\"2024-13\")
type TimeZone      = closed < TimeZone String >  by \"x\" where TimeZone(s): s is zone  ok TimeZone(\"UTC\") bad TimeZone(\"Z\")

pattern count = \"1\"..\"9\" digit*0..15                  // a whole number: not zero, no leading zero
pattern part_of_a_second = \"0.\" {digits: \"0\"* \"1\"..\"9\" digit*}
  where len(digits) <= 9

type Duration = closed < Duration String > by \"x\"
  where Duration(s):
    s is {zero: \"PT0\" (\".\" \"0\"*1..9)? \"S\"}             // the zero duration, alone
       | \"-\"? \"P\" ({years:  count in 1..4294967295} \"Y\")?
                  ({months: count in 1..4294967295} \"M\")?
                  ({weeks:  count in 1..4294967295} \"W\")?
                  ({days:   count in 1..9007199254740991 div 86400} \"D\")?
         ({t: \"T\"} ({hours:   count in 1..9007199254740991 div 3600} \"H\")?
                   ({minutes: count in 1..9007199254740991 div 60} \"M\")?
                   (({seconds: count in 1..9007199254740991} (\".\" digit*1..9)?
                     | {fraction: part_of_a_second}) \"S\")?)? otherwise \"no duration\",
    has(zero) or has(years) or has(months) or has(weeks) or has(days)
      or has(hours) or has(minutes) or has(seconds) or has(fraction)
                                                       otherwise \"a duration has at least one part\",
    not has(t) or has(hours) or has(minutes) or has(seconds) or has(fraction)
                                                       otherwise \"T is followed by a time part\",
    (days ?? 0) * 86400 + (hours ?? 0) * 3600 + (minutes ?? 0) * 60 + (seconds ?? 0)
      <= 9007199254740991                              otherwise \"days and time together are below 2^53 seconds\"
  ok Duration(\"PT0S\") bad Duration(\"P\")
"

#guard loads time == "ok"
#guard verdict time "Date" "2024-02-29" == "ok"
#guard verdict time "Date" "2025-02-29" == "the month has no such day"
#guard verdict time "Date" "2025-13-01" == "no date"
#guard verdict time "Date" "2025-1-01" == "longer than 10 characters" || verdict time "Date" "2025-1-01" == "no date"
#guard verdict time "Date" "2025-01-011" == "longer than 10 characters"
#guard verdict time "Time" "23:59:59.123456789" == "ok"
#guard verdict time "Instant" "2024-02-29T00:00:00-00:00" == "write Z, not -00:00"
#guard verdict time "Instant" "2024-02-29T00:00:00+00:00" == "ok"
#guard verdict time "TimeZone" "Europe/Lisbon" == "ok"
#guard verdict time "TimeZone" "Z" == "a condition does not hold"
#guard verdict time "TimeZone" "+01:00" == "ok"
#guard verdict time "TimeZone" (String.ofList (List.replicate 300 'a')) == "longer than 255 characters"
#guard verdict time "ZonedDateTime" "2024-02-29T00:00:00Z[Europe/Lisbon]" == "ok"
#guard verdict time "Duration" "PT0S" == "ok"
#guard verdict time "Duration" "PT0.000S" == "ok"
#guard verdict time "Duration" "P" == "a duration has at least one part"
#guard verdict time "Duration" "PT" == "a duration has at least one part"
#guard verdict time "Duration" "P1DT" == "T is followed by a time part"
#guard verdict time "Duration" "P1Y2M3W4DT5H6M7.5S" == "ok"
#guard verdict time "Duration" "PT0.5S" == "ok"
#guard verdict time "Duration" "PT0.0000000001S" == "no duration"
#guard verdict time "Duration" "P104249991374D" == "ok"
#guard verdict time "Duration" "P104249991375D" == "no duration"
#guard verdict time "Duration" "P104249991374DT27391S" == "ok"
#guard verdict time "Duration" "P104249991374DT27392S" == "days and time together are below 2^53 seconds"
#guard verdict time "YearMonth" "2024-13" == "a capture is out of its range"
#guard verdict time "YearMonth" "2024-1x" == "does not match"
#guard verdict time "Nope" "x" == "not a type of these rules"

/-! ## The live schemas: std/time, std/uuid and the official packages

The files the bindings read, with their rules (`Haus.Time.Check` and
`Haus.Packages` read them too). Each loads, and every example of its rules
holds: an `ok` one decodes with every rule, a `bad` one doesn't (rules.md
§10: a check runs the examples, a compile doesn't). Lake doesn't see the
files `include_str` reads: after changing one, rebuild this module. -/

def liveTime : String := include_str "../../../std/time.schema.haus"
def liveUuid : String := include_str "../../../std/uuid.schema.haus"
def liveMoney : String := include_str "../../../../extensions/money/schema.haus"
def liveGeo : String := include_str "../../../../extensions/geo/schema.haus"
def liveNet : String := include_str "../../../../extensions/net/schema.haus"

/-- Whether every example of every rule of `src` holds: an `ok` one decodes with every rule, a `bad` one doesn't. -/
def examplesHold (src : String) : Bool :=
  match load src.toList, parseFile src.toList with
  | .ok R, .ok ds => ds.all fun
    | .type n _ _ (some r) => r.examples.all fun e => (checkValueWhole R ds n e.value == .ok) == e.ok
    | _ => true
  | _, _ => false

#guard [liveTime, liveUuid, liveMoney, liveGeo, liveNet].all (loads · == "ok")
#guard [liveTime, liveUuid, liveMoney, liveGeo, liveNet].all examplesHold
-- An example that doesn't hold is noticed.
#guard !examplesHold (liveUuid.replace "ok  Uuid(\"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57\")" "ok  Uuid(\"0000\")")

-- The messages of the live rules.
#guard verdict liveTime "Date" "2025-02-29" == "the month has no such day"
#guard verdict liveTime "Date" "2025-13-01" == "not a date YYYY-MM-DD (month 01-12, day 01-31)"
#guard verdict liveTime "Instant" "2024-02-29T00:00:00-00:00" == "the offset zero is Z or +00:00, not -00:00"
#guard verdict liveTime "TimeZone" "Z" == "Z is the offset letter, not a zone name"
#guard verdict liveTime "TimeZone" (String.ofList (List.replicate 256 'a')) == "longer than 255 characters"
#guard verdict liveTime "Duration" "PT" == "a duration has at least one component"
#guard verdict liveTime "Duration" "P1DT" == "T is followed by hours, minutes or seconds"
#guard verdict liveTime "Duration" "P104249991374DT27392S" == "days and time together are 2^53 seconds or more"
#guard verdict liveUuid "Uuid" "0190C7A8-5b6e-7d3f-9a41-6c2e8f1b0d57" == "not a UUID: 8-4-4-4-12 lowercase hexadecimal digits"
#guard verdict liveUuid "Uuid" "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d571" == "longer than 36 characters"
#guard (load liveMoney.toList).toOption.map (checkTag · "Currency" "Eur") ==
  some (some "a currency is three capital letters A-Z, without payload")
#guard (load liveGeo.toList).toOption.map (fun R => checkWhole R ((parseFile liveGeo.toList).toOption.getD []) "BBox"
  "BBox(LatLng(10, 0), LatLng(0, 1))") == some (.no "the south edge is north of the north edge")
#guard (load liveGeo.toList).toOption.map (fun R => checkWhole R ((parseFile liveGeo.toList).toOption.getD []) "BBox"
  "BBox(LatLng(91, 0), LatLng(92, 1))") == some (.at "$[0]" "the latitude is not between -90 and 90")
#guard verdict liveNet "Ipv4" "1.2.3.04" == "not an IPv4 address: four numbers 0-255 without leading zeros, separated by dots"
#guard verdict liveNet "Ipv4" "123.123.123.1234" == "longer than 15 characters"
#guard verdict liveNet "Ipv6" "fe80::1%eth0" == "not an IPv6 address: eight groups of 1-4 hex digits, \"::\" at most once, no zone id"
#guard verdict liveNet "Url" "https://example.org/%zz" == "not an absolute URI (RFC 3986): a scheme, \":\", then only URI characters, with \"%\" and two hex digits for any other"
#guard verdict liveNet "Url" "http:bla" == "ok"
#guard verdict liveNet "HttpUrl" "hTTpS://example.org/" == "ok"
#guard verdict liveNet "HttpUrl" "http:bla" == "not an http or https URL (RFC 9110): \"http://\" or \"https://\", a host (no userinfo), then only URI characters"
#guard verdict liveNet "HttpUrl" "http://user:pass@example.org/" == "not an http or https URL (RFC 9110): \"http://\" or \"https://\", a host (no userinfo), then only URI characters"
#guard verdict liveNet "Email" (String.ofList (List.replicate 65 'a') ++ "@example.org") == "the local part has more than 64 characters"

/-! ## Ambiguity (draft, Compiling step 6, and the spike's corrections) -/

#guard isOk "" "s is (\"\" | \"\")" == "ok"
#guard isOk "" "s is \"a\" (\"\" | \"\")" == "ok"
#guard isOk "" "s is (\"a\"*)*" == "ok"
#guard isOk "" "s is ({x: \"\"} | \"\")" == "rule-invalid"
#guard isOk "" "s is ({a: \"\"} | {b: \"\"}) \"x\"" == "rule-invalid"
#guard isOk "" "s is \"x\" ({a: \"\"} | {b: \"\"})" == "rule-invalid"
#guard isOk "" "s is {c: alpha*}?" == "rule-invalid"
#guard isOk "" "s is {x: \"a\"} (\"b\" | \"b\")" == "rule-invalid"
#guard isOk "" "s is (\"a\"?)*0..2" == "rule-invalid"
#guard isOk "" "s is \"a\"*0..2" == "ok"
#guard isOk "" "s is hex | digit" == "rule-invalid"
#guard isOk "chars hex = digit | \"a\"..\"f\" | \"A\"..\"F\"" "s is hex | \"g\"" == "ok"
#guard isOk "chars hex = digit | \"a\"..\"f\" | \"A\"..\"F\"" "s is hex | digit" == "rule-invalid"
#guard isOk "" "s is digit* digit" == "ok"
#guard isOk "" "s is \"a\"* \"a\"*" == "rule-invalid"

/-! ## Scope and kinds -/

#guard isOk "" "s is {x: \"a\"} | {x: \"b\"}" == "rule-invalid"
#guard isOk "" "s is {x: \"a\"}*" == "rule-invalid"
#guard isOk "" "s is {x: \"a\"}*1" == "rule-invalid"
#guard isOk "" "s is {x: \"a\"}?, x == \"a\"" == "rule-invalid"
#guard isOk "" "s is {x: \"a\"}?, (x ?? \"\") == \"a\"" == "ok"
#guard isOk "" "s is {x: \"a\"}?, not has(x) or x != \"a\"" == "rule-invalid"
#guard isOk "" "s is {d: digit*0..8}, d == 1" == "rule-invalid"
#guard isOk "" "s is {d: digit*1..8 in 0..99999999}, d == 1" == "ok"
#guard isOk "" "s is {d: alpha in 0..9}" == "rule-invalid"
#guard isOk "" "s is {d: digit? in 0..9}" == "rule-invalid"
#guard isOk "" "s is {d: digit*19 in 0..9}" == "rule-too-large"
#guard isOk "" "s is {d: digit*1.. in 0..9}" == "rule-too-large"
#guard isOk "" "s is {d: digit in 5..1}" == "rule-invalid"
#guard isOk "" "s is \"A\"..\"z\"" == "rule-invalid"
#guard isOk "" "s is \"f\"..\"a\"" == "rule-invalid"
#guard isOk "" "s is \"a\"*3..2" == "rule-invalid"
#guard isOk "" "s is \"a\"*256" == "rule-too-large"
#guard isOk "" "s is \"a\"*01" == "schema-syntax"
#guard isOk "" "s is {alnum: \"a\"}" == "schema-syntax"
#guard isOk "" "len == 1" == "schema-syntax"
#guard isOk "" "digit == 3" == "schema-syntax"
#guard isOk "" "len() == 1" == "rule-invalid"
#guard isOk "" "len(s) in {}" == "schema-syntax"
#guard isOk "" "len(s) == 1.5" == "schema-syntax"
#guard isOk "" "len(s) * len(s) == 1" == "rule-invalid"
#guard isOk "" "len(s) div 0 == 1" == "rule-invalid"
#guard isOk "" "len(s) mod 3 == 1, len(s) div 2 >= 0, len(s) * 2 < 9" == "ok"
#guard isOk "" "s == 1" == "rule-invalid"
#guard isOk "" "s < \"a\"" == "rule-invalid"
#guard isOk "" "s in {\"a\", \"b\"}" == "ok"
#guard isOk "fn f(x) = x + 1" "f(len(s)) == 2" == "ok"
#guard isOk "fn f(x) = x + 1" "len(s) == 2" == "rule-invalid"
#guard isOk "fn f(x) = x + 1" "f(s) == 2" == "rule-invalid"
#guard isOk "fn f() = 3" "f() == len(s)" == "ok"
#guard isOk "" "f(1) == 2" == "rule-invalid"
#guard isOk "fn f(x) = f(x)" "len(s) == 2" == "rule-invalid"

/-! ## One kind per parameter, fixed at the first call (rules.md §6.4)

A function's parameters take the kinds of its arguments at its first call,
in source order; every later call passes the same kinds or is
`rule-invalid`. So each body is checked for kinds once. -/

def same : String := "fn same(a, b) = a == b"
#guard isOk same "same(len(s), 3) and same(s, \"abc\")" == "rule-invalid"
#guard isOk same "same(len(s), 3) or same(len(s), 4)" == "ok"
#guard isOk same "same(s, \"abc\"), same(s, \"abd\")" == "ok"
#guard isOk same "same(len(s), 3), same(s, \"abc\")" == "rule-invalid"
-- Through other functions' bodies, at their first calls.
#guard isOk (same ++ "\nfn g(x) = same(x, 1)\nfn h(y) = same(y, \"a\")") "g(len(s)) and h(s)" == "rule-invalid"
#guard isOk (same ++ "\nfn g(x) = same(x, 1)\nfn h(y) = same(y, 2)") "g(len(s)) and h(len(s))" == "ok"
-- An argument to a parameter the body doesn't use fixes its kind too.
#guard isOk "fn k(x) = 1 > 0" "k(len(s)) and k(s)" == "rule-invalid"
#guard isOk "fn k(x) = 1 > 0" "k(len(s)) and k(len(s) + 1)" == "ok"
-- From one definition to the next: a named pattern's condition fixes the kinds for the rule after it.
#guard isOk (same ++ "\npattern p = {x: \"a\"} where same(len(x), 1)") "s is p, same(s, \"a\")" == "rule-invalid"
#guard isOk (same ++ "\npattern p = {x: \"a\"} where same(len(x), 1)") "s is p, same(len(s), 1)" == "ok"
-- An error of the kinds step: before the size step of the same definition.
#guard isOk same "same(len(s), 1), same(s, \"a\"), s is \"a\"*256" == "rule-invalid"
-- Integer binder types are one kind; compared-only number types are each their own.
#guard loads (same ++ "\ntype T = closed < T Int8 UInt32 >\n  by \"t\"\n  where T(a, b): same(a, 1) and same(b, 2)\n  ok T(1, 2)\n  bad T(1, 3)\n") == "ok"
#guard loads ("fn gt(a, b) = a > b\ntype T = closed < T Float64 Float64 Decimal Decimal >\n  by \"t\"\n  where T(a, b, c, d): gt(a, b) and gt(c, d)\n  ok T(2.0, 1.0, 2, 1)\n  bad T(1.0, 2.0, 2, 1)\n") == "rule-invalid"
#guard loads ("fn gt(a, b) = a > b\ntype T = closed < T Float64 Float64 Float64 Float64 >\n  by \"t\"\n  where T(a, b, c, d): gt(a, b) and gt(c, d)\n  ok T(2.0, 1.0, 2.0, 1.0)\n  bad T(1.0, 2.0, 2.0, 1.0)\n") == "ok"

/--
The chain that made a check once per combination of kinds exponential:
`fn f_i(a1, …, ap) = f_(i−1)(a2, a1, a3, …, ap) and f_(i−1)(a2, …, ap, a1)`
(a transposition and a rotation, which reach every order of the arguments).
-/
def reorder (p n : Nat) : String :=
  let ps := ", ".intercalate ((List.range p).map fun i => s!"a{i + 1}")
  let swap := ", ".intercalate (["a2", "a1"] ++ (List.range (p - 2)).map fun i => s!"a{i + 3}")
  let rot := ", ".intercalate ((List.range (p - 1)).map (fun i => s!"a{i + 2}") ++ ["a1"])
  s!"fn f1({ps}) = 1 > 0\n" ++
    String.join ((List.range (n - 1)).map fun i => s!"fn f{i + 2}({ps}) = f{i + 1}({swap}) and f{i + 1}({rot})\n")

/-- `reorder p n` called from a rule on `T(s, x)` with the arguments `args`. -/
def reorderRule (p n : Nat) (args : String) : String :=
  reorder p n ++ "type T = closed < T String Float64 >\n  by \"test\"\n  where T(s, x): f" ++ toString n ++ "(" ++ args ++
    ")\n  ok T(\"a\", 1.0)\n  bad T(\"\", 1.0)\n"

-- Arguments of three kinds: the first reordered call is a kind error, found at once.
#guard loads (reorderRule 9 40 "s, len(s), x, s, len(s), x, s, len(s), x") == "rule-invalid"
#guard loads (reorderRule 12 40 "s, len(s), x, s, len(s), x, s, len(s), x, s, len(s), x") == "rule-invalid"
-- Arguments of one kind: every call agrees, the kinds step passes in one check per body, and the
-- size step rejects the doubling.
#guard loads (reorderRule 9 40 "len(s), len(s), len(s), len(s), len(s), len(s), len(s), len(s), len(s)") ==
  "rule-too-large"
#guard loads (reorderRule 9 5 "len(s), len(s), len(s), len(s), len(s), len(s), len(s), len(s), len(s)") == "ok"

/-! ## Intervals -/

#guard isOk "" "len(s) * 549755813887 > 0" == "ok"
#guard isOk "" "len(s) * 549755813888 > 0" == "rule-invalid"
#guard isOk "" "s is {d: digit*1..18 in 0..999999999999999999}, d + d > 0" == "ok"
#guard isOk "" "s is {d: digit*1..18 in 0..999999999999999999}, d * 10 > 0" == "rule-invalid"
#guard isOk "" "9223372036854775807 > len(s)" == "ok"
#guard isOk "" "9223372036854775808 > len(s)" == "rule-invalid"

/-! ## Place -/

#guard loads "type T = (closed < T String >) by \"x\" where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")" == "rule-invalid"
#guard loads "type T = closed < T String > by \"x\" ok T(\"a\") bad T(\"b\")" == "rule-invalid"
#guard loads "type T = closed < T String > by \"x\" where T(s): s is \"a\" ok T(\"a\")" == "rule-invalid"
#guard loads "type T = closed < T String > by \"x\" where T(s): s is \"a\"" == "schema-syntax"
#guard loads "type T = closed < T String > where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")" == "schema-syntax"
#guard loads "type T = closed < T String > by \"x\" where U(s): s is \"a\" ok T(\"a\") bad T(\"b\")" == "rule-invalid"
#guard loads "type T = closed < T String > by \"x\" where T(s, t): s is \"a\" ok T(\"a\") bad T(\"b\")" == "rule-invalid"
#guard loads "type T = closed < T String > by \"x\" where T(): s is \"a\" ok T(\"a\") bad T(\"b\")" == "schema-syntax"
#guard loads "type T = closed < T String > by \"x\" where T(s): s is \"a\" ok T(\"a\") , bad T(\"b\")" == "schema-syntax"
#guard loads "type T = closed <| T String > by \"x\" where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")" == "ok"
#guard loads "type T = closed < T St|ring > by \"x\" where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")" == "schema-syntax"
#guard loads "type T = closed < T String > by \"x\" where T(s): s is \"a\" ok T(\"a\",) bad T(\"b\")" == "ok"
#guard loads "type T = closed < T String > by \"x\" where T(s): s is \"a\" ok T(1) bad T(\"b\")" == "rule-invalid"
#guard loads "type T = closed < T String > by \"x\" where T(s): s is \"a\" ok T(007) bad T(\"b\")" == "schema-syntax"
#guard loads "type T = closed < T String | Other (Maybe String) > by \"x\" where T(s): s is \"a\" ok T(\"a\") bad T(\"b\") ok Other(Some(\"x\"))" == "ok"
#guard loads "type T = closed < T (Maybe String) > by \"x\" where T(s): len(s) == 1 ok T(None) bad T(None)" == "rule-invalid"

/-! ## Limits and their order -/

/-- `pattern p_1 = "a"`, `pattern p_i = p_(i-1)` up to `n`. -/
def chain (n : Nat) : String :=
  "pattern p1 = \"a\"\n" ++ String.join ((List.range (n - 1)).map fun i => s!"pattern p{i + 2} = p{i + 1}\n")

-- At the definition, nesting is the body's own (the reference level of `s is p` is not
-- counted): `p129`'s body is 128 levels deep and loads, `p130`'s is 129; a use of `p129` is 129.
#guard loads (chain 129) == "ok"
#guard loads (chain 130) == "rule-too-large"
#guard isOk (chain 129) "s is p128" == "ok"
#guard isOk (chain 129) "s is p129" == "rule-too-large"
/-- A named pattern whose body is `"a"` inside `n` groups. -/
def groups (n : Nat) : String :=
  "pattern g = " ++ String.ofList (List.replicate n '(') ++ "\"a\"" ++ String.ofList (List.replicate n ')') ++ "\n"
#guard loads (groups 128) == "ok"
#guard loads (groups 129) == "rule-too-large"
#guard isOk (groups 128) "s is g" == "rule-too-large"
#guard isOk (groups 127) "s is g" == "ok"
/-- `fn f_1(x) = x`, `fn f_i(x) = f_(i-1)(x)`, all called from a rule. -/
def fnChain (n : Nat) : String :=
  "fn f1(x) = x\n" ++ String.join ((List.range (n - 1)).map fun i => s!"fn f{i + 2}(x) = f{i + 1}(x)\n")
#guard isOk (fnChain 128) "f128(1) == len(s)" == "ok"
#guard isOk (fnChain 129) "f129(1) == len(s)" == "rule-too-large"
#guard isOk (fnChain 128) "f128(len(s)) == 1" == "rule-too-large"
/-- `fn f_i(x) = f_(i-1)(x) + f_(i-1)(x)`: 2^40 nodes, never inlined. -/
def doubling (n : Nat) : String :=
  "fn f1(x) = x\n" ++ String.join ((List.range (n - 1)).map fun i => s!"fn f{i + 2}(x) = f{i + 1}(x) + f{i + 1}(x)\n")
#guard isOk (doubling 40) "f40(len(s)) == 1" == "rule-too-large"
#guard isOk (doubling 11) "f11(len(s)) == 1" == "ok"
#guard isOk (doubling 12) "f12(len(s)) == 1" == "rule-too-large"
#guard isOk "" "s is \"a\"*255 \"b\"*255 \"c\"*255 \"d\"*255 \"e\"*4" == "ok"
#guard isOk "" "s is \"a\"*255 \"b\"*255 \"c\"*255 \"d\"*255 \"e\"*5" == "rule-too-large"
#guard isOk "" "s is {x: \"a\"*255 \"b\"}" == "ok"
#guard isOk "" "s is {x: \"a\"*255 \"b\"*2}" == "rule-too-large"
-- An unused named pattern is checked where it is defined: 33 captures are too many.
def caps (n : Nat) : String :=
  "pattern p = " ++ " ".intercalate ((List.range n).map fun i => s!"\{c{i}: \"a\"}")
#guard isOk (caps 32) "len(s) == 1" == "ok"
#guard isOk (caps 33) "len(s) == 1" == "rule-too-large"
#guard isOk (caps 32 ++ " where len(c0) == 1") "len(s) == 1" == "rule-too-large"
-- Unused functions are reported last.
#guard loads "fn f(x) = x\ntype T = closed < T String > by \"x\" where T(s): s is \"a\"*256 ok T(\"a\") bad T(\"b\")" == "rule-too-large"
#guard loads "fn f(x) = x\ntype T = closed < T String > by \"x\" where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")" == "rule-invalid"
-- The whole file is parsed first.
#guard loads (chain 200 ++ "pattern alnum = \"a\"") == "schema-syntax"

/-! ## Length first -/

#guard verdict (withRule "" "s is {c: alpha*} otherwise \"m\", len(c) <= 3 otherwise \"n\"") "T" "abcd" == "longer than 3 characters"
#guard verdict (withRule "" "s is {c: alpha*} otherwise \"m\", len(c) <= 3 otherwise \"n\"") "T" "ab1" == "m"
#guard verdict (withRule "" "s is {c: \"a\"*0} otherwise \"m\"") "T" "a" == "longer than 0 characters"
#guard verdict (withRule "" "s is \"a\"* otherwise \"m\"") "T" "aab" == "m"
#guard verdict (withRule "" "len(s) > 1 otherwise \"short\", s is \"ab\" otherwise \"m\"") "T" "a" == "short"

/-! ## Post-order checks and messages -/

def post : String := withRule "pattern p = {a: digit in 1..5} where a != 3 otherwise \"three\"
pattern q = {b: p} where len(b) == 1" "s is p p otherwise \"m\", s != \"11\" otherwise \"eleven\""
#guard verdict post "T" "39" == "three"
#guard verdict post "T" "93" == "m"
#guard verdict post "T" "12" == "ok"
#guard verdict post "T" "11" == "eleven"
#guard verdict post "T" "123" == "longer than 2 characters"
-- A named pattern's condition without a message has the `is` condition's message.
def post2 : String := withRule "pattern q = {b: digit} where b != \"0\"" "s is q \"-\" q otherwise \"m\""
#guard verdict post2 "T" "1-0" == "m"
#guard verdict post2 "T" "1-1" == "ok"
-- The inner pattern's captures are its own: one pattern used twice.
#guard verdict post2 "T" "0-1" == "m"
-- A marker is a tag: whether the conditions run depends on the reading.
#guard isOk "pattern e = \"\" where 1 == 1" "s is (e | \"\")" == "rule-invalid"
#guard isOk "pattern e = \"\"" "s is (e | \"\")" == "ok"

/-! ## The decisions after phase 1 (draft, "Lean clean room, phase 1") -/

-- A word doesn't directly follow a number (rules.md §3.2).
#guard isOk "" "len(s) in 0..5otherwise \"m5\"" == "schema-syntax"
#guard isOk "" "15 * 2in 4..16" == "schema-syntax"
#guard isOk "" "15 * 2 in 4..36" == "ok"
#guard isOk "" "len(s) == 1and len(s) < 2" == "schema-syntax"
#guard isOk "" "s is {d: digit in 1..9}otherwise \"m\"" == "ok"
#guard isOk "" "s is \"a\"*2otherwise \"m\"" == "schema-syntax"
#guard isOk "pattern x1 = \"a\"" "s is \"b\"*0x1" == "schema-syntax"
#guard verdict (withRule "" "len(s) in 0..5 otherwise \"m5\"") "T" "abcdef" == "m5"
-- Between two parts of a pattern stands a blank or a comment (§3.2), and nowhere else must one.
#guard ["\"a\"\"b\"", "\"a\"digit", "digit\"a\"", "\"a\"?\"b\"", "(\"a\")(\"b\")", "{c: \"a\"}\"b\"", "digit(\"b\")"].all
  fun p => isOk "" ("s is " ++ p) == "schema-syntax"
#guard isOk "" "s is \"a\"/**/\"b\"" == "ok" && isOk "" "s is (\"a\"|\"b\")otherwise \"m\"" == "ok"
-- Still no leading zeros, no `_` at the end, no fraction.
#guard isOk "" "len(s) == 01" == "schema-syntax"
#guard isOk "" "len(s) == 1_" == "schema-syntax"
#guard isOk "" "len(s) == 0x1" == "schema-syntax"

-- The fixed texts.
#guard verdict (withRule "" "s is \"a\"") "T" "b" == "does not match"
#guard verdict (withRule "" "s is {d: digit in 1..5}") "T" "7" == "a capture is out of its range"
#guard verdict (withRule "" "len(s) == 1") "T" "ab" == "a condition does not hold"
#guard verdict (withRule "pattern p = {d: digit} where d != \"0\"" "s is p") "T" "0" == "a condition does not hold"
#guard verdict (withRule "pattern p = {d: digit} where d != \"0\"" "s is p otherwise \"m\"") "T" "0" == "m"
#guard verdict (withRule "" "s is {d: digit in 1..5} otherwise \"m\"") "T" "7" == "m"

-- `closed < >` is a valid shape; a clause can't name a case of it.
#guard loads "type T = closed < >" == "ok"
#guard loads "type T = closed < > by \"x\" where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")" == "rule-invalid"

-- Pattern and character set names can't name a capture or a parameter: one namespace.
#guard isOk "pattern p = \"a\"" "s is {p: \"a\"}" == "schema-syntax"
#guard isOk "chars c = \"a\"" "s is {c: \"a\"}" == "schema-syntax"
#guard isOk "pattern p = \"a\"\nfn f(p) = p" "f(len(s)) == 1" == "schema-syntax"
#guard isOk "pattern p = \"a\"" "s is {q: \"a\"}" == "ok"
-- Functions are in the namespace too, and binders are names like captures and parameters.
#guard isOk "fn f() = 1" "s is {f: \"a\"}, f() == 1" == "schema-syntax"
#guard isOk "fn f() = 1\nfn g(f) = f" "g(f()) == 1" == "schema-syntax"
#guard loads "pattern p0 = \"a\"\ntype T = closed < T String > by \"x\" where T(p0): len(p0) == 1 ok T(\"a\") bad T(\"b\")" == "schema-syntax"
#guard loads "fn f() = 1\ntype T = closed < T String > by \"x\" where T(f): len(f) == f() ok T(\"a\") bad T(\"b\")" == "schema-syntax"
#guard loads "chars c = \"a\"\ntype L = closed < L String >\ntype T = closed < T L > by \"x\" where T(L(c)): c is \"a\" ok T(L(\"a\")) bad T(L(\"b\"))" == "schema-syntax"
-- Against every definition of the file, also one after the use.
#guard loads "type T = closed < T String > by \"x\" where T(p): p is \"a\" ok T(\"a\") bad T(\"b\")\npattern p = \"a\"" == "schema-syntax"
-- A real parse error elsewhere still comes first (it is the same code, so this checks only that it loads no further).
#guard loads "type T = closed < T String > by \"x\" where T(p): p is \"a\" ok T(\"a\") bad T(\"b\")\npattern p = " == "schema-syntax"
-- Type names are another namespace.
#guard loads "type U = closed < U String >\ntype T = closed < T String > by \"x\" where T(s): s is {u: \"a\"} ok T(\"a\") bad T(\"b\")" == "ok"
-- Defined twice: rule-invalid.
#guard isOk "pattern p = \"a\"\nchars p = \"b\"" "len(s) == 1" == "rule-invalid"
#guard loads "type U = String\ntype U = Int" == "rule-invalid"
-- `has` and `??` on a capture that is always present.
#guard isOk "" "s is {x: \"a\"}, has(x), (x ?? \"\") == \"a\"" == "ok"
-- A character set item of more than one character.
#guard isOk "chars c = \"ab\"" "s is c" == "rule-invalid"
-- `chars` is a word (it defines a character set); `class` is an ordinary name.
#guard isOk "" "s is {class: \"a\"}, len(class) == 1" == "ok"
#guard isOk "chars class = \"a\"" "s is class" == "ok"
#guard isOk "" "s is {chars: \"a\"}" == "schema-syntax"
#guard isOk "chars chars = \"a\"" "s is \"a\"" == "schema-syntax"
-- `*` by a literal, optionally negated; `(3)` is not a literal.
#guard isOk "" "len(s) * -3 < 0" == "ok"
#guard isOk "" "len(s) * (3) < 0" == "rule-invalid"
-- Length first: the literal form only.
#guard verdict (withRule "" "s is {c: alpha*} otherwise \"m\", 3 >= len(c) otherwise \"n\"") "T" "abcd" == "n"
#guard verdict (withRule "" "s is {c: alpha*} otherwise \"m\", len(c) <= 3 and 1 == 1 otherwise \"n\"") "T" "abcd" == "n"
#guard verdict (withRule "" "s is {c: alpha*} otherwise \"m\", (len(c) <= 3) otherwise \"n\"") "T" "abcd" == "n"
-- A type with no rule: accepted without a check.
#guard verdict "type U = closed < U Int32 >" "U" "x" == "ok"

/-! ## A negative literal: one node, no nesting level -/

/-- `len(s) + -1 + … + -1 > 0` with `n` terms `-1`: 2 + 2n + 2 nodes (`-1` is one). -/
def minusOnes (n : Nat) : String :=
  "len(s)" ++ String.join (List.replicate n " + -1") ++ " > 0"
#guard isOk "" (minusOnes 2046) == "ok"
#guard isOk "" (minusOnes 2047) == "rule-too-large"
/-- `-x` stays a unary minus: `len(s) + -len(s) + …` counts 1 + 3 per term. -/
def minusLens (n : Nat) : String :=
  "len(s)" ++ String.join (List.replicate n " + -len(s)") ++ " > 0"
-- 2 + 4n + 2 nodes: 1022 terms make 4092, 1023 make 4096, 1024 make 4100.
#guard isOk "" (minusLens 1023) == "ok"
#guard isOk "" (minusLens 1024) == "rule-too-large"
/-- `((…(X)…))` with `n` parentheses. -/
def nested (n : Nat) (x : String) : String :=
  String.ofList (List.replicate n '(') ++ x ++ String.ofList (List.replicate n ')')
/-- `len(s) > ((…(X)…))` with `n` parentheses. -/
def parens (n : Nat) (x : String) : String := "len(s) > " ++ nested n x
#guard isOk "" (parens 128 "-5") == "ok"
#guard isOk "" (parens 127 "-(5)") == "rule-too-large"
#guard isOk "" (parens 126 "-(5)") == "ok"
#guard isOk "" (parens 128 "-len(s)") == "rule-too-large"

/-! ## An argument whose parameter is unused: counted once, as written -/

/-- `f`'s body is 3 nodes, at depth 0; it doesn't use `a`. -/
def unused : String := "fn f(a) = 1 > 0"
/-- An argument of exactly `k ≥ 2` nodes: `len(s) + 1 + …`, or `-len(s) + 1 + …` for odd `k`. -/
def argOf (k : Nat) : String :=
  let (head, rest) := if k % 2 == 0 then ("len(s)", k - 2) else ("-len(s)", k - 3)
  head ++ String.join (List.replicate (rest / 2) " + 1")
-- Nodes: the body's 3 and the argument's, 4093 or 4094.
#guard isOk unused s!"f({argOf 4093})" == "ok"
#guard isOk unused s!"f({argOf 4094})" == "rule-too-large"
-- Nesting: the call's level and the argument's own depth, 127 or 128 parentheses.
#guard isOk unused s!"f({nested 127 "1"})" == "ok"
#guard isOk unused s!"f({nested 128 "1"})" == "rule-too-large"
-- The draft's case: 300 levels of unary minus (`-(` is two) no longer load.
#guard isOk unused ("f(" ++ String.join (List.replicate 150 "-(") ++ "1" ++ String.ofList (List.replicate 150 ')') ++ ")") == "rule-too-large"
-- Passed on, the parameter is used: `g(x) = f(x)` puts `x` one call deep, and
-- `f(x) and f(x)` takes it twice (7 nodes and twice the argument's: 4095, then 4097).
#guard isOk (unused ++ "\nfn g(x) = f(x)") s!"g({nested 126 "1"})" == "ok"
#guard isOk (unused ++ "\nfn g(x) = f(x)") s!"g({nested 127 "1"})" == "rule-too-large"
#guard isOk (unused ++ "\nfn g(x) = f(x) and f(x)") s!"g({argOf 2044})" == "ok"
#guard isOk (unused ++ "\nfn g(x) = f(x) and f(x)") s!"g({argOf 2045})" == "rule-too-large"

/-! ## The Rules chapter (rules.md), after phase 3 -/

-- `pname` excludes `import` (§3.3): a named pattern ends where an import follows, which is an error: imports come first.
#guard loads "pattern p = \"a\"\nimport std/time (Date)\n" == "schema-syntax"
#guard loads "pattern p = \"a\" | \"b\" import std/time (Date)\n" == "schema-syntax"
#guard loads "import std/time (Date)\nimport ./a (B)\npattern p = \"a\"\n" == "ok"

/-- A type named `name`, an open variant, with the tag clause `where tag is PAT otherwise "no code"`. -/
def tagged (defs pat : String) (name : String := "EUR") : String :=
  defs ++ s!"\ntype {name} = < >\n  by \"test\"\n  where tag is {pat} otherwise \"no code\"\n  ok EUR\n  bad Eur\n"

/-- The tag clause checks the type's own name (`checkCase R type []`). -/
def tagVerdict (src type : String) : String :=
  match load src.toList with
  | .ok R => (checkCase R type []).getD "ok"
  | .error e => s!"load {e.code.name}: {e.reason}"

-- A tag clause checks as an `is` does (§4.3): named patterns' conditions, with their messages ...
def codes : String := "pattern code = {c: upper*3} where c != \"XXX\" otherwise \"not XXX\""
#guard tagVerdict (tagged codes "code" "EUR") "EUR" == "ok"
#guard tagVerdict (tagged codes "code" "XXX") "XXX" == "not XXX"
#guard tagVerdict (tagged codes "code" "Eu") "Eu" == "no code"
-- ... and capture ranges, with the clause's message.
#guard tagVerdict (tagged "" "\"X\" {d: digit*2 in 10..20}" "X15") "X15" == "ok"
#guard tagVerdict (tagged "" "\"X\" {d: digit*2 in 10..20}" "X99") "X99" == "no code"
-- Its named patterns' conditions count toward the condition nodes (§7.4): 2 + 2 · 1100 + 2 = 2204 each.
def bigCond : String :=
  "pattern big = {c: upper} where len(c)" ++ String.join (List.replicate 1100 " + -1") ++ " > 0"
#guard loads (tagged bigCond "big upper") == "ok"
#guard loads (tagged bigCond "big big") == "rule-too-large"

/-! ## `import` is not a name (§3.1) -/

#guard loads "pattern import = \"a\"\n" == "schema-syntax"
#guard loads "fn import() = 1\n" == "schema-syntax"
#guard loads "chars import = \"a\"\n" == "schema-syntax"
#guard loads "fn f(import) = 1\n" == "schema-syntax"
#guard isOk "" "s is {import: \"a\"}" == "schema-syntax"
#guard loads "type T = closed < T String >\n  by \"test\"\n  where T(import): len(import) > 0\n  ok T(\"a\")\n  bad T(\"\")\n" == "schema-syntax"
-- A name that only starts with `import` is a name.
#guard isOk "chars importx = \"a\"\npattern imports = importx\nfn import_(x) = x" "s is imports, import_(len(s)) > 0" == "ok"
#guard isOk "" "s is {imports: \"a\"}" == "ok"

/-! ## The batch format's `@TYPE` lines (Appendix A): the tag clause only -/

/-- `@type HEX`: the value without payload whose tag is `tag`, through `type`'s tag clause. -/
def tagOnly (src type tag : String) : String :=
  match load src.toList with
  | .ok R => (checkTag R type tag).getD "ok"
  | .error e => s!"load {e.code.name}: {e.reason}"

-- Any tag, not only the type's name; the pattern, then named patterns' conditions and capture ranges.
#guard tagOnly (tagged codes "code") "EUR" "CHF" == "ok"
#guard tagOnly (tagged codes "code") "EUR" "XXX" == "not XXX"
#guard tagOnly (tagged codes "code") "EUR" "Chf" == "no code"
#guard tagOnly (tagged codes "code") "EUR" "" == "no code"
#guard tagOnly (tagged "" "\"X\" {d: digit*2 in 10..20}") "EUR" "X15" == "ok"
#guard tagOnly (tagged "" "\"X\" {d: digit*2 in 10..20}") "EUR" "X99" == "no code"
-- Without length first: a long tag is matched, not rejected for its length.
#guard tagOnly (tagged "" "upper*3") "EUR" "ABCD" == "no code"
-- A type without a tag clause accepts every tag; a name that isn't a type of the file is rejected.
#guard tagOnly (withRule "" "len(s) > 0") "T" "Anything" == "ok"
#guard tagOnly (withRule "" "len(s) > 0") "T" "" == "ok"
#guard tagOnly (tagged codes "code") "USD" "EUR" == "not a type of these rules"

/-! ## Capture range ends are conditions (rules.md §7.4)

A doubling chain `fn f_i(x) = f_(i−1)(x) + f_(i−1)(x)` (`f_i(0)` has 2^i − 1
nodes) in a range end is counted in the size step and never evaluated when
it is too large: `f60(0)` is `rule-too-large` at once; `f12(0)` with the
lower end is 4096 nodes and loads. -/

def doublingChain (n : Nat) : String :=
  "fn f1(x) = x\n" ++ String.join ((List.range (n - 1)).map fun i => s!"fn f{i + 2}(x) = f{i + 1}(x) + f{i + 1}(x)\n")

def inRange (n : Nat) (pat : String) : String :=
  doublingChain n ++ "type T = closed < T String >\n  by \"test\"\n  where T(s): s is " ++ pat ++ "\n  ok T(\"0\")\n  bad T(\"a\")\n"

#guard loads (inRange 60 "{d: digit in 0..f60(0)}") == "rule-too-large"
#guard loads (inRange 60 "{d: digit in f60(0)..9}") == "rule-too-large"
#guard loads (withRule (doublingChain 60) "f60(len(s)) == 1") == "rule-too-large"
#guard loads (inRange 13 "{d: digit in 0..f13(0)}") == "rule-too-large"
#guard loads (inRange 12 "{d: digit in 0..f12(0)}") == "ok"
#guard verdict (withRule "" "s is {d: digit in 0..len(\"ab\")}") "T" "2" == "ok"
#guard verdict (withRule "" "s is {d: digit in 0..len(\"ab\")}") "T" "3" == "a capture is out of its range"

/-! A type with a rule reaching a type the file doesn't define, directly or
through the types it names, is `rule-invalid` in a runner (Appendix A); one
without a rule doesn't stop the file. -/

#guard loads "type T = closed < T String | U Strig >\n  by \"t\"\n  where T(s): len(s) > 0\n  ok T(\"a\")\n  bad T(\"\")\n" == "rule-invalid"
#guard loads "type X = Strig\ntype T = closed < T String | U X >\n  by \"t\"\n  where T(s): len(s) > 0\n  ok T(\"a\")\n  bad T(\"\")\n" == "rule-invalid"
#guard loads ("type X = Strig\n" ++ withRule "" "len(s) > 0") == "ok"

/-! ## The load cost of a file (rules.md §7.8)

Each `is`, tag clause and named pattern's definition costs `N + P · (P + R)`
(D11); the file's sum is compared with the budget (`LoadEval.budget`,
`loadBudget` = 2²⁴ by default). With a small budget given to the loader:
`"abc"` (4 nodes) costs 4 + 3 · (3 + 3) = 22; `pattern p = "ab"` costs
3 + 2 · (2 + 2) = 11 at its definition and 11 at each use;
`chars c = "a" | "b" | "c".."e"` is one run, so `c*2` (3 nodes) costs
3 + 2 · (2 + 2) = 11; `alnum` is three runs: 1 + 1 · (1 + 3) = 5. -/

/-- The load verdict with the budget `b`. -/
def loadsWith (b : Nat) (src : String) : String :=
  match @load { LoadEval.std with budget := b } src.toList with
  | .ok _ => "ok"
  | .error e => e.code.name

#guard useCost [] (.lit "abc") == 22
#guard loadsWith 22 (withRule "" "s is \"abc\"") == "ok"
#guard loadsWith 21 (withRule "" "s is \"abc\"") == "rule-too-large"
-- A named pattern counts at its definition and at each use.
#guard loadsWith 22 (withRule "pattern p = \"ab\"" "s is p") == "ok"
#guard loadsWith 21 (withRule "pattern p = \"ab\"" "s is p") == "rule-too-large"
#guard loadsWith 33 (withRule "pattern p = \"ab\"" "s is p, s is p") == "ok"
#guard loadsWith 32 (withRule "pattern p = \"ab\"" "s is p, s is p") == "rule-too-large"
-- Unused, it still counts.
#guard loadsWith 11 (withRule "pattern p = \"ab\"" "len(s) > 0") == "ok"
#guard loadsWith 10 (withRule "pattern p = \"ab\"" "len(s) > 0") == "rule-too-large"
-- Sets count their runs after merging: one run here, three in alnum.
#guard (CharSet.merged [(97, 97), (98, 98), (99, 101)]).length == 1
#guard loadsWith 11 (withRule "chars c = \"a\" | \"b\" | \"c\"..\"e\"" "s is c*2") == "ok"
#guard loadsWith 10 (withRule "chars c = \"a\" | \"b\" | \"c\"..\"e\"" "s is c*2") == "rule-too-large"
#guard loadsWith 5 (withRule "" "s is alnum") == "ok"
#guard loadsWith 4 (withRule "" "s is alnum") == "rule-too-large"
-- A `chars` definition is merged where it is defined (§7.8, §9.6): `c_i = c_(i-1) | c_(i-1)`
-- stays 2 runs, so 60 steps load at once (unmerged, c60 would hold 2^61 ranges).
def charsChain (n : Nat) : String :=
  "chars c0 = \"a\" | \"c\"" ++ String.join ((List.range n).map fun i => s!"\nchars c{i+1} = c{i} | c{i}")
#guard (match loadClass [("c", .cls [(97, 97), (99, 99)])] [.name "c", .name "c"] with
  | .ok s => s == [(97, 97), (99, 99)]
  | .error _ => false)
#guard isOk (charsChain 60) "s is c60*" == "ok"
-- A use without positions costs its nodes (§7.8): `""*3` has 1 + 3 · 1 nodes.
#guard useCost [] (.count (.lit "") 3 (some 3)) == 4
-- The 1024-character pattern of §7.8: 2054 nodes, 2054 + 1024 · 2048.
#guard
  let p : Pat := .seq [.count (.lit "a") 255 (some 255), .count (.lit "b") 255 (some 255),
    .count (.lit "c") 255 (some 255), .count (.lit "d") 255 (some 255), .count (.lit "e") 4 (some 4)]
  useCost [] p == 2054 + 1024 * 2048
-- A kind error of the same definition comes first (step 3 before the size step).
#guard loadsWith 1 (withRule "" "s is \"abc\", len(s) == \"x\"") == "rule-invalid"
-- The default budget: the official schemas are far below it.
#guard loads (withRule "" "s is \"abc\"") == "ok"

/-! ## Numbers and texts (rules.md §3.2, §4.1) -/

#guard loads (withRule "" s!"len(s) in \{1, {String.ofList ('1' :: List.replicate 999 '0')}}") == "rule-invalid"
-- A set's numbers fit 64 bits when an integer is looked up in it, a compared-only number is looked up in any (§6.5).
#guard loads (withRule "" "len(s) in {1, -9223372036854775808, 9223372036854775807}") == "ok"
#guard loads (withRule "" "len(s) in {1, 9223372036854775808}") == "rule-invalid"
#guard loads (withRule "" "len(s) in {1, -9223372036854775809}") == "rule-invalid"
#guard loads "type T = closed < T Int >\n  by \"test\"\n  where T(n): n in {1, 9223372036854775808}\n  ok T(1)\n  bad T(2)\n" == "ok"
-- Every text holds a character other than a space, and a clause that a tag clause makes unreachable is an error (§4.1, §4.3).
#guard loads (withRule "" "s is \"a\" otherwise \"\"") == "rule-invalid"
#guard loads "type T = < T String | U >\n  by \"test\"\n  where T(s): s is \"a\"\n  where tag is \"U\"\n  ok U\n  bad V\n" == "rule-invalid"
#guard loads "type T = < T String | U >\n  by \"test\"\n  where tag is \"U\"\n  where U: 1 < 2\n  ok U\n  bad V\n" == "ok"
#guard loads (withRule "" s!"len(s) in \{1, {String.ofList ('1' :: List.replicate 1000 '0')}}") == "number-too-long"
#guard loads (withRule "" "s is \"a\" otherwise \"a\\u{1B}[2J\"") == "rule-invalid"
#guard loads (withRule "" "s is \"a\" otherwise \"a\\u{2028}b\"") == "rule-invalid"
-- `by` holds a character other than a space.
#guard loads ((withRule "" "s is \"a\"").replace "by \"test\"" "by \"\"") == "rule-invalid"
#guard loads ((withRule "" "s is \"a\"").replace "by \"test\"" "by \"  \"") == "rule-invalid"
#guard loads ((withRule "" "s is \"a\"").replace "by \"test\"" "by \" . \"") == "ok"
#guard loads (withRule "" s!"s is \"a\" otherwise \"{String.ofList (List.replicate 512 'm')}\"") == "ok"
#guard loads (withRule "" s!"s is \"a\" otherwise \"{String.ofList (List.replicate 513 'm')}\"") == "rule-too-large"

/-! ## Linear loading (R1-M4): function chains and nested captures

A chain of 3000 functions (`fn f_i(x) = f_(i−1)(x)`) called once, and a
capture nested 3000 deep: both are too deep (128 levels), found in the
size step after the kind step walked them, which now takes linear time
(`kindOf_eq_fast`, `scopePat_eq_fast`). -/

def capNest (n : Nat) : String :=
  String.join ((List.range n).map fun i => s!"\{c{i}: ") ++ "\"a\"" ++ String.ofList (List.replicate n '}')

#guard loads (withRule (fnChain 3000) "f3000(len(s)) > 0") == "rule-too-large"
#guard loads (withRule "" ("s is " ++ capNest 3000)) == "rule-too-large"
#guard loads (withRule (fnChain 100) "f100(len(s)) > 0") == "ok"

end Haus.RuleLang.Tests

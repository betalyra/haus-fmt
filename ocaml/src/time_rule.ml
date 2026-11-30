(* The std/time rule (spec/std/time.md): which strings each type of std/time
   accepts. [check tag s] is [None] when the string is accepted, else the
   reason. *)

let is_digit c = c >= '0' && c <= '9'
let digits s i n = i + n <= String.length s && (let ok = ref true in for k = i to i + n - 1 do if not (is_digit s.[k]) then ok := false done; !ok)
let num s i n = int_of_string (String.sub s i n)

exception Bad of string

let bad m = raise (Bad m)

let leap y = y mod 4 = 0 && (y mod 100 <> 0 || y mod 400 = 0)

let days_in y m =
  match m with
  | 2 -> if leap y then 29 else 28
  | 4 | 6 | 9 | 11 -> 30
  | _ -> 31

(* Each reader takes the string and a position, and returns the position
   after what it read. *)

let year_month s i =
  if not (digits s i 4 && i + 7 <= String.length s && s.[i + 4] = '-' && digits s (i + 5) 2) then bad "expected YYYY-MM";
  let m = num s (i + 5) 2 in
  if m < 1 || m > 12 then bad "no such month";
  i + 7

let date s i =
  let j = year_month s i in
  if not (j + 3 <= String.length s && s.[j] = '-' && digits s (j + 1) 2) then bad "expected YYYY-MM-DD";
  let y = num s i 4 and m = num s (i + 5) 2 and d = num s (j + 1) 2 in
  if d < 1 || d > days_in y m then bad "no such day";
  j + 3

let time s i =
  if not (digits s i 2 && i + 8 <= String.length s && s.[i + 2] = ':' && digits s (i + 3) 2 && s.[i + 5] = ':' && digits s (i + 6) 2)
  then bad "expected hh:mm:ss";
  if num s i 2 > 23 || num s (i + 3) 2 > 59 || num s (i + 6) 2 > 59 then bad "no such time";
  let j = i + 8 in
  if j < String.length s && s.[j] = '.' then begin
    let k = ref (j + 1) in
    while !k < String.length s && is_digit s.[!k] do incr k done;
    let n = !k - j - 1 in
    if n < 1 || n > 9 then bad "a fraction of a second has 1 to 9 digits";
    !k
  end
  else j

let date_time s i =
  let j = date s i in
  if not (j < String.length s && s.[j] = 'T') then bad "expected T between the date and the time";
  time s (j + 1)

(* ±hh:mm *)
let num_offset s i =
  if not (i + 6 <= String.length s && (s.[i] = '+' || s.[i] = '-') && digits s (i + 1) 2 && s.[i + 3] = ':' && digits s (i + 4) 2)
  then bad "expected an offset ±hh:mm";
  if num s (i + 1) 2 > 23 || num s (i + 4) 2 > 59 then bad "no such offset";
  if String.sub s i 6 = "-00:00" then bad "-00:00 is no offset: write Z";
  i + 6

let offset s i = if i < String.length s && s.[i] = 'Z' then i + 1 else num_offset s i

let zone_char c = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || is_digit c || c = '.' || c = '_' || c = '+' || c = '-'

let zone_name z =
  let n = String.length z in
  if n = 0 || n > 255 then bad "a zone name has 1 to 255 characters";
  if z = "Z" || z = "z" then bad "Z is the offset letter, not a zone name";
  let parts = String.split_on_char '/' z in
  List.iteri
    (fun k p ->
      if p = "" || p = "." || p = ".." then bad "a zone name has an empty, . or .. part";
      if not (String.for_all zone_char p) then bad "a zone name has a character it can't have";
      if k = 0 && not ((p.[0] >= 'A' && p.[0] <= 'Z') || (p.[0] >= 'a' && p.[0] <= 'z')) then
        bad "a zone name starts with a letter")
    parts

let zone z = if String.length z > 0 && (z.[0] = '+' || z.[0] = '-') then (if num_offset z 0 <> String.length z then bad "text after an offset") else zone_name z

let two53 = 1 lsl 53
let two32 = 1 lsl 32

let duration s =
  let n = String.length s in
  let i = ref 0 in
  let neg = n > 0 && s.[0] = '-' in
  if neg then incr i;
  if not (!i < n && s.[!i] = 'P') then bad "a duration starts with P";
  incr i;
  (* a number without leading zeros, at most 19 digits read *)
  let number () =
    let st = !i in
    while !i < n && is_digit s.[!i] do incr i done;
    let len = !i - st in
    if len = 0 then None
    else begin
      if len > 1 && s.[st] = '0' then bad "a number with a leading zero";
      Some ((if len > 18 then max_int else int_of_string (String.sub s st len)), String.sub s st len)
    end
  in
  let comps = ref [] in
  let any = ref false in
  let zero_seen = ref false in
  let comp designators =
    (* reads [n X] for the first designator of the list that matches *)
    let rec go ds =
      match ds with
      | [] -> ()
      | _ ->
          let save = !i in
          (match number () with
          | None -> i := save
          | Some (v, txt) ->
              let frac =
                if !i < n && s.[!i] = '.' then begin
                  let st = !i + 1 in
                  i := st;
                  while !i < n && is_digit s.[!i] do incr i done;
                  let f = String.sub s st (!i - st) in
                  if f = "" || String.length f > 9 then bad "a fraction has 1 to 9 digits";
                  Some f
                end
                else None
              in
              if !i >= n then bad "a number without its designator";
              let d = s.[!i] in
              let rec pick = function
                | [] -> bad (Printf.sprintf "unexpected %C in a duration" d)
                | x :: rest -> if x = d then rest else pick rest
              in
              let rest = pick ds in
              if frac <> None && d <> 'S' then bad "a fraction only on seconds";
              incr i;
              any := true;
              let fzero = match frac with None -> true | Some f -> String.for_all (fun c -> c = '0') f in
              if v = 0 && fzero then (zero_seen := true; ignore txt);
              comps := (d, v) :: !comps;
              go rest)
    in
    go designators
  in
  comp [ 'Y'; 'M'; 'W'; 'D' ];
  let date_comps = !comps in
  comps := [];
  let time_part = !i < n && s.[!i] = 'T' in
  if time_part then begin
    incr i;
    let before = !any in
    any := false;
    comp [ 'H'; 'M'; 'S' ];
    if not !any then bad "T is followed by at least one component";
    any := before || !any
  end;
  if !i <> n then bad "unexpected text in a duration";
  if not !any then bad "a duration has at least one component";
  let time_comps = !comps in
  if !zero_seen then begin
    (* the zero duration: PT0S, with a fraction of zeros or none *)
    let zero = date_comps = [] && time_comps = [ ('S', 0) ] in
    if zero && neg then bad "the zero duration has no sign" else if not zero then bad "a component that is zero"
  end;
  let get l c = match List.assoc_opt c l with Some v -> v | None -> 0 in
  List.iter (fun c -> if get date_comps c >= two32 then bad "years, months and weeks are below 2^32") [ 'Y'; 'M'; 'W' ];
  let d = get date_comps 'D' and h = get time_comps 'H' and m = get time_comps 'M' and sec = get time_comps 'S' in
  let term v k = if v > two53 / k + 1 then bad "days and time together are below 2^53 seconds" else v * k in
  let total = term d 86400 + term h 3600 + term m 60 + term sec 1 in
  if total >= two53 then bad "days and time together are below 2^53 seconds"

let whole f s = if f s 0 <> String.length s then bad "unexpected text after the value"

let check (tag : string) (s : string) : string option =
  try
    (match tag with
    | "Date" -> whole date s
    | "Time" -> whole time s
    | "DateTime" -> whole date_time s
    | "Instant" -> whole (fun s i -> offset s (date_time s i)) s
    | "ZonedDateTime" ->
        let j = offset s (date_time s 0) in
        if not (j < String.length s && s.[j] = '[') then bad "a zoned date-time ends with its zone in brackets";
        let close = match String.index_from_opt s j ']' with Some k -> k | None -> bad "a zone without its ]" in
        if close <> String.length s - 1 then bad "exactly one zone in brackets";
        zone (String.sub s (j + 1) (close - j - 1))
    | "Duration" -> duration s
    | "YearMonth" -> whole year_month s
    | "TimeZone" -> zone s
    | _ -> bad "no such type");
    None
  with Bad m -> Some m

(* The official packages' rules (spec/packages.md §6), from their prose:
   extensions/money/rules/iso.md, extensions/geo/rules/wgs84.md and
   extensions/uuid/rules/rfc9562.md. Each is handed the value the schema
   decoded, free of codecs, and accepts it ([None]) or gives a reason. *)

open Decode

let is_cap c = c >= 'A' && c <= 'Z'

(* iso, Currency: a tag of three capital letters A–Z, without payload. *)
let currency (x : t) =
  match x with
  | Unknown (tag, []) when String.length tag = 3 && String.for_all is_cap tag -> None
  | Unknown (tag, []) | Case (tag, [], _) -> Some (Error.quote tag ^ " is no ISO 4217 code: three capital letters A-Z")
  | Unknown (tag, _) | Case (tag, _, _) -> Some ("the currency " ^ Error.quote tag ^ " has a payload")
  | _ -> Some "not a currency tag"

let lat_lng (x : t) =
  match x with
  | Case ("LatLng", [ Float (lat, _); Float (lng, _) ], _) ->
      if not (lat >= -90. && lat <= 90.) then Some (Printf.sprintf "latitude %s is not between -90 and 90" (Floats.write64 lat))
      else if not (lng >= -180. && lng <= 180.) then Some (Printf.sprintf "longitude %s is not between -180 and 180" (Floats.write64 lng))
      else None
  | _ -> Some "not a LatLng"

let bbox (x : t) =
  match x with
  | Case ("BBox", [ (Case (_, [ Float (s, _); _ ], _) as sw); (Case (_, [ Float (n, _); _ ], _) as ne) ], _) -> (
      match (lat_lng sw, lat_lng ne) with
      | Some r, _ | None, Some r -> Some r
      | None, None -> if s <= n then None else Some "the south-west corner is north of the north-east corner")
  | _ -> Some "not a BBox"

let is_hex_lower c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')

let uuid (x : t) =
  match x with
  | Case ("Uuid", [ Str s ], _) ->
      let ok =
        String.length s = 36
        && (let good = ref true in
            String.iteri (fun i c -> if i = 8 || i = 13 || i = 18 || i = 23 then (if c <> '-' then good := false) else if not (is_hex_lower c) then good := false) s;
            !good)
      in
      if ok then None else Some "not a UUID in RFC 9562's text form, in lowercase"
  | _ -> Some "not a Uuid"

(* The rules built in, by type id and rule name. *)
let official : ((string * string) * (t -> string option)) list =
  [
    (("@haus-fmt/money@1#Currency", "iso"), currency);
    (("@haus-fmt/geo@1#LatLng", "wgs84"), lat_lng);
    (("@haus-fmt/geo@1#BBox", "wgs84"), bbox);
    (("@haus-fmt/uuid@1#Uuid", "rfc9562"), uuid);
  ]

let find id rule = List.assoc_opt (id, rule) official

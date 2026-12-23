(* Distinct lossless default host types (spec §13.4, R8): private string
   modules for Decimal, the eight std/time types, and Uuid. Each [make]
   constructor accepts exact haus spellings only, with no normalising. *)

module type TEXT = sig
  type t = private string

  val make : string -> (t, string) result
  val make_exn : string -> t
  val to_string : t -> string
  val equal : t -> t -> bool
end

let make_exn_of name make s =
  match make s with
  | Ok x -> x
  | Error msg -> invalid_arg (name ^ ".make_exn: " ^ msg)

module Decimal : TEXT = struct
  type t = string

  let make text =
    match Number.normalize text with
    | Ok n when String.equal n text -> Ok text
    | Ok n ->
        Error
          (Printf.sprintf "%s is not a normalized haus Decimal literal (normalized: %s)"
             (Error.quote text) (Error.quote n))
    | Error code -> Error code

  let make_exn = make_exn_of "Decimal" make
  let to_string x = x
  let equal = String.equal
end

let time_rule name =
  match Ptbl.find_opt Schema.std_time name with
  | Some { Types.body = Types.Builtin (Types.BTime (_, rule), []); _ } -> rule
  | _ -> failwith ("Host: missing std/time rule for " ^ name)

module Make_time (M : sig
  val name : string
end) : TEXT = struct
  type t = string

  let rule = time_rule M.name

  let make text =
    if not (Utf8.is_valid text) then Error ("the text of a " ^ M.name ^ " is not valid UTF-8")
    else
      match rule (Decoded.Case (M.name, [ Decoded.Str text ], false)) with
      | None -> Ok text
      | Some msg -> Error msg

  let make_exn = make_exn_of M.name make
  let to_string x = x
  let equal = String.equal
end

module Date = Make_time (struct let name = "Date" end)
module Time = Make_time (struct let name = "Time" end)
module DateTime = Make_time (struct let name = "DateTime" end)
module Instant = Make_time (struct let name = "Instant" end)
module ZonedDateTime = Make_time (struct let name = "ZonedDateTime" end)
module Duration = Make_time (struct let name = "Duration" end)
module YearMonth = Make_time (struct let name = "YearMonth" end)
module TimeZone = Make_time (struct let name = "TimeZone" end)

module Uuid : TEXT = struct
  type t = string

  let rule =
    match Ptbl.find_opt Schema.std_uuid "Uuid" with
    | Some { Types.lang_rule = Some r; _ } -> r
    | _ -> failwith "Host: missing std/uuid rule for Uuid"

  let make text =
    if not (Utf8.is_valid text) then Error "the text of a Uuid is not valid UTF-8"
    else
      match rule (Decoded.Case ("Uuid", [ Decoded.Str text ], false)) with
      | None -> Ok text
      | Some msg -> Error msg

  let make_exn = make_exn_of "Uuid" make
  let to_string x = x
  let equal = String.equal
end

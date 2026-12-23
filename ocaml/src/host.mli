(** Distinct lossless default host types for haus scalars whose values are
    exact text (spec §13.4, R8): [Decimal], the eight [std/time] types
    ([Date], [Time], [DateTime], [Instant], [ZonedDateTime], [Duration],
    [YearMonth], [TimeZone]), and [Uuid].

    Each type is [private string]: zero runtime cost, readable as a [string]
    via coercion [(x :> string)] or [to_string], and constructible only
    through its strict validating [make] constructor, which accepts exact
    haus spellings only (no normalising). Structural equality [(=)] and
    [equal] agree with haus equality (spec §2: ["19.90"] <> ["19.9"],
    ["Z"] <> ["+00:00"], [".250"] <> [".25"]). *)

module type TEXT = sig
  type t = private string

  val make : string -> (t, string) result
  (** Validates that the string is an exact haus spelling of this type
      (no normalising). *)

  val make_exn : string -> t
  (** Like [make], raising [Invalid_argument] on an invalid spelling. *)

  val to_string : t -> string
  val equal : t -> t -> bool
end

module Decimal : TEXT
module Date : TEXT
module Time : TEXT
module DateTime : TEXT
module Instant : TEXT
module ZonedDateTime : TEXT
module Duration : TEXT
module YearMonth : TEXT
module TimeZone : TEXT
module Uuid : TEXT

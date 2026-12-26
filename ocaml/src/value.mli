(** haus values (spec §1). The type is private: values are built with the
    constructors below, which build only haus values within the limits they are
    given (spec §7.2, §11), or by the parser. A value never changes. Each
    container records its length and depth when it is built (the [meta]
    argument; [length] and [depth] read it), so a value that shares parts is
    measured as it is written out, at one addition per part. *)

type t = private
  | Number of string  (** the normalized literal (spec §2) *)
  | String of string  (** UTF-8 *)
  | Bytes of string  (** the bytes *)
  | Array of t list * meta
  | Record of (string * t) list * meta  (** keys in the order given or written *)
  | Variant of string * t list * meta  (** the tag and its arguments *)

and meta = private int

val length : t -> int
(** The characters of its canonical form, each part as often as it is
    written. Saturates at 2^40. *)

val depth : t -> int
(** Its nesting depth as a value built in code counts it (spec §7.3): a record
    payload is one level with its record. *)

(** {1 Constructors}

    Each checks what it builds against [limits] (the default ones if none are
    given) and raises [Error.Haus_error]: `text-too-long` when the value,
    written out with a comma and a line break after it, has more characters than
    the text limit, `nesting-too-deep` when it is deeper than the depth limit.
    Parts keep the limits they were built with. *)

val number : ?limits:Limits.t -> string -> t
(** A number from a literal in any spelling (`1E+05`, `0xFF`), normalized.
    Fails with `invalid-number` when the text isn't a literal, and with
    `number-too-long` or `exponent-too-large` when its normalized literal
    breaks the limits (a hex literal whose decimal form is too long is refused
    before it is converted). *)

val string : ?limits:Limits.t -> string -> t
(** Fails with `cannot-encode` when the text isn't UTF-8. *)

val bytes : ?limits:Limits.t -> string -> t
val array : ?limits:Limits.t -> t list -> t

val record : ?limits:Limits.t -> (string * t) list -> t
(** Fails with `duplicate-key`, and with `cannot-encode` for a key that isn't
    UTF-8. *)

val variant : ?limits:Limits.t -> string -> t list -> t
(** Fails with `invalid-tag` for a tag that isn't [[A-Z][A-Za-z0-9_]*], one
    that isn't UTF-8 included. *)

val is_tag : string -> bool
val is_ident : string -> bool

(** Constructors without checks, for the parser, which has checked already,
    and for encoders that check with their own limits. They record the length
    and depth too. *)
module Unsafe : sig
  val number : string -> t
  val string : string -> t
  val bytes : string -> t
  val array : t list -> t
  val record : (string * t) list -> t
  val variant : string -> t list -> t

  val parsed_record : keys:int -> (string * t) list -> t
  (** [record], for keys that have [keys] characters in the canonical form. *)
end

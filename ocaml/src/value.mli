(** haus values (spec §1). The type is private: values are built with the
    constructors below, which build only haus values within the default
    limits (spec §7, "Values built in code"; §11), or by the parser. Each
    container records its size and depth when it is built (the [meta]
    argument; [size] and [depth] read it), so a value that shares parts is
    counted as it is written out, at one addition per part. *)

type t = private
  | Number of string  (** the normalized literal (spec §2) *)
  | String of string  (** UTF-8 *)
  | Bytes of string  (** the bytes *)
  | Array of t list * meta
  | Record of (string * t) list * meta  (** keys in the order given or written *)
  | Variant of string * t list * meta  (** the tag and its arguments *)

and meta = private int

val size : t -> int
(** The values the value is written as (spec §7, "Size"): itself and every
    element, field value and argument at any depth, each as often as it is
    written. Saturates at 2^40. *)

val depth : t -> int
(** Its nesting depth as a value built in code counts it (spec §7): a record
    payload is one level with its record. *)

val number : string -> t
(** A number from a literal in any spelling (`1E+05`, `0xFF`), normalized.
    Fails with `invalid-number` when the text isn't a literal, and with
    `number-too-long` or `exponent-too-large` when its normalized literal
    breaks the default limits (a hex literal whose decimal form is too long
    is refused before it is converted). *)

val string : string -> t
(** Fails with `cannot-encode` when the text isn't UTF-8, `string-too-long`
    over 16 Mi characters. *)

val bytes : string -> t
(** Fails with `string-too-long` over 16 Mi hex digits (8 Mi bytes). *)

val array : t list -> t
(** Fails with `nesting-too-deep` deeper than 256 levels, `too-many-nodes`
    when it would write more than 64 Mi values. *)

val record : (string * t) list -> t
(** Fails with `duplicate-key`, `cannot-encode` for a key that isn't UTF-8,
    `key-too-long`, and as [array]. *)

val variant : string -> t list -> t
(** Fails with `invalid-tag` for a tag that isn't [[A-Z][A-Za-z0-9_]*], a tag
    that isn't UTF-8 (a lone surrogate's bytes) included: the tag rule is
    checked before encoding; `tag-too-long`, and as [array]. *)

val is_tag : string -> bool
val is_ident : string -> bool

(** Constructors without checks, for the parser, which has checked already,
    and for encoders that check with their own limits. They record the size
    and depth too. *)
module Unsafe : sig
  val number : string -> t
  val string : string -> t
  val bytes : string -> t
  val array : t list -> t
  val record : (string * t) list -> t
  val variant : string -> t list -> t
end

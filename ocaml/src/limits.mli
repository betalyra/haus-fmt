(** The limits of spec §7, for reading, for building values and for encoding.
    The type is private: limits are made with [make], which checks them. *)

type t = private {
  max_depth : int;  (** nesting depth of records, arrays and payloads *)
  max_number_length : int;  (** characters in one number literal *)
  max_exponent : int;  (** absolute exponent *)
  max_text_length : int;
      (** the text limit (spec §7.2): characters of a text given whole, of one
          value of a stream, of a value built in code as it is written out, and
          of formatted text *)
}

val default : t
(** Depth 256, 1000 characters in a number, exponent 6144, 16 Mi characters
    in a text. *)

val make :
  ?max_depth:int -> ?max_number_length:int -> ?max_exponent:int -> ?max_text_length:int -> unit -> t
(** The default limits with those given in their place. Fails with
    `unsupported-depth` for a depth above [max_supported_depth], and raises
    [Invalid_argument] for a negative limit. *)

val max_supported_depth : int
(** 100,000: the parser, the writers and the decoder take one step of the
    stack for each level. *)

val hex_digits : t -> int
(** The most hex digits in a hex literal, which follows from the number
    limit: 829 by default. *)

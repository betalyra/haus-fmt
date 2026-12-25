(** The three layouts of spec §11: pretty (keeps comments), compact and
    minimised; for documents, whose spellings are kept, and for values.

    Each function gives the whole text, or, with a name in [_to], writes it
    into a sink in pieces, holding little more than what it writes. The text
    limit of [limits] bounds the text written by the formatter, and by the
    writers in the pretty layout: a longer one is `text-too-long`, at [$], or
    at [$[i]] for an item of a stream, before it is built. The sink has then
    been given the items before, and at most a part of this one. *)

type style = Pretty | Compact | Minimised

type options = private {
  indent : int;  (** spaces for each level, in the pretty layout *)
  width : int;  (** the line width, in the pretty layout *)
  stream : bool;
      (** the file is a stream: a single top-level item has a comma after it
          too, in every layout, and the text limit is that of each item *)
}

val default_options : options
(** Indent 2, width 80, no stream. *)

val options : ?indent:int -> ?width:int -> ?stream:bool -> unit -> options
(** Raises [Invalid_argument] for a negative indent or width and for an indent
    above 16. *)

val format : ?limits:Limits.t -> ?options:options -> style -> string -> string
(** Formats a document. Fails with the errors of the parser. With [stream] the
    text limit applies to each item of the text read, too. *)

val format_to : Output.sink -> ?limits:Limits.t -> ?options:options -> style -> string -> unit
val format_items : ?limits:Limits.t -> ?options:options -> style -> Cst.items -> string

val write : ?limits:Limits.t -> ?options:options -> style -> Value.t -> string
(** Writes one value, without a comma or line break after it. *)

val write_to : Output.sink -> ?limits:Limits.t -> ?options:options -> style -> Value.t -> unit

val write_all : ?limits:Limits.t -> ?options:options -> style -> Value.t list -> string
(** Writes values as a file: one alone without a comma after it (unless it is
    a [stream]), several each with one. *)

val write_all_to : Output.sink -> ?limits:Limits.t -> ?options:options -> style -> Value.t list -> unit

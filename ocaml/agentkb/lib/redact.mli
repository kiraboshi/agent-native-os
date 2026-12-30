(** Credential redaction (spec K34). Pure.

    Twelve pattern families are replaced with [[redacted:<kind>]], preserving
    the matched text's line count. A per-kind count is returned. *)

type result = {
  text : string;
  counts : (string * int) list;  (** per kind, in pattern order *)
}

(** Redact credentials from [text]. *)
val redact : string -> result

(** Redact and return only the text. *)
val redact_text : string -> string

(** The pattern kinds in application order. *)
val kinds : string list

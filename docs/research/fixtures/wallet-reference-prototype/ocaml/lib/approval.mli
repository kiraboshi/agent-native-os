type proof

(* Opaque abstract type approval witnesses: callers must present a valid
   cryptographic verification output to obtain a value of type proof. *)
val verify_ticket : key:string -> digest:string -> ticket_hex:string -> proof option
val extract_digest : proof -> string

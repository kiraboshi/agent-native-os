(* Opaque witness type. Constructor 'Proof' is NOT exported in approval.mli. *)
type proof = Proof of string

let tag_str_for digest =
  "agentos.wallet.approval.v1" ^ String.make 1 '\x00' ^ digest

let compute_tag ~key digest =
  Digestif.SHA256.hmac_string ~key (tag_str_for digest)

let verify_ticket ~key ~digest ~ticket_hex =
  let expected_hex = Digestif.SHA256.to_hex (compute_tag ~key digest) in
  if String.length ticket_hex <> String.length expected_hex then None
  else
    match Digestif.SHA256.of_hex_opt ticket_hex with
    | None -> None
    | Some actual ->
        if Digestif.SHA256.equal actual (compute_tag ~key digest) then
          Some (Proof digest)
        else None

let extract_digest (Proof digest) = digest

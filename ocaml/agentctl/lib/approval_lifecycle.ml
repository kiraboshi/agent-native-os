(** Pure approval lifecycle and client-message contracts. *)

let default_ttl = 600
let max_ttl = 3600

let parse_ttl value = match int_of_string_opt (String.trim value) with Some n -> max 1 (min n max_ttl) | None -> default_ttl

let new_request_message ~id ~nonce ~action ~detail ~agent ~session ~created_at ~expires_at ~expires_at_iso =
  `Assoc
    [
      ("id", `String id); ("nonce", `String nonce); ("nonce_sha256", `String (Approval.nonce_sha256 nonce));
      ("action", `String action); ("detail", `String detail); ("agent", `String (if String.trim agent = "" then "agent" else agent));
      ("session", match session with Some s -> `String s | None -> `Null); ("created_at", `String created_at);
      ("expires_at", `Float expires_at); ("expires_at_iso", `String expires_at_iso); ("status", `String "pending");
    ]

let request_response ~id ~status ~action ~detail = Approval.request_response ~id ~status:(Approval.status_of_string status) ~action ~detail
let answer_response ~id ~status = Approval.resolve_response ~id ~status
let expired_response ~id ~status ~action ~detail = Approval.request_response ~id ~status:(Approval.status_of_string status) ~action ~detail

let list_message = `Assoc [ ("op", `String "list") ]
let request_message ~action ~detail ~ttl ~agent ~session = `Assoc [ ("op", `String "request"); ("action", `String action); ("detail", `String detail); ("ttl", `Int ttl); ("agent", `String agent); ("session", match session with Some s -> `String s | None -> `Null) ]
let answer_message ~nonce ~yes = `Assoc [ ("op", `String "answer"); ("nonce", `String nonce); ("yes", `Bool yes) ]

let peer_uid_allowed ~peer_uid ~server_uid = peer_uid = server_uid
let peer_error = Approval.protocol_error "peer uid not allowed"
let not_running_error = "agentctl: approval controller is not running; run `agentctl approve ui`"
let controller_already_running = "agentctl: approval controller is already running"

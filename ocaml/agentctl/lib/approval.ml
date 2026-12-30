(** Pure approval request state and protocol contracts. *)

type status = Pending | Approved | Denied | Expired

let status_of_string = function "pending" -> Pending | "approved" -> Approved | "denied" -> Denied | _ -> Expired
let status_to_string = function Pending -> "pending" | Approved -> "approved" | Denied -> "denied" | Expired -> "expired"

type request = {
  id : string;
  nonce : string option;
  nonce_sha256 : string;
  action : string;
  detail : string;
  agent : string;
  session : string option;
  created_at : string;
  expires_at : float;
  expires_at_iso : string;
  status : status;
  answered_at : string option;
  answered_by : string option;
}

let nonce_sha256 nonce = Digestif.SHA256.(to_hex (digest_string nonce))

let clamp_ttl ttl = max 1 (min ttl 600)

let make ~id ~nonce ~action ~detail ~agent ~session ~created_at ~expires_at ~expires_at_iso =
  if String.trim action = "" || String.trim detail = "" then Error "action and detail are required"
  else
    Ok
      {
        id;
        nonce = Some nonce;
        nonce_sha256 = nonce_sha256 nonce;
        action;
        detail;
        agent = (if String.trim agent = "" then "agent" else agent);
        session;
        created_at;
        expires_at;
        expires_at_iso;
        status = Pending;
        answered_at = None;
        answered_by = None;
      }

let to_json r : Yojson.Safe.t =
  `Assoc
    [
      ("id", `String r.id);
      ("nonce", match r.nonce with Some n -> `String n | None -> `Null);
      ("nonce_sha256", `String r.nonce_sha256);
      ("action", `String r.action);
      ("detail", `String r.detail);
      ("agent", `String r.agent);
      ("session", match r.session with Some s -> `String s | None -> `Null);
      ("created_at", `String r.created_at);
      ("expires_at", `Float r.expires_at);
      ("expires_at_iso", `String r.expires_at_iso);
      ("status", `String (status_to_string r.status));
      ("answered_at", match r.answered_at with Some a -> `String a | None -> `Null);
      ("answered_by", match r.answered_by with Some a -> `String a | None -> `Null);
    ]

let expire r ~now =
  if r.status <> Pending then r
  else { r with status = Expired; answered_at = Some now; nonce = None }

let resolve r ~nonce ~decision ~answerer ~now ~now_iso =
  if decision <> "approved" && decision <> "denied" then Error "decision must be approved or denied"
  else if r.status <> Pending then Error "invalid or already-used nonce"
  else if r.expires_at <= now then Error "approval request expired"
  else
    match r.nonce with
    | Some n when n = nonce ->
        Ok { r with status = (if decision = "approved" then Approved else Denied); answered_at = Some now_iso; answered_by = Some answerer; nonce = None }
    | _ -> Error "invalid or already-used nonce"

let list_view ~now requests =
  let pending =
    List.filter_map
      (fun r ->
        if r.status <> Pending || r.expires_at <= now then None
        else Some (`Assoc [ ("id", `String r.id); ("nonce", match r.nonce with Some n -> `String n | None -> `Null); ("action", `String r.action); ("detail", `String r.detail); ("agent", `String r.agent); ("session", match r.session with Some s -> `String s | None -> `Null); ("created_at", `String r.created_at); ("expires_in", `Float (Float.round (r.expires_at -. now))) ]))
      requests
  in
  `Assoc [ ("ok", `Bool true); ("pending", `List pending) ]

let request_response ~id ~status ~action ~detail =
  `Assoc [ ("ok", `Bool true); ("id", `String id); ("status", `String (status_to_string status)); ("action", `String action); ("detail", `String detail) ]

let resolve_response ~id ~status = `Assoc [ ("ok", `Bool true); ("id", `String id); ("status", `String status) ]

let protocol_error message = `Assoc [ ("ok", `Bool false); ("error", `String message) ]

(** Bearer tokens: mint, hash, verify, capability checks. *)

let prefix = "sk-kb-"

let hash_token (raw : string) : string =
  Digestif.SHA256.(to_hex (digest_string raw))

let mint ?token_id ?expires_at ?project_scope ?memory_owner ~principal_id
    ~capabilities () =
  let raw = prefix ^ Ids.random_hex 32 in
  let token_id = Option.value token_id ~default:(Ids.random_hex 16) in
  let tok =
    {
      Store_sig.token_id;
      token_hash = hash_token raw;
      principal_id;
      capabilities;
      project_scope;
      memory_owner;
      expires_at;
      revoked_at = None;
    }
  in
  (raw, tok)

let is_token_format (s : string) : bool =
  let n = String.length s and p = String.length prefix in
  n = p + 64
  && String.sub s 0 p = prefix
  && String.for_all
       (fun c ->
         (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
       (String.sub s p 64)

let bearer_of_header (h : string) : (string, Err.t) result =
  let s = String.trim h in
  let n = String.length s in
  if n < 7 || String.lowercase_ascii (String.sub s 0 7) <> "bearer " then
    Error (Err.make Err.Missing_key "Authorization: Bearer <token> is required")
  else
    let raw = String.trim (String.sub s 7 (n - 7)) in
    if raw = "" then
      Error (Err.make Err.Missing_key "Authorization: Bearer <token> is required")
    else Ok raw

let has (tok : Store_sig.token) (cap : Store_sig.capability) : bool =
  List.exists
    (fun c ->
      match (c, cap) with
      | Store_sig.Admin, _ -> true
      | Store_sig.Memory, Store_sig.Read -> true
      | c, cap -> c = cap)
    tok.capabilities

let capability_name = function
  | Store_sig.Read -> "read"
  | Memory -> "memory"
  | Admin_register -> "admin:register"
  | Admin_tokens -> "admin:tokens"
  | Admin_memory -> "admin:memory"
  | Admin -> "admin"

let capability_of_name = function
  | "read" -> Some Store_sig.Read
  | "memory" -> Some Store_sig.Memory
  | "admin:register" -> Some Store_sig.Admin_register
  | "admin:tokens" -> Some Store_sig.Admin_tokens
  | "admin:memory" -> Some Store_sig.Admin_memory
  | "admin" -> Some Store_sig.Admin
  | _ -> None

let require (tok : Store_sig.token) (cap : Store_sig.capability) :
    (unit, Err.t) result =
  if has tok cap then Ok ()
  else
    Error
      (Err.make (Err.Capability_required (capability_name cap))
         (Printf.sprintf "this operation needs the %s capability"
            (capability_name cap)))

let in_scope (tok : Store_sig.token) ~(project_id : string) : bool =
  match tok.project_scope with
  | None -> true
  | Some ids -> List.mem project_id ids

let verify : type a. ?now:(unit -> float) -> (module Store_sig.S with type t = a) -> a -> string ->
    (Store_sig.token, Err.t) result =
 fun ?now (module S : Store_sig.S with type t = a) store raw ->
  let now = Option.value now ~default:(fun () -> Unix.gettimeofday ()) in
  let hash = hash_token raw in
  match S.find_token store ~token_hash:hash with
  | Error e -> Error e
  | Ok None -> Error (Err.make Err.Unknown_key "unknown token")
  | Ok (Some tok) -> (
      match tok.revoked_at with
      | Some _ -> Error (Err.make Err.Key_revoked "token was revoked")
      | None -> (
          match tok.expires_at with
          | Some exp when exp <= now () -> Error (Err.make Err.Key_revoked "token expired")
          | _ -> (
              match S.touch_token store ~token_id:tok.token_id with
              | Error e -> Error e
              | Ok () -> Ok tok)))

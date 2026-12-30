(** Bearer tokens: mint, hash, verify, capability checks (spec §2.4.2, §4.2–4.4).

    A token is 256 random bits shown once as [sk-kb-<64 hex>]; only its
    SHA-256 hex digest is stored ([Store_sig.token.token_hash]). Verification
    hashes the presented bearer and looks the token up by hash, then refuses
    expired or revoked tokens. *)

val prefix : string

(** Mint a fresh token: the plaintext bearer and the store record to insert
    ([token_id], [token_hash], principal, capabilities, scope, owner, expiry).
    The plaintext is never stored. *)
val mint :
  ?token_id:string ->
  ?expires_at:float ->
  ?project_scope:string list ->
  ?memory_owner:string ->
  principal_id:string ->
  capabilities:Store_sig.capability list ->
  unit ->
  string * Store_sig.token

(** ["sk-kb-"] + 64 lowercase hex for 32 random bytes (256 bits). *)
val is_token_format : string -> bool

(** SHA-256 hex digest of the presented bearer (the stored [token_hash]). *)
val hash_token : string -> string

(** Extract the bearer from an [Authorization] header value
    (["Bearer sk-kb-…"], case-insensitive scheme). [Err.Missing_key] when
    absent or malformed. *)
val bearer_of_header : string -> (string, Err.t) result

(** Capability checks. [Admin] implies every capability; [Memory] requires
    the token to be a memory-capable token. *)
val has : Store_sig.token -> Store_sig.capability -> bool

val capability_name : Store_sig.capability -> string

val capability_of_name : string -> Store_sig.capability option

(** [require token cap] → [Error (Capability_required cap)] when absent. *)
val require : Store_sig.token -> Store_sig.capability -> (unit, Err.t) result

(** [project_scope] check: [None] = every shared library; [Some ids] = only
    those project ids. *)
val in_scope : Store_sig.token -> project_id:string -> bool

(** Verify a presented bearer against the store: hash, lookup, expiry and
    revocation checks. Unknown → [Err.Unknown_key]; expired or revoked →
    [Err.Key_revoked]. Touches [last_used_at] (the store throttles it). *)
val verify : 'a. ?now:(unit -> float) -> (module Store_sig.S with type t = 'a) -> 'a -> string ->
  (Store_sig.token, Err.t) result

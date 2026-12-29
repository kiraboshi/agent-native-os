(* Controller-owned state directory: providers.json, pricing.json,
   keys.json, ledger.jsonl. All files are 0600 and written atomically. *)

type provider = {
  name : string;
  base_url : string;           (* e.g. https://inference.trymorse.ai/v1 *)
  base_uri : Uri.t;            (* [base_url] parsed once; Uri.of_string costs ~5us *)
  api_key : string;            (* real key; never leaves the proxy *)
  models_url : string option;
  models : Yojson.Basic.t list;
  pricing : (string * Pricing.price) list;
  models_refreshed_at : string option;
}

type key = {
  id : string;
  principal : string;
  provider : string option;
  key_hash : string;
  created_at : string;
  expires_at : float option;
  max_tokens_per_hour : int option;
  max_cost_per_day : float option;
  max_concurrent_requests : int option;
  revoked_at : string option;
}

(* Read caches keyed on (mtime, size). The state files are written atomically
   (rename), so an mtime change is a reliable signal that the cache is stale.
   The mutex makes the cache safe to share between Eio domains. *)
type 'a cache_entry = { stamp : float * int; value : 'a }

let file_stamp path =
  match Unix.stat path with
  | st -> (st.st_mtime, st.st_size)
  | exception Unix.Unix_error _ -> (0., -1)

(* Per-domain snapshot cache. Hot-path readers reuse a domain-local snapshot
   for up to [ttl] seconds without taking any lock or calling stat(2); after
   that they consult the shared cache (one mutex, one stat) and refresh only
   when the file changed. State files are written atomically (rename), so an
   (mtime, size) change is a reliable staleness signal. *)
module Snapshot = struct
  type 'a t = {
    dls : 'a entry Domain.DLS.key;
    shared : 'a cache_entry option ref;
    mutex : Mutex.t;
    path : string;
    load : unit -> 'a;
  }
  and 'a entry = { mutable stamp : float * int; mutable value : 'a }

  let create ~path ~load =
    { dls = Domain.DLS.new_key (fun () -> { stamp = (0., -1); value = load () });
      shared = ref None; mutex = Mutex.create (); path; load }

  (* Hot path: one stat, no lock. Only when the file changed do we consult the
     shared cache (which may already hold the new value loaded by another
     domain). *)
  let get (c : 'a t) : 'a =
    let e = Domain.DLS.get c.dls in
    let stamp = file_stamp c.path in
    if stamp = e.stamp then e.value
    else begin
      Mutex.lock c.mutex;
      let cached =
        match !(c.shared) with
        | Some ce when ce.stamp = stamp -> Some ce.value
        | _ -> None
      in
      Mutex.unlock c.mutex;
      let v =
        match cached with
        | Some v -> v
        | None ->
          let v = c.load () in
          Mutex.lock c.mutex;
          c.shared := Some { stamp; value = v };
          Mutex.unlock c.mutex;
          v
      in
      e.stamp <- stamp;
      e.value <- v;
      v
    end
end

type t = {
  dir : string;
  providers_cache : (string * provider) list Snapshot.t;
  pricing_cache : (string * (string * Pricing.price) list) list Snapshot.t;
  keys_cache : (string * key) list Snapshot.t;
}

let providers_path t = Filename.concat t.dir "providers.json"
let pricing_path t = Filename.concat t.dir "pricing.json"
let keys_path t = Filename.concat t.dir "keys.json"
let ledger_path t = Filename.concat t.dir "ledger.jsonl"

(* One Ledger per state directory: the tail cache must be shared by every
   domain that appends, or the chain would fork. *)
let ledger_mutex = Mutex.create ()
let ledgers : (string, Ledger.t) Hashtbl.t = Hashtbl.create 4
let ledger t =
  Mutex.lock ledger_mutex;
  let l =
    match Hashtbl.find_opt ledgers t.dir with
    | Some l -> l
    | None ->
      let l = Ledger.create (ledger_path t) in
      Hashtbl.replace ledgers t.dir l;
      l
  in
  Mutex.unlock ledger_mutex;
  l

(* ---- providers -------------------------------------------------------- *)

let provider_to_json (p : provider) : Yojson.Basic.t =
  `Assoc
    ([ ("name", `String p.name);
       ("base_url", `String p.base_url);
       ("api_key", `String p.api_key);
       ("models", `List p.models);
       ("pricing", `Assoc (List.map (fun (m, pr) -> (m, Pricing.to_json pr)) p.pricing)) ]
     @ (match p.models_url with Some u -> [("models_url", `String u)] | None -> [])
     @ (match p.models_refreshed_at with
        | Some s -> [("models_refreshed_at", `String s)]
        | None -> []))

let provider_of_json j : provider option =
  let open Util in
  match (member_s "name" j, member_s "base_url" j, member_s "api_key" j) with
  | Some name, Some base_url, Some api_key ->
    let pricing =
      match member "pricing" j with
      | Some (`Assoc kvs) ->
        List.filter_map
          (fun (m, v) -> match Pricing.of_json v with Some p -> Some (m, p) | None -> None)
          kvs
      | _ -> []
    in
    Some
      { name; base_url; base_uri = Uri.of_string base_url; api_key;
        models_url = member_s "models_url" j;
        models = member_list "models" j;
        pricing;
        models_refreshed_at = member_s "models_refreshed_at" j }
  | _ -> None

let parse_providers path : (string * provider) list =
  match Util.read_json path ~default:(`Assoc [("providers", `Assoc [])]) with
  | j ->
    (match Util.member "providers" j with
     | Some (`Assoc kvs) -> List.filter_map (fun (n, v) ->
         match provider_of_json v with Some p -> Some (n, p) | None -> None) kvs
     | _ -> [])
  | exception _ -> []

let load_providers t : (string * provider) list =
  Snapshot.get t.providers_cache

let save_providers t (ps : (string * provider) list) =
  Util.write_json_atomic (providers_path t)
    (`Assoc [("providers", `Assoc (List.map (fun (n, p) -> (n, provider_to_json p)) ps))])

let find_provider t name = List.assoc_opt name (load_providers t)

(* ---- pricing ---------------------------------------------------------- *)

let parse_pricing path : (string * (string * Pricing.price) list) list =
  match Util.read_json path ~default:(`Assoc [("providers", `Assoc [])]) with
  | j ->
    (match Util.member "providers" j with
     | Some (`Assoc kvs) ->
       List.map
         (fun (prov, v) ->
           let models = match Util.member "models" v with Some (`Assoc m) -> m | _ -> [] in
           (prov,
            List.filter_map
              (fun (m, pj) -> match Pricing.of_json pj with Some p -> Some (m, p) | None -> None)
              models))
         kvs
     | _ -> [])
  | exception _ -> []

let load_pricing t : (string * (string * Pricing.price) list) list =
  Snapshot.get t.pricing_cache

let save_pricing t (ps : (string * (string * Pricing.price) list) list) =
  Util.write_json_atomic (pricing_path t)
    (`Assoc
       [ ("providers",
          `Assoc
            (List.map
               (fun (prov, models) ->
                 (prov, `Assoc [("models", `Assoc (List.map (fun (m, p) -> (m, Pricing.to_json p)) models))]))
               ps)) ])

let set_price t ~provider ~model (p : Pricing.price) =
  let ps = load_pricing t in
  let models = match List.assoc_opt provider ps with Some m -> m | None -> [] in
  let models = (model, p) :: List.remove_assoc model models in
  let ps = (provider, models) :: List.remove_assoc provider ps in
  save_pricing t ps

let lookup_price t ~provider ~model : Pricing.price option =
  match List.assoc_opt provider (load_pricing t) with
  | Some models ->
    (match List.assoc_opt model models with
     | Some p -> Some p
     | None ->
       (* fall back to the provider registry's own pricing snapshot *)
       (match find_provider t provider with
        | Some p -> List.assoc_opt model p.pricing
        | None -> None))
  | None ->
    (match find_provider t provider with
     | Some p -> List.assoc_opt model p.pricing
     | None -> None)

(* ---- keys ------------------------------------------------------------- *)

let key_to_json (k : key) : Yojson.Basic.t =
  `Assoc
    ([ ("id", `String k.id);
       ("principal", `String k.principal);
       ("key_hash", `String k.key_hash);
       ("created_at", `String k.created_at) ]
     @ (match k.provider with Some p -> [("provider", `String p)] | None -> [])
     @ (match k.expires_at with Some e -> [("expires_at", `Float e)] | None -> [])
     @ (match k.max_tokens_per_hour with Some n -> [("max_tokens_per_hour", `Int n)] | None -> [])
     @ (match k.max_cost_per_day with Some c -> [("max_cost_per_day", `Float c)] | None -> [])
     @ (match k.max_concurrent_requests with Some n -> [("max_concurrent_requests", `Int n)] | None -> [])
     @ (match k.revoked_at with Some r -> [("revoked_at", `String r)] | None -> []))

let key_of_json j : key option =
  let open Util in
  match (member_s "id" j, member_s "principal" j, member_s "key_hash" j) with
  | Some id, Some principal, Some key_hash ->
    Some
      { id; principal; key_hash;
        provider = member_s "provider" j;
        created_at = (match member_s "created_at" j with Some s -> s | None -> "");
        expires_at = member_f "expires_at" j;
        max_tokens_per_hour = member_i "max_tokens_per_hour" j;
        max_cost_per_day = member_f "max_cost_per_day" j;
        max_concurrent_requests = member_i "max_concurrent_requests" j;
        revoked_at = member_s "revoked_at" j }
  | _ -> None

let parse_keys path : (string * key) list =
  match Util.read_json path ~default:(`Assoc [("keys", `Assoc [])]) with
  | j ->
    (match Util.member "keys" j with
     | Some (`Assoc kvs) -> List.filter_map (fun (id, v) ->
         match key_of_json v with Some k -> Some (id, k) | None -> None) kvs
     | _ -> [])
  | exception _ -> []

let load_keys t : (string * key) list =
  Snapshot.get t.keys_cache

let save_keys t (ks : (string * key) list) =
  Util.write_json_atomic (keys_path t)
    (`Assoc [("keys", `Assoc (List.map (fun (id, k) -> (id, key_to_json k)) ks))])

(* Per-domain index from key_hash to key, rebuilt whenever the keys snapshot
   changes (compared by physical identity: [load_keys] returns the same list
   for as long as the file's stamp is unchanged). Without it every request
   scans every key linearly, which is ~10us at 1k keys and ~100us at 10k. *)
let key_index : ((string * key) list * (string, string * key) Hashtbl.t) option ref Domain.DLS.key =
  Domain.DLS.new_key (fun () -> ref None)

let find_key_by_hash t hash =
  let keys = load_keys t in
  let slot = Domain.DLS.get key_index in
  let idx =
    match !slot with
    | Some (ks, idx) when ks == keys -> idx
    | _ ->
      let idx = Hashtbl.create (max 16 (List.length keys)) in
      List.iter (fun ((_, k) as entry) ->
          if not (Hashtbl.mem idx k.key_hash) then Hashtbl.replace idx k.key_hash entry)
        keys;
      slot := Some (keys, idx);
      idx
  in
  Hashtbl.find_opt idx hash

let create dir =
  Util.mkdir_p dir 0o700;
  (try Unix.chmod dir 0o700 with _ -> ());
  let ppath = Filename.concat dir "providers.json" in
  let prpath = Filename.concat dir "pricing.json" in
  let kpath = Filename.concat dir "keys.json" in
  let providers_cache =
    Snapshot.create ~path:ppath ~load:(fun () -> parse_providers ppath)
  in
  let pricing_cache =
    Snapshot.create ~path:prpath ~load:(fun () -> parse_pricing prpath)
  in
  let keys_cache =
    Snapshot.create ~path:kpath ~load:(fun () -> parse_keys kpath)
  in
  { dir; providers_cache; pricing_cache; keys_cache }

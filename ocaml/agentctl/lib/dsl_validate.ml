(** Agent System DSL v1 validation and normalization, ported from
    dsh-agent-system-dsl src/validate.js and src/normalize.js. *)

let dsl_id = "agent-system/v1"
let re_id = Str.regexp "^[a-z][a-z0-9-]*$"
let re_name = Str.regexp "^[a-z][a-z0-9-][a-z0-9-]*$"
let re_semver =
  Str.regexp
    "^\\(0\\|[1-9][0-9]*\\)\\.\\(0\\|[1-9][0-9]*\\)\\.\\(0\\|[1-9][0-9]*\\)\\(-\\([0-9A-Za-z-]\\|\\.[0-9A-Za-z-]*\\)+\\)?\\(+[0-9A-Za-z-]+\\(\\.[0-9A-Za-z-]+\\)*\\)?$"
let re_kebab = Str.regexp "^[a-z0-9]+\\(-[a-z0-9]+\\)*$"

let matches re s = Str.string_match re s 0 && Str.match_end () = String.length s

let make_error code path message = `Assoc [ ("code", `String code); ("path", `String path); ("message", `String message) ]

let sort_errors errs =
  let s k j = match j with `Assoc f -> (match List.assoc_opt k f with Some (`String x) -> x | _ -> "") | _ -> "" in
  List.sort
    (fun a b ->
      let c = String.compare (s "path" a) (s "path" b) in
      if c <> 0 then c
      else
        let c = String.compare (s "code" a) (s "code" b) in
        if c <> 0 then c else String.compare (s "message" a) (s "message" b))
    errs

let json_string j = Yojson.Safe.to_string j

let is_plain_object = function `Assoc _ -> true | _ -> false
let assoc_fields = function `Assoc f -> f | _ -> []
let field k j = List.assoc_opt k (assoc_fields j)
let is_string = function `String _ -> true | _ -> false
let str_opt j = match j with `String s -> Some s | _ -> None
let is_non_empty_string = function `String s -> String.trim s <> "" | _ -> false
let is_int = function `Int _ -> true | _ -> false
let int_opt j = match j with `Int i -> Some i | _ -> None
let is_array = function `List _ -> true | _ -> false
let arr = function `List l -> l | _ -> []

let top_level_keys = [ "dsl"; "mode"; "name"; "version"; "category"; "tags"; "profiles"; "roles"; "defaults" ]
let defaults_keys = [ "maxDepth"; "profile" ]
let profile_keys = [ "description"; "allow"; "extend" ]
let role_keys = [ "name"; "description"; "preset"; "profile"; "purpose"; "delegatesTo"; "maxDepth"; "skills" ]
let unsupported_role_fields = [ "model"; "sandbox"; "approval"; "tools"; "budget" ]

let member x xs = List.mem x xs

(* ---- generated preset name ------------------------------------------- *)

let hash8 text =
  let h = ref 0x811c9dc5 in
  String.iter
    (fun c ->
      h := !h lxor Char.code c;
      h := (!h * 0x01000193) land 0xffffffff)
    text;
  Printf.sprintf "%08x" !h

let default_preset system_name role_id =
  let max_len = 64 in
  let natural = system_name ^ "-" ^ role_id in
  if String.length natural <= max_len && matches re_id natural then natural
  else
    let base = ref (String.map (fun c -> if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '-' then c else '-') natural) in
    (if !base = "" || not (!base.[0] >= 'a' && !base.[0] <= 'z') then base := "a" ^ !base);
    let trim_dashes s =
      let n = ref (String.length s) in
      while !n > 0 && s.[!n - 1] = '-' do decr n done;
      String.sub s 0 !n
    in
    base := trim_dashes !base;
    (if String.length natural > max_len then
       let suffix = "-" ^ hash8 natural in
       let keep = max_len - String.length suffix in
       base := trim_dashes (String.sub !base 0 (min keep (String.length !base))) ^ suffix);
    (if String.length !base > max_len then base := String.sub !base 0 max_len);
    (if not (matches re_id !base) then base := "p-" ^ hash8 natural);
    !base

(* ---- profile allow resolution ---------------------------------------- *)

let resolve_allow (profiles : (string, Yojson.Safe.t) Hashtbl.t) (id : string) : string list option =
  let rec go id stack =
    if List.mem id stack then None
    else
      match Hashtbl.find_opt profiles id with
      | None -> None
      | Some p ->
          let own =
            match field "allow" p with
            | Some (`List ts) ->
                List.filter_map (function `String s when String.trim s <> "" -> Some s | _ -> None) ts
            | _ -> []
          in
          let ext =
            match field "extend" p with
            | Some (`List ts) -> ts
            | _ -> []
          in
          let rec merge acc = function
            | [] -> Some acc
            | t :: rest -> (
                match t with
                | `String target -> (
                    match go target (id :: stack) with
                    | None -> None
                    | Some child -> merge (child @ acc) rest)
                | _ -> None)
          in
          merge own ext
  in
  match go id [] with None -> None | Some xs -> Some (List.sort_uniq String.compare xs)

(* ---- cycle finding (mirrors findCycles: elementary cycles, each starting at
        its smallest node, DFS only through nodes > start) ------------------ *)

let find_cycles (nodes : string list) (edges : string -> string list) : string list list =
  let sorted = List.sort_uniq String.compare nodes in
  let found = ref [] in
  let seen = Hashtbl.create 8 in
  List.iter
    (fun start ->
      let rec walk stack on_stack node =
        List.iter
          (fun next ->
            if next = start then (
              let cycle = List.rev stack @ [ start ] in
              let key = String.concat "\000" cycle in
              if not (Hashtbl.mem seen key) then (
                Hashtbl.add seen key ();
                found := cycle :: !found))
            else if String.compare next start > 0 && not (List.mem next on_stack) then
              walk (next :: stack) (next :: on_stack) next)
          (edges node)
      in
      walk [ start ] [ start ] start)
    sorted;
  List.sort
    (fun a b -> String.compare (String.concat "," a) (String.concat "," b))
    (List.rev !found)

(* ---- template variables ---------------------------------------------- *)

let template_vars text =
  let re = Str.regexp "{{[^{}]*}}" in
  let rec scan pos acc =
    try
      let p = Str.search_forward re text pos in
      let m = Str.matched_string text in
      let name = String.trim (String.sub m 2 (String.length m - 4)) in
      scan (p + String.length m) (name :: acc)
    with Not_found -> List.rev acc
  in
  scan 0 []

(* ---- validation ------------------------------------------------------ *)

let validate (raw : Yojson.Safe.t) : (unit, Yojson.Safe.t list) result =
  let errors = ref [] in
  let err code path message = errors := make_error code path message :: !errors in
  let minimal = field "mode" raw = Some (`String "minimal") in
  if raw = `Null then err "E_MANIFEST_SCHEMA" "" "manifest is empty"
  else if not (is_plain_object raw) then err "E_MANIFEST_SCHEMA" "" "manifest must be a YAML mapping (object)"
  else begin
    let fields = assoc_fields raw in
    List.iter
      (fun (k, _) ->
        if not (member k top_level_keys) then
          err "E_UNKNOWN_FIELD" k (Printf.sprintf "unknown top-level field \"%s\" (allowed: %s)" k (String.concat ", " top_level_keys)))
      fields;
    (match field "mode" raw with
     | Some (`String ("strict" | "minimal")) | None -> ()
     | Some _ -> err "E_MANIFEST_SCHEMA" "mode" "\"mode\" must be \"strict\" (default) or \"minimal\"");
    (match field "dsl" raw with
     | None -> err "E_MANIFEST_SCHEMA" "dsl" "missing required field \"dsl\""
     | Some (`String s) when s = dsl_id -> ()
     | Some v -> err "E_MANIFEST_SCHEMA" "dsl" (Printf.sprintf "\"dsl\" must be exactly \"%s\" (got %s)" dsl_id (json_string v)));
    (match field "name" raw with
     | None -> err "E_MANIFEST_SCHEMA" "name" "missing required field \"name\""
     | Some (`String s) when matches re_name s -> ()
     | Some v -> err "E_MANIFEST_SCHEMA" "name" (Printf.sprintf "\"name\" must match %s (got %s)" "^[a-z][a-z0-9-]{1,47}$" (json_string v)));
    (match field "version" raw with
     | None -> err "E_MANIFEST_SCHEMA" "version" "missing required field \"version\""
     | Some (`String s) when matches re_semver s -> ()
     | Some v -> err "E_MANIFEST_SCHEMA" "version" (Printf.sprintf "\"version\" must be a semantic version (got %s)" (json_string v)));
    (match field "category" raw with
     | None when not minimal -> err "E_MANIFEST_SCHEMA" "category" "missing required field \"category\""
     | Some v when not (is_non_empty_string v) -> err "E_MANIFEST_SCHEMA" "category" "\"category\" must be a non-empty string"
     | _ -> ());
    (match field "tags" raw with
     | None when not minimal -> err "E_MANIFEST_SCHEMA" "tags" "missing required field \"tags\""
     | Some (`List ts) ->
         List.iteri (fun i t -> if not (is_non_empty_string t) then err "E_MANIFEST_SCHEMA" (Printf.sprintf "tags[%d]" i) "tag must be a non-empty string") ts
     | Some _ -> err "E_MANIFEST_SCHEMA" "tags" "\"tags\" must be an array of non-empty strings"
     | None -> ());
    (* defaults *)
    (match field "defaults" raw with
     | None -> ()
     | Some d ->
         if not (is_plain_object d) then err "E_MANIFEST_SCHEMA" "defaults" "\"defaults\" must be an object"
         else (
           List.iter
             (fun (k, _) ->
               if not (member k defaults_keys) then
                 err "E_UNKNOWN_FIELD" ("defaults." ^ k) (Printf.sprintf "unknown defaults field \"%s\" (allowed: %s)" k (String.concat ", " defaults_keys)))
             (assoc_fields d);
           (match field "maxDepth" d with
            | None -> ()
            | Some v -> (
                match int_opt v with
                | Some i when i >= 0 && i <= 5 -> ()
                | _ -> err "E_MANIFEST_SCHEMA" "defaults.maxDepth" "\"defaults.maxDepth\" must be an integer between 0 and 5"));
           (match field "profile" d with
            | None -> ()
            | Some (`String s) when matches re_id s -> ()
            | Some _ -> err "E_MANIFEST_SCHEMA" "defaults.profile" (Printf.sprintf "\"defaults.profile\" must match %s" "^[a-z][a-z0-9-]*$"))));
    (* profiles *)
    let profile_ids = ref [] in
    let profile_tbl = Hashtbl.create 8 in
    (match field "profiles" raw with
     | None when not minimal -> err "E_MANIFEST_SCHEMA" "profiles" "missing required field \"profiles\""
     | None -> ()
     | Some p when not (is_plain_object p) -> err "E_MANIFEST_SCHEMA" "profiles" "\"profiles\" must be an object"
     | Some p ->
         let ids = List.map fst (assoc_fields p) in
         if ids = [] && not minimal then err "E_MANIFEST_SCHEMA" "profiles" "\"profiles\" must define at least one profile";
         List.iter
           (fun id ->
             if not (matches re_id id) then
               err "E_MANIFEST_SCHEMA" ("profiles." ^ id) (Printf.sprintf "profile id must match %s (got %s)" "^[a-z][a-z0-9-]*$" (json_string (`String id)))
             else (
               profile_ids := id :: !profile_ids;
               Hashtbl.add profile_tbl id (List.assoc id (assoc_fields p));
               let base = "profiles." ^ id in
               let pv = List.assoc id (assoc_fields p) in
               if not (is_plain_object pv) then err "E_MANIFEST_SCHEMA" base "profile must be an object"
               else begin
                 List.iter
                   (fun (k, _) ->
                     if not (member k profile_keys) then
                       err "E_UNKNOWN_FIELD" (base ^ "." ^ k) (Printf.sprintf "unknown profile field \"%s\" (allowed: %s)" k (String.concat ", " profile_keys)))
                   (assoc_fields pv);
                 (match field "description" pv with
                  | None -> if not minimal then err "E_MANIFEST_SCHEMA" (base ^ ".description") "missing required field \"description\""
                  | Some v when not (is_non_empty_string v) -> err "E_MANIFEST_SCHEMA" (base ^ ".description") "\"description\" must be a non-empty string"
                  | _ -> ());
                 (match field "allow" pv with
                  | None -> ()
                  | Some (`List ts) ->
                      List.iteri (fun i t -> if not (is_non_empty_string t) then err "E_MANIFEST_SCHEMA" (Printf.sprintf "%s.allow[%d]" base i) "tool name must be a non-empty string") ts
                  | Some _ -> err "E_MANIFEST_SCHEMA" (base ^ ".allow") "\"allow\" must be an array of tool-name strings");
                 (match field "extend" pv with
                  | None -> ()
                  | Some (`List ts) ->
                      List.iteri (fun i t -> if not (is_string t) then err "E_MANIFEST_SCHEMA" (Printf.sprintf "%s.extend[%d]" base i) "extend entry must be a profile id string") ts
                  | Some _ -> err "E_MANIFEST_SCHEMA" (base ^ ".extend") "\"extend\" must be an array of profile ids")
               end))
           ids);
    let profile_ids = List.rev !profile_ids in
    (* roles *)
    let role_ids = ref [] in
    let role_tbl = Hashtbl.create 8 in
    (match field "roles" raw with
     | None -> err "E_MANIFEST_SCHEMA" "roles" "missing required field \"roles\""
     | Some r when not (is_plain_object r) -> err "E_MANIFEST_SCHEMA" "roles" "\"roles\" must be an object"
     | Some r ->
         let ids = List.map fst (assoc_fields r) in
         if ids = [] then err "E_MANIFEST_SCHEMA" "roles" "\"roles\" must define at least one role";
         List.iter
           (fun id ->
             if not (matches re_id id) then
               err "E_MANIFEST_SCHEMA" ("roles." ^ id) (Printf.sprintf "role id must match %s (got %s)" "^[a-z][a-z0-9-]*$" (json_string (`String id)))
             else (
               role_ids := id :: !role_ids;
               let rv = List.assoc id (assoc_fields r) in
               Hashtbl.add role_tbl id rv;
               let base = "roles." ^ id in
               if not (is_plain_object rv) then err "E_MANIFEST_SCHEMA" base "role must be an object"
               else begin
                 List.iter
                   (fun (k, _) ->
                     if not (member k role_keys) && not (minimal && k = "allow") then
                       let hint = if member k unsupported_role_fields then " (unsupported in v1; presets are not security sandboxes)" else "" in
                       err "E_UNKNOWN_FIELD" (base ^ "." ^ k) (Printf.sprintf "unknown role field \"%s\"%s (allowed: %s)" k hint (String.concat ", " role_keys)))
                   (assoc_fields rv);
                 List.iter
                   (fun fld ->
                     if minimal && field fld rv = None then ()
                     else
                       match field fld rv with
                       | None -> err "E_MANIFEST_SCHEMA" (base ^ "." ^ fld) (Printf.sprintf "missing required field \"%s\"" fld)
                       | Some v when not (is_non_empty_string v) -> err "E_MANIFEST_SCHEMA" (base ^ "." ^ fld) (Printf.sprintf "\"%s\" must be a non-empty string" fld)
                       | _ -> ())
                   [ "name"; "description"; "purpose" ];
                 if field "profile" rv = None && field "allow" rv = None && not minimal then (
                   let has_default =
                     match field "defaults" raw with Some d -> (match field "profile" d with Some (`String s) when matches re_id s -> true | _ -> false) | None -> false
                   in
                   if not has_default then err "E_MANIFEST_SCHEMA" (base ^ ".profile") "missing required field \"profile\"");
                 (match field "delegatesTo" rv with
                  | None -> ()
                  | Some (`List ts) ->
                      List.iteri (fun i t -> if not (is_string t) then err "E_MANIFEST_SCHEMA" (Printf.sprintf "%s.delegatesTo[%d]" base i) "delegate must be a role id string") ts
                  | Some _ -> err "E_MANIFEST_SCHEMA" (base ^ ".delegatesTo") "\"delegatesTo\" must be an array of role ids");
                 (match field "skills" rv with
                  | None -> ()
                  | Some (`List ss) ->
                      let seen = Hashtbl.create 8 in
                      List.iteri
                        (fun i s ->
                          if not (is_non_empty_string s) then err "E_MANIFEST_SCHEMA" (Printf.sprintf "%s.skills[%d]" base i) "skill must be a non-empty string"
                          else
                            let sname = match s with `String x -> x | _ -> "" in
                            if minimal && not (matches re_kebab sname) then err "E_MANIFEST_SCHEMA" (Printf.sprintf "%s.skills[%d]" base i) "skill must be a kebab-case skill name"
                            else if minimal && Hashtbl.mem seen sname then err "E_DUPLICATE_ENTRY" (Printf.sprintf "%s.skills[%d]" base i) (Printf.sprintf "duplicate skill \"%s\" in roles.%s.skills" sname id);
                          (match s with `String x -> Hashtbl.replace seen x () | _ -> ()))
                        ss
                  | Some _ -> err "E_MANIFEST_SCHEMA" (base ^ ".skills") "\"skills\" must be an array of non-empty strings")
               end))
           ids);
    let role_ids = List.rev !role_ids in
    (* ---- cross references ------------------------------------------- *)
    let profile_set = List.sort_uniq String.compare profile_ids in
    let role_set = List.sort_uniq String.compare role_ids in
    (* profile extends *)
    List.iter
      (fun id ->
        match Hashtbl.find_opt profile_tbl id with
        | Some p -> (
            match field "extend" p with
            | Some (`List ts) ->
                let seen = Hashtbl.create 8 in
                List.iteri
                  (fun i target ->
                    let path = Printf.sprintf "profiles.%s.extend[%d]" id i in
                    match target with
                    | `String t when matches re_id t ->
                        if Hashtbl.mem seen t then
                          err "E_DUPLICATE_ENTRY" path (Printf.sprintf "duplicate extend entry \"%s\" in profiles.%s.extend" t id);
                        Hashtbl.replace seen t ();
                        if t = id then err "E_CYCLE" path (Printf.sprintf "profile \"%s\" cannot extend itself" id)
                        else if not (member t profile_set) then
                          err "E_UNKNOWN_REF" path (Printf.sprintf "unknown profile \"%s\" referenced by profiles.%s.extend" t id)
                    | v -> err "E_MANIFEST_SCHEMA" path (Printf.sprintf "extend entry must be a profile id (got %s)" (json_string v)))
                  ts
            | _ -> ())
        | None -> ())
      profile_ids;
    (* duplicate allow entries *)
    List.iter
      (fun id ->
        match Hashtbl.find_opt profile_tbl id with
        | Some p -> (
            match field "allow" p with
            | Some (`List ts) ->
                let seen = Hashtbl.create 8 in
                List.iteri
                  (fun i tool ->
                    let path = Printf.sprintf "profiles.%s.allow[%d]" id i in
                    match tool with
                    | `String t when String.trim t <> "" ->
                        if Hashtbl.mem seen t then
                          err "E_DUPLICATE_ENTRY" path (Printf.sprintf "duplicate allow entry \"%s\" in profiles.%s.allow" t id);
                        Hashtbl.replace seen t ()
                    | _ -> ())
                  ts
            | _ -> ())
        | None -> ())
      profile_ids;
    (* profile cycles *)
    let profile_edges id =
      match Hashtbl.find_opt profile_tbl id with
      | Some p -> (
          match field "extend" p with
          | Some (`List ts) ->
              List.filter_map
                (function `String t when member t profile_set && t <> id -> Some t | _ -> None)
                ts
          | _ -> [])
      | None -> []
    in
    List.iter
      (fun cycle ->
        let msg = "profile extend cycle: " ^ String.concat " -> " cycle in
        err "E_CYCLE" (List.hd cycle ^ ".extend") msg)
      (find_cycles profile_ids profile_edges);
    (* resolved allowlist emptiness *)
    List.iter
      (fun id ->
        match Hashtbl.find_opt profile_tbl id with
        | Some p when is_plain_object p ->
            let has_extend = match field "extend" p with Some (`List (_ :: _)) -> true | _ -> false in
            let own_allow =
              match field "allow" p with
              | Some (`List ts) -> List.filter (function `String t when String.trim t <> "" -> true | _ -> false) ts
              | _ -> []
            in
            if minimal then ()
            else if not has_extend then (
              if own_allow = [] then err "E_EMPTY_ALLOW" ("profiles." ^ id) (Printf.sprintf "profile \"%s\" has no extends and no allowlist entries" id))
            else (
              match resolve_allow profile_tbl id with
              | None -> ()
              | Some [] -> err "E_EMPTY_ALLOW" ("profiles." ^ id) (Printf.sprintf "profile \"%s\" resolves to an empty allowlist" id)
              | Some _ -> ())
        | _ -> ())
      profile_ids;
    (* defaults.profile ref *)
    (match field "defaults" raw with
     | Some d when is_plain_object d -> (
         match field "profile" d with
         | Some (`String s) when matches re_id s && not (member s profile_set) ->
             err "E_UNKNOWN_REF" "defaults.profile" (Printf.sprintf "unknown profile \"%s\" referenced by defaults.profile" s)
         | _ -> ())
     | _ -> ());
    (* roles cross refs *)
    let preset_owners = Hashtbl.create 8 in
    let default_profile =
      match field "defaults" raw with
      | Some d -> (match field "profile" d with Some (`String s) when matches re_id s -> Some s | _ -> None)
      | None -> None
    in
    List.iter
      (fun id ->
        match Hashtbl.find_opt role_tbl id with
        | Some r when is_plain_object r -> (
            let effective_profile =
              match field "profile" r with
              | Some v -> Some v
              | None -> Option.map (fun s -> `String s) default_profile
            in
            (match effective_profile with
             | Some (`String s) when matches re_id s ->
                 if not (member s profile_set) then
                   err "E_UNKNOWN_REF" ("roles." ^ id ^ ".profile") (Printf.sprintf "unknown profile \"%s\" referenced by role \"%s\"" s id)
             | Some _ -> err "E_MANIFEST_SCHEMA" ("roles." ^ id ^ ".profile") (Printf.sprintf "profile reference must match %s" "^[a-z][a-z0-9-]*$")
             | None -> ());
            (match field "preset" r with
             | Some (`String s) when matches re_id s -> (
                 match Hashtbl.find_opt preset_owners s with
                 | Some owner -> err "E_BAD_PRESET" ("roles." ^ id ^ ".preset") (Printf.sprintf "preset \"%s\" is already used by role \"%s\"" s owner)
                 | None -> Hashtbl.add preset_owners s id)
             | Some v -> err "E_BAD_PRESET" ("roles." ^ id ^ ".preset") (Printf.sprintf "preset must match %s (got %s)" "^[a-z][a-z0-9-]*$" (json_string v))
             | None -> ());
            (if minimal then (
               match field "allow" r with
               | None -> ()
               | Some (`List ts) ->
                   let seen = Hashtbl.create 8 in
                   List.iteri
                     (fun i tool ->
                       let path = Printf.sprintf "roles.%s.allow[%d]" id i in
                       match tool with
                       | `String t when String.trim t <> "" ->
                           if Hashtbl.mem seen t then err "E_DUPLICATE_ENTRY" path (Printf.sprintf "duplicate allow entry \"%s\" in roles.%s.allow" t id);
                           Hashtbl.replace seen t ()
                       | _ -> err "E_MANIFEST_SCHEMA" path "tool name must be a non-empty string")
                     ts
               | Some _ -> err "E_MANIFEST_SCHEMA" ("roles." ^ id ^ ".allow") "\"allow\" must be an array of tool names"));
            (match field "delegatesTo" r with
             | Some (`List ts) ->
                 let seen = Hashtbl.create 8 in
                 List.iteri
                   (fun i target ->
                     let path = Printf.sprintf "roles.%s.delegatesTo[%d]" id i in
                     match target with
                     | `String t when matches re_id t ->
                         if Hashtbl.mem seen t then
                           err "E_DUPLICATE_ENTRY" path (Printf.sprintf "duplicate delegate \"%s\" in roles.%s.delegatesTo" t id);
                         Hashtbl.replace seen t ();
                         if t = id then err "E_CYCLE" path (Printf.sprintf "role \"%s\" cannot delegate to itself" id)
                         else if not (member t role_set) then
                           err "E_UNKNOWN_REF" path (Printf.sprintf "unknown role \"%s\" referenced by roles.%s.delegatesTo" t id)
                     | v -> err "E_MANIFEST_SCHEMA" path (Printf.sprintf "delegate must be a role id (got %s)" (json_string v)))
                   ts
             | _ -> ()))
        | _ -> ())
      role_ids;
    (* role delegation cycles *)
    let role_edges id =
      match Hashtbl.find_opt role_tbl id with
      | Some r -> (
          match field "delegatesTo" r with
          | Some (`List ts) ->
              List.filter_map (function `String t when member t role_set && t <> id -> Some t | _ -> None) ts
          | _ -> [])
      | None -> []
    in
    List.iter
      (fun cycle ->
        let msg = "role delegation cycle: " ^ String.concat " -> " cycle in
        err "E_CYCLE" (List.hd cycle ^ ".delegatesTo") msg)
      (find_cycles role_ids role_edges);
    (* maxDepth rules *)
    let default_depth =
      match field "defaults" raw with
      | Some d when is_plain_object d -> (match field "maxDepth" d with Some (`Int i) when i >= 0 && i <= 5 -> Some i | _ -> None)
      | _ -> None
    in
    List.iter
      (fun id ->
        match Hashtbl.find_opt role_tbl id with
        | Some r when is_plain_object r ->
            let has_delegates = match field "delegatesTo" r with Some (`List (_ :: _)) -> true | _ -> false in
            let depth = match field "maxDepth" r with Some v -> Some v | None -> Option.map (fun i -> `Int i) default_depth in
            (match depth with
             | Some v -> (
                 match int_opt v with
                 | Some d when d >= 0 && d <= 5 ->
                     if has_delegates && d < 1 then
                       err "E_DELEGATE_DEPTH" ("roles." ^ id ^ ".maxDepth")
                         (Printf.sprintf "role \"%s\" delegates to others so maxDepth must be >= 1 (got %d)" id d)
                 | _ ->
                     err "E_DELEGATE_DEPTH" ("roles." ^ id ^ ".maxDepth")
                       (Printf.sprintf "maxDepth must be an integer between 0 and 5 (got %s)" (json_string v)))
             | None ->
                 if has_delegates then
                   err "E_DELEGATE_DEPTH" ("roles." ^ id ^ ".maxDepth")
                     (Printf.sprintf "role \"%s\" delegates to others so maxDepth is required and must be >= 1" id))
        | _ -> ())
      role_ids;
    (* generated preset collisions *)
    (match field "name" raw with
     | Some (`String name) when matches re_name name && is_plain_object (Option.value ~default:`Null (field "roles" raw)) -> (
         let explicit = Hashtbl.create 8 in
         List.iter
           (fun id ->
             match Hashtbl.find_opt role_tbl id with
             | Some r -> (match field "preset" r with Some (`String p) when matches re_id p -> Hashtbl.replace explicit p id | _ -> ())
             | None -> ())
           role_ids;
         List.iter
           (fun id ->
             match Hashtbl.find_opt role_tbl id with
             | Some r ->
                 (match field "preset" r with
                  | Some (`String p) when matches re_id p -> ()
                  | _ ->
                      let preset = default_preset name id in
                      (match Hashtbl.find_opt explicit preset with
                       | Some other when other <> id ->
                           err "E_BAD_PRESET" ("roles." ^ id ^ ".preset")
                             (Printf.sprintf "generated preset \"%s\" collides with explicit preset of role \"%s\"" preset other)
                       | _ -> ()))
             | None -> ())
           role_ids)
     | _ -> ());
    (* template variables *)
    List.iter
      (fun id ->
        match Hashtbl.find_opt role_tbl id with
        | Some r when is_plain_object r ->
            List.iter
              (fun fld ->
                if not (minimal && field fld r = None) then
                  match field fld r with
                  | Some (`String text) ->
                      List.iter
                        (fun name ->
                          err "E_TEMPLATE_VAR" ("roles." ^ id ^ "." ^ fld)
                            (Printf.sprintf "template variable \"{{%s}}\" is not supported in v1 free-text fields" name))
                        (template_vars text)
                  | _ -> ())
              [ "name"; "description"; "purpose" ]
        | _ -> ())
      role_ids
  end;
  let sorted = sort_errors (List.rev !errors) in
  if sorted = [] then Ok () else Error sorted

(* ---- normalization --------------------------------------------------- *)

let sort_json_keys j =
  let rec go = function
    | `Assoc f -> `Assoc (List.map (fun (k, v) -> (k, go v)) (List.sort (fun (a, _) (b, _) -> String.compare a b) f))
    | `List l -> `List (List.map go l)
    | v -> v
  in
  go j

let normalize (raw : Yojson.Safe.t) : (Yojson.Safe.t, Yojson.Safe.t list) result =
  match validate raw with
  | Error errs -> Error errs
  | Ok () ->
      let minimal = field "mode" raw = Some (`String "minimal") in
      let default_max_depth = match field "defaults" raw with Some d -> field "maxDepth" d | None -> None in
      let default_profile = match field "defaults" raw with Some d -> field "profile" d | None -> None in
      let raw_profiles = match field "profiles" raw with Some (`Assoc f) -> f | _ -> [] in
      let profiles_tbl = Hashtbl.create 8 in
      List.iter (fun (k, v) -> Hashtbl.add profiles_tbl k v) raw_profiles;
      let profiles = Hashtbl.create 8 in
      let rec resolve_minimal id =
        match Hashtbl.find_opt profiles id with
        | Some p -> Option.value ~default:`Null (field "allow" p)
        | None -> (
            match List.assoc_opt id raw_profiles with
            | None -> `Null
            | Some p ->
                let own = match field "allow" p with Some (`List ts) -> Some (List.map (function `String s -> s | _ -> "") ts) | _ -> None in
                let extend = match field "extend" p with Some (`List ts) -> List.sort (fun a b -> String.compare (match a with `String s -> s | _ -> "") (match b with `String s -> s | _ -> "")) ts | _ -> [] in
                let allow = ref (Option.map (fun xs -> List.sort_uniq String.compare xs) own) in
                List.iter
                  (fun t ->
                    match t with
                    | `String target -> (
                        match resolve_minimal target with
                        | `List child ->
                            let child = List.filter_map (function `String s -> Some s | _ -> None) child in
                            let base = match !allow with Some xs -> xs | None -> [] in
                            allow := Some (List.sort_uniq String.compare (base @ child))
                        | _ -> ())
                    | _ -> ())
                  extend;
                let desc = match field "description" p with Some (`String s) -> s | _ -> "Tool profile " ^ id in
                Hashtbl.add profiles id
                  (`Assoc [ ("description", `String desc); ("allow", match !allow with Some xs -> `List (List.map (fun s -> `String s) xs) | None -> `Null); ("extend", `List extend) ]);
                (match !allow with Some xs -> `List (List.map (fun s -> `String s) xs) | None -> `Null))
      in
      List.iter
        (fun (id, p) ->
          if minimal then ignore (resolve_minimal id)
          else
            let allow =
              match resolve_allow profiles_tbl id with
              | Some xs -> `List (List.map (fun s -> `String s) xs)
              | None -> `Null
            in
            let extend =
              match field "extend" p with
              | Some (`List ts) -> List.sort (fun a b -> String.compare (match a with `String s -> s | _ -> "") (match b with `String s -> s | _ -> "")) ts
              | _ -> []
            in
            Hashtbl.replace profiles id
              (`Assoc [ ("description", Option.value ~default:(`String "") (field "description" p)); ("allow", allow); ("extend", `List extend) ]))
        (List.sort (fun (a, _) (b, _) -> String.compare a b) raw_profiles);
      let raw_roles = match field "roles" raw with Some (`Assoc f) -> f | _ -> [] in
      let roles = Hashtbl.create 8 in
      List.iter
        (fun (id, r) ->
          let delegates_to = match field "delegatesTo" r with Some (`List ts) -> ts | _ -> [] in
          let max_depth = match field "maxDepth" r with Some v -> v | None -> Option.value ~default:(`Int 0) default_max_depth in
          let profile = match field "profile" r with Some v -> Some v | None -> default_profile in
          let preset =
            match field "preset" r with
            | Some (`String p) -> p
            | _ -> default_preset (match field "name" raw with Some (`String s) -> s | _ -> "") id
          in
          let skills = match field "skills" r with Some (`List ss) -> ss | _ -> [] in
          let allow =
            match field "allow" r with
            | Some (`List ts) -> `List (List.map (fun s -> `String s) (List.sort_uniq String.compare (List.filter_map (function `String s -> Some s | _ -> None) ts)))
            | Some v -> v
            | None -> (
                match profile with
                | None -> `Null
                | Some (`String pid) -> (match Hashtbl.find_opt profiles pid with Some p -> Option.value ~default:`Null (field "allow" p) | None -> `Null)
                | Some _ -> `Null)
          in
          let base =
            [
              ("name", Option.value ~default:(`String id) (field "name" r));
              ("description", Option.value ~default:(`String ("Agent role " ^ id)) (field "description" r));
              ("purpose", Option.value ~default:(`String ("Handle tasks according to the name, description, and available capabilities for role " ^ id ^ ".")) (field "purpose" r));
              ("preset", `String preset);
              ("profile", Option.value ~default:`Null profile);
              ("delegatesTo", `List delegates_to);
              ("maxDepth", max_depth);
              ("skills", `List skills);
              ("allow", allow);
            ]
          in
          let base = if minimal then ("mode", `String "minimal") :: List.filter (fun (k, v) -> not (k = "profile" && v = `Null)) base else base in
          Hashtbl.replace roles id (`Assoc base))
        (List.sort (fun (a, _) (b, _) -> String.compare a b) raw_roles);
      let model =
        [
          ("dsl", Option.value ~default:`Null (field "dsl" raw));
          ("name", Option.value ~default:`Null (field "name" raw));
          ("version", Option.value ~default:`Null (field "version" raw));
          ("category", Option.value ~default:(`String "general") (field "category" raw));
          ("tags", match field "tags" raw with Some (`List ts) -> `List ts | _ -> `List []);
          ("profiles", `Assoc (Hashtbl.fold (fun k v acc -> (k, v) :: acc) profiles []));
          ("roles", `Assoc (Hashtbl.fold (fun k v acc -> (k, v) :: acc) roles []));
        ]
      in
      let model =
        match field "defaults" raw with
        | Some d when is_plain_object d ->
            let fields = List.filter_map (fun k -> Option.map (fun v -> (k, v)) (field k d)) [ "maxDepth"; "profile" ] in
            ("defaults", `Assoc fields) :: model
        | _ -> model
      in
      let model = if minimal then ("mode", `String "minimal") :: model else model in
      Ok (sort_json_keys (`Assoc model))

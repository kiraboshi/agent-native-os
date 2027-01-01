(** HTTP JSON API: routing, auth, limits, envelope, logging. See http.mli. *)

module Arg = struct
  type t = Str of string | Int of int | Bool of bool | Str_list of string list

  let string name = function
    | Str s -> Ok s
    | _ -> Error (Err.make Err.Wrong_type (Printf.sprintf "%s must be a string" name))

  let int name = function
    | Int n -> Ok n
    | _ -> Error (Err.make Err.Wrong_type (Printf.sprintf "%s must be an integer" name))

  let bool name = function
    | Bool b -> Ok b
    | _ -> Error (Err.make Err.Wrong_type (Printf.sprintf "%s must be a boolean" name))

  let string_list name = function
    | Str_list l -> Ok l
    | _ -> Error (Err.make Err.Wrong_type (Printf.sprintf "%s must be a list of strings" name))
end

type ctx = { token : Store_sig.token; principal : Store_sig.principal }

type auth =
  | Anonymous
  | Bearer of { token : string; ctx : ctx }

module Api = struct
  type t = {
    authenticate : string -> (ctx, Err.t) result;
    health : unit -> (Yojson.Safe.t, Err.t) result;
    list_bases : ctx:ctx -> unit -> (Yojson.Safe.t, Err.t) result;
    get_base : ctx:ctx -> kb:string -> (Yojson.Safe.t, Err.t) result;
    pages_list :
      ctx:ctx -> kb:string -> path:string option ->
      limit:int option -> offset:int option -> (Yojson.Safe.t, Err.t) result;
    read_page :
      ctx:ctx -> kb:string -> path:string ->
      max_bytes:int option -> (Yojson.Safe.t, Err.t) result;
    read_ref :
      ctx:ctx -> ref_ :string -> max_bytes:int option ->
      (Yojson.Safe.t, Err.t) result;
    search :
      ctx:ctx -> kb:string -> q:string -> limit:int option ->
      project:string option -> engine:string option -> origin:string option ->
      (Yojson.Safe.t, Err.t) result;
    search_all :
      ctx:ctx -> q:string -> limit:int option ->
      per_kb_limit:int option -> boundary_type:string option ->
      source_mode:string option -> project:string option -> engine:string option ->
      origin:string option -> (Yojson.Safe.t, Err.t) result;
    discovery :
      ctx:ctx -> kb:string -> refresh:bool -> reindex:bool ->
      (Yojson.Safe.t, Err.t) result;
    discovery_all :
      ctx:ctx -> boundary_type:string option ->
      source_mode:string option -> refresh:bool -> (Yojson.Safe.t, Err.t) result;
    page_links :
      ctx:ctx -> kb:string -> path:string -> resolve:bool ->
      (Yojson.Safe.t, Err.t) result;
    links_ref :
      ctx:ctx -> ref_ :string -> resolve:bool ->
      (Yojson.Safe.t, Err.t) result;
    hypertext_ref :
      ctx:ctx -> ref_ :string -> (Yojson.Safe.t, Err.t) result;
    backlinks_ref :
      ctx:ctx -> ref_ :string -> limit:int option ->
      (Yojson.Safe.t, Err.t) result;
    entrypoints :
      ctx:ctx -> kb:string -> limit:int option ->
      (Yojson.Safe.t, Err.t) result;
    unresolved :
      ctx:ctx -> kb:string -> limit:int option ->
      (Yojson.Safe.t, Err.t) result;
    graph :
      ctx:ctx -> kb:string -> type_:string option ->
      (Yojson.Safe.t, Err.t) result;
    write_page :
      ctx:ctx -> kb:string -> page:string -> content:string ->
      (Yojson.Safe.t, Err.t) result;
    status : ctx:ctx -> unit -> (Yojson.Safe.t, Err.t) result;
    projects_list :
      ctx:ctx -> unit -> (Yojson.Safe.t, Err.t) result;
    project_register :
      ctx:ctx -> root:string -> name:string option ->
      ref_ :string option -> path:string option -> description:string option ->
      (Yojson.Safe.t, Err.t) result;
    project_remove :
      ctx:ctx -> id:string -> (Yojson.Safe.t, Err.t) result;
    base_remove :
      ctx:ctx -> kb:string -> (Yojson.Safe.t, Err.t) result;
    sync :
      ctx:ctx -> kb:string -> force:bool ->
      (Yojson.Safe.t, Err.t) result;
    rebuild :
      ctx:ctx -> kb:string -> extractor_version:string option ->
      reason:string option -> (Yojson.Safe.t, Err.t) result;
    generations :
      ctx:ctx -> kb:string -> (Yojson.Safe.t, Err.t) result;
    jobs :
      ctx:ctx -> limit:int option -> status:string option ->
      (Yojson.Safe.t, Err.t) result;
    content_resolve :
      ctx:ctx -> kb:string -> path:string ->
      revision:string option -> (Yojson.Safe.t, Err.t) result;
    memory_sync : ctx:ctx -> unit -> (Yojson.Safe.t, Err.t) result;
    memory_wake :
      ctx:ctx -> project:string option -> cwd:string option ->
      max_lines:int option -> max_bytes:int option ->
      verbatim_lines:int option -> (Yojson.Safe.t, Err.t) result;
  }
end

module Val = struct
  type kind = K_string | K_int of int * int | K_bool | K_string_list

  type prop = {
    name : string;
    kind : kind;
    required : bool;
    enum : string list option;
    max_len : int option;
  }

  let max_str = 16384

  let string ?enum ?(required = false) ?(max_len = max_str) name =
    { name; kind = K_string; required; enum; max_len = Some max_len }

  let int ?(required = false) ~min ~max name =
    { name; kind = K_int (min, max); required; enum = None; max_len = None }

  let bool ?(required = false) name =
    { name; kind = K_bool; required; enum = None; max_len = None }

  let string_list ?(required = false) name =
    { name; kind = K_string_list; required; enum = None; max_len = Some max_str }

  let kind_name = function
    | K_string -> "a string"
    | K_int _ -> "an integer"
    | K_bool -> "a boolean"
    | K_string_list -> "a list of strings"

  let err code msg = Error (Err.make code msg)

  let check_string where p s =
    let n = String.length s in
    match p.max_len with
    | Some m when n > m ->
        err Err.Out_of_range
          (Printf.sprintf "%s.%s is too long (%d > %d)" where p.name n m)
    | _ -> (
        match p.enum with
        | Some allowed when not (List.mem s allowed) ->
            err Err.Wrong_type
              (Printf.sprintf "%s.%s must be one of %s" where p.name
                 (String.concat ", " allowed))
        | _ -> Ok s)

  let check_int where p n =
    let lo, hi = match p.kind with K_int (lo, hi) -> (lo, hi) | _ -> assert false in
    if n < lo then
      err Err.Out_of_range
        (Printf.sprintf "%s.%s must be at least %d" where p.name lo)
    else if n > hi then
      err Err.Out_of_range
        (Printf.sprintf "%s.%s must be at most %d" where p.name hi)
    else Ok n

  let json_kind where p j =
    match (p.kind, j) with
    | K_string, `String s -> ( match check_string where p s with Ok s -> Ok (Arg.Str s) | Error e -> Error e)
    | K_int _, `Int n -> ( match check_int where p n with Ok n -> Ok (Arg.Int n) | Error e -> Error e)
    | K_bool, `Bool b -> Ok (Arg.Bool b)
    | K_string_list, `List l ->
        let rec go acc = function
          | [] -> Ok (Arg.Str_list (List.rev acc))
          | `String s :: rest -> (
              match check_string where p s with
              | Ok s -> go (s :: acc) rest
              | Error e -> Error e)
          | _ :: _ ->
              err Err.Wrong_type
                (Printf.sprintf "%s.%s must be a list of strings" where p.name)
        in
        go [] l
    | _ ->
        err Err.Wrong_type
          (Printf.sprintf "%s.%s must be %s" where p.name (kind_name p.kind))

  let json ~where ~props j =
    match j with
    | `Assoc fields -> (
        let names = List.map (fun p -> p.name) props in
        match
          List.find_opt (fun (k, _) -> not (List.mem k names)) fields
        with
        | Some (k, _) ->
            err Err.Unknown_field
              (Printf.sprintf "%s does not accept \"%s\" (accepted: %s)" where k
                 (String.concat ", " names))
        | None -> (
            let vals =
              List.filter_map
                (fun p ->
                  match List.assoc_opt p.name fields with
                  | None -> None
                  | Some v -> Some (p, v))
                props
            in
            let rec go acc = function
              | [] -> Ok (List.rev acc)
              | (p, v) :: rest -> (
                  match json_kind where p v with
                  | Ok a -> go ((p.name, a) :: acc) rest
                  | Error e -> Error e)
            in
            go [] vals))
    | _ ->
        err Err.Wrong_type (Printf.sprintf "%s must be a JSON object" where)

  let int_re = Str.regexp "^-?[0-9]+$"

  let query ~where ~props qs =
    let kv = if qs = "" then [] else Uri.query_of_encoded qs in
    let names = List.map (fun p -> p.name) props in
    let rec find_unknown = function
      | [] -> None
      | (k, _) :: rest ->
          let k = Uri.pct_decode k in
          if List.mem k names then find_unknown rest else Some k
    in
    match find_unknown kv with
    | Some k ->
        err Err.Unknown_field
          (Printf.sprintf "%s does not accept \"%s\" (accepted: %s)" where k
             (String.concat ", " names))
    | None -> (
        let rec go acc = function
          | [] -> Ok (List.rev acc)
          | (k, vs) :: rest -> (
              let p = List.find (fun (pr : prop) -> pr.name = Uri.pct_decode k) props in
              let key = Uri.pct_decode k in
              let raw_vals = List.map Uri.pct_decode vs in
              match raw_vals with
              | [] | _ :: _ :: _ ->
                  Error
                    (Err.make Err.Wrong_type
                       (Printf.sprintf "%s.%s must be given exactly once" where
                          key))
              | [ v ] -> (
                  let res =
                    match p.kind with
                    | K_string -> (
                        match check_string where p v with
                        | Ok s -> Ok (Arg.Str s)
                        | Error e -> Error e)
                    | K_int _ -> (
                        if v = ""
                           || not
                                (Str.string_match int_re v 0
                                && Str.match_end () = String.length v)
                        then
                          Error
                            (Err.make Err.Wrong_type
                               (Printf.sprintf "%s.%s must be an integer"
                                  where key))
                        else
                          match int_of_string_opt v with
                          | None ->
                              Error
                                (Err.make Err.Out_of_range
                                   (Printf.sprintf "%s.%s is out of range"
                                      where key))
                          | Some n -> (
                              match check_int where p n with
                              | Ok n -> Ok (Arg.Int n)
                              | Error e -> Error e))
                    | K_bool -> (
                        match v with
                        | "true" -> Ok (Arg.Bool true)
                        | "false" -> Ok (Arg.Bool false)
                        | _ ->
                            Error
                              (Err.make Err.Wrong_type
                                 (Printf.sprintf "%s.%s must be a boolean"
                                    where key)))
                    | K_string_list -> (
                        match check_string where p v with
                        | Ok s -> Ok (Arg.Str_list [ s ])
                        | Error e -> Error e)
                  in
                  match res with
                  | Ok a -> go ((key, a) :: acc) rest
                  | Error e -> Error e))
        in
        go [] kv)
end

type request = {
  meth : [ `GET | `POST | `DELETE | `OTHER of string ];
  path : string;
  query : string;
  authorization : string option;
  body : string;
}

type response = { status : int; body : Yojson.Safe.t }

type meta = {
  api : Api.t;
  version : string;
  health : unit -> (Yojson.Safe.t, Err.t) result;
  allowed_origins : string list;
}

let max_body_bytes = 65536
let max_header_bytes = 16384
let handler_timeout_seconds = 20.
let default_max_connections = 256
let default_sock_mode = 0o660

(* ---- MCP entry point supplied by [Mcp]; set once at startup to avoid a
   cyclic module dependency (Http -> Mcp -> Http). ---- *)

let err_response (e : Err.t) : response =
  { status = Err.status_of e.code; body = Err.to_json e }

let ok_response (j : Yojson.Safe.t) : response = { status = 200; body = j }

let meth_name = function
  | `GET -> "GET"
  | `POST -> "POST"
  | `DELETE -> "DELETE"
  | `OTHER m -> m

let mcp_handler :
    (meta:meta -> auth:auth -> body:string -> response) ref =
  ref (fun ~meta:_ ~auth:_ ~body:_ ->
      err_response (Err.make Err.Internal "MCP handler is not installed"))

(* Installed by [Mcp] at startup (avoids a cyclic module dependency). *)
let set_mcp_handler f = mcp_handler := f

(* ---- path helpers ---- *)

let strip_prefix ~prefix path =
  let lp = String.length prefix in
  if String.length path >= lp && String.sub path 0 lp = prefix then
    Some (String.sub path lp (String.length path - lp))
  else None

let split_slash s = String.split_on_char '/' s

(** Split "/a/b/c" into ["a";"b";"c"], dropping the empty leading element. *)
let segments s =
  match split_slash s with
  | "" :: rest -> rest
  | rest -> rest

(** Decode a multi-segment path ("pages/docs/a.md"); each segment is
    percent-decoded; "" becomes [None]. *)
let decode_path rest =
  let parts = List.map Uri.pct_decode (segments rest) in
  if parts = [] || List.exists (fun p -> p = "") parts then None
  else Some (String.concat "/" parts)

(* ---- authorization ---- *)

(** Run a handler; any exception becomes [Internal] (never raised past the
    adapter). *)
let guard f =
  match f () with
  | r -> r
  | exception (Eio.Cancel.Cancelled _ as exn) ->
      (* Cancellation (client timeout, shutdown, switch teardown) must never
         be converted into an Internal error response and swallowed. *)
      let bt = Printexc.get_raw_backtrace () in
      Printexc.raise_with_backtrace exn bt
  | exception exn ->
      Error
        (Err.make Err.Internal
           ("internal error (" ^ Printexc.to_string exn ^ ")"))

let q_val name (args : (string * Arg.t) list) = List.assoc_opt name args

let req_str where name args =
  match q_val name args with
  | Some (Arg.Str s) -> Ok s
  | _ ->
      Error (Err.make Err.Missing_required (Printf.sprintf "%s requires \"%s\"" where name))

let opt_str name args =
  match q_val name args with Some (Arg.Str s) -> Some s | _ -> None

let opt_int name args =
  match q_val name args with Some (Arg.Int n) -> Some n | _ -> None

let get_bool name args =
  match q_val name args with Some (Arg.Bool b) -> b | _ -> false

(** Route a request that requires a principal. *)
let route_authed (meta : meta) ~(principal : ctx) ~meth ~path ~query ~body :
    (Yojson.Safe.t, Err.t) result =
  let api = meta.api in
  let with_query where props k =
    match Val.query ~where ~props query with
    | Ok args -> k args
    | Error e -> Error e
  in
  let with_json where props k =
    match Json.of_string body with
    | Error msg ->
        Error (Err.make Err.Wrong_type ("request body is not valid JSON: " ^ msg))
    | Ok j -> (
        match Val.json ~where ~props j with
        | Ok args -> k args
        | Error e -> Error e)
  in
  match (meth, path) with
  | `GET, "/kb/v1/bases" ->
      with_query "knowledge_list" [] (fun _ -> api.list_bases ~ctx:principal ())
  | _ -> (
      match strip_prefix ~prefix:"/kb/v1/bases/" path with
      | Some rest when rest <> "" -> (
          match segments rest with
          | [ kb ] when meth = `GET ->
              let kb = Uri.pct_decode kb in
              with_query "knowledge_get" [] (fun _ -> api.get_base ~ctx:principal ~kb)
          | [ kb ] when meth = `DELETE ->
              let kb = Uri.pct_decode kb in
              with_query "agentkb_base_remove" [] (fun _ -> api.base_remove ~ctx:principal ~kb)
          | [ kb; "pages" ] when meth = `GET ->
              let kb = Uri.pct_decode kb in
              with_query "knowledge_pages_list"
                [
                  Val.string "path";
                  Val.int ~min:1 ~max:300 "limit";
                  Val.int ~min:0 ~max:1000000 "offset";
                ]
                (fun args ->
                  api.pages_list ~ctx:principal ~kb
                    ~path:(opt_str "path" args)
                    ~limit:(opt_int "limit" args)
                    ~offset:(opt_int "offset" args))
          | kb :: "pages" :: tail when meth = `GET ->
              let kb = Uri.pct_decode kb in
              let p = decode_path (String.concat "/" tail) in
              (match p with
              | None ->
                  Error
                    (Err.make Err.Bad_ref "page path is empty or has an empty segment")
              | Some p ->
                  with_query "knowledge_read_page"
                    [ Val.int ~min:1024 ~max:524288 "maxBytes" ]
                    (fun args ->
                      api.read_page ~ctx:principal ~kb ~path:p
                        ~max_bytes:(opt_int "maxBytes" args)))
          | [ kb; "search" ] when meth = `GET ->
              let kb = Uri.pct_decode kb in
              with_query "knowledge_search"
                [
                  Val.string ~required:true "q";
                  Val.int ~min:1 ~max:100 "limit";
                  Val.string "project";
                  Val.string "engine";
                  Val.string "origin";
                ]
                (fun args ->
                  match req_str "knowledge_search" "q" args with
                  | Error e -> Error e
                  | Ok q ->
                      api.search ~ctx:principal ~kb ~q
                        ~limit:(opt_int "limit" args)
                        ~project:(opt_str "project" args)
                        ~engine:(opt_str "engine" args)
                        ~origin:(opt_str "origin" args))
          | [ kb; "discovery" ] when meth = `GET ->
              let kb = Uri.pct_decode kb in
              with_query "knowledge_discovery"
                [ Val.bool "refresh"; Val.bool "reindex" ]
                (fun args ->
                  api.discovery ~ctx:principal ~kb
                    ~refresh:(get_bool "refresh" args)
                    ~reindex:(get_bool "reindex" args))
          | [ kb; "page-links" ] when meth = `GET ->
              let kb = Uri.pct_decode kb in
              with_query "knowledge_links"
                [ Val.string ~required:true "path"; Val.bool "resolve" ]
                (fun args ->
                  match req_str "knowledge_links" "path" args with
                  | Error e -> Error e
                  | Ok p ->
                      api.page_links ~ctx:principal ~kb ~path:p
                        ~resolve:(get_bool "resolve" args))
          | [ kb; "entrypoints" ] when meth = `GET ->
              let kb = Uri.pct_decode kb in
              with_query "knowledge_entrypoints"
                [ Val.int ~min:1 ~max:100 "limit" ]
                (fun args ->
                  api.entrypoints ~ctx:principal ~kb
                    ~limit:(opt_int "limit" args))
          | [ kb; "unresolved" ] when meth = `GET ->
              let kb = Uri.pct_decode kb in
              with_query "knowledge_unresolved_links"
                [ Val.int ~min:1 ~max:500 "limit" ]
                (fun args ->
                  api.unresolved ~ctx:principal ~kb
                    ~limit:(opt_int "limit" args))
          | [ kb; "graph" ] when meth = `GET ->
              let kb = Uri.pct_decode kb in
              with_query "knowledge_graph" [ Val.string "type" ] (fun args ->
                  api.graph ~ctx:principal ~kb ~type_:(opt_str "type" args))
          | [ kb; "write-page" ] when meth = `POST ->
              let kb = Uri.pct_decode kb in
              with_json "knowledge_write_page"
                [
                  Val.string ~required:true "kbName";
                  Val.string ~required:true "page";
                  Val.string ~required:true ~max_len:524288 "content";
                ]
                (fun args ->
                  match (req_str "knowledge_write_page" "page" args, q_val "content" args) with
                  | Ok page, Some (Arg.Str content) ->
                      api.write_page ~ctx:principal ~kb ~page ~content
                  | _ ->
                      Error
                        (Err.make Err.Missing_required
                           "knowledge_write_page requires \"page\" and \"content\""))
          | [ kb; "sync" ] when meth = `POST ->
              let kb = Uri.pct_decode kb in
              with_json "agentkb_sync" [ Val.bool "force" ] (fun args ->
                  api.sync ~ctx:principal ~kb ~force:(get_bool "force" args))
          | [ kb; "rebuild" ] when meth = `POST ->
              let kb = Uri.pct_decode kb in
              with_json "agentkb_rebuild"
                [ Val.string "extractorVersion"; Val.string "reason" ]
                (fun args ->
                  api.rebuild ~ctx:principal ~kb
                    ~extractor_version:(opt_str "extractorVersion" args)
                    ~reason:(opt_str "reason" args))
          | [ kb; "generations" ] when meth = `GET ->
              let kb = Uri.pct_decode kb in
              with_query "agentkb_generations" [] (fun _ ->
                  api.generations ~ctx:principal ~kb)
          | kb :: "content" :: tail when meth = `GET ->
              let kb = Uri.pct_decode kb in
              let p = decode_path (String.concat "/" tail) in
              (match p with
              | None ->
                  Error
                    (Err.make Err.Bad_ref "content path is empty or has an empty segment")
              | Some p ->
                  with_query "agentkb_content_resolve"
                    [ Val.string "revision" ]
                    (fun args ->
                      api.content_resolve ~ctx:principal ~kb ~path:p
                        ~revision:(opt_str "revision" args)))
          | _ -> Error (Err.make Err.Not_found ("no such endpoint: " ^ path)))
      | Some _ -> Error (Err.make Err.Not_found ("no such endpoint: " ^ path))
      | None -> (
          match (meth, path) with
          | `POST, "/kb/v1/refs/resolve" ->
              with_json "knowledge_read_ref"
                [
                  Val.string ~required:true "ref";
                  Val.int ~min:1024 ~max:524288 "maxBytes";
                ]
                (fun args ->
                  match req_str "knowledge_read_ref" "ref" args with
                  | Error e -> Error e
                  | Ok ref_ ->
                      api.read_ref ~ctx:principal ~ref_
                        ~max_bytes:(opt_int "maxBytes" args))
          | `GET, "/kb/v1/search" ->
              with_query "knowledge_search_all"
                [
                  Val.string ~required:true "q";
                  Val.int ~min:1 ~max:100 "limit";
                  Val.int ~min:1 ~max:50 "perKbLimit";
                  Val.string "boundaryType";
                  Val.string "sourceMode";
                  Val.string "project";
                  Val.string "engine";
                  Val.string "origin";
                ]
                (fun args ->
                  match req_str "knowledge_search_all" "q" args with
                  | Error e -> Error e
                  | Ok q ->
                      api.search_all ~ctx:principal ~q
                        ~limit:(opt_int "limit" args)
                        ~per_kb_limit:(opt_int "perKbLimit" args)
                        ~boundary_type:(opt_str "boundaryType" args)
                        ~source_mode:(opt_str "sourceMode" args)
                        ~project:(opt_str "project" args)
                        ~engine:(opt_str "engine" args)
                        ~origin:(opt_str "origin" args))
          | `GET, "/kb/v1/discovery" ->
              with_query "knowledge_discovery_all"
                [ Val.string "boundaryType"; Val.string "sourceMode"; Val.bool "refresh" ]
                (fun args ->
                  api.discovery_all ~ctx:principal
                    ~boundary_type:(opt_str "boundaryType" args)
                    ~source_mode:(opt_str "sourceMode" args)
                    ~refresh:(get_bool "refresh" args))
          | `POST, "/kb/v1/refs/links" ->
              with_json "knowledge_links_ref"
                [ Val.string ~required:true "ref"; Val.bool "resolve" ]
                (fun args ->
                  match req_str "knowledge_links_ref" "ref" args with
                  | Error e -> Error e
                  | Ok ref_ ->
                      api.links_ref ~ctx:principal ~ref_
                        ~resolve:(get_bool "resolve" args))
          | `POST, "/kb/v1/refs/hypertext" ->
              with_json "knowledge_hypertext_ref"
                [ Val.string ~required:true "ref" ]
                (fun args ->
                  match req_str "knowledge_hypertext_ref" "ref" args with
                  | Error e -> Error e
                  | Ok ref_ -> api.hypertext_ref ~ctx:principal ~ref_)
          | `POST, "/kb/v1/refs/backlinks" ->
              with_json "knowledge_backlinks_ref"
                [ Val.string ~required:true "ref"; Val.int ~min:1 ~max:100 "limit" ]
                (fun args ->
                  match req_str "knowledge_backlinks_ref" "ref" args with
                  | Error e -> Error e
                  | Ok ref_ ->
                      api.backlinks_ref ~ctx:principal ~ref_
                        ~limit:(opt_int "limit" args))
          | `GET, "/kb/v1/status" ->
              with_query "agentkb_status" [] (fun _ -> api.status ~ctx:principal ())
          | `GET, "/kb/v1/projects" ->
              with_query "agentkb_project_list" [] (fun _ ->
                  api.projects_list ~ctx:principal ())
          | `POST, "/kb/v1/projects" ->
              with_json "agentkb_project_register"
                [
                  Val.string ~required:true "root";
                  Val.string "name";
                  Val.string "ref";
                  Val.string "path";
                  Val.string "description";
                ]
                (fun args ->
                  match req_str "agentkb_project_register" "root" args with
                  | Error e -> Error e
                  | Ok root ->
                      api.project_register ~ctx:principal ~root
                        ~name:(opt_str "name" args) ~ref_:(opt_str "ref" args)
                        ~path:(opt_str "path" args)
                        ~description:(opt_str "description" args))
          | `DELETE, path' when strip_prefix ~prefix:"/kb/v1/projects/" path' <> None -> (
              match strip_prefix ~prefix:"/kb/v1/projects/" path' with
              | Some id when id <> "" && not (String.contains id '/') ->
                  api.project_remove ~ctx:principal ~id:(Uri.pct_decode id)
              | _ -> Error (Err.make Err.Not_found ("no such endpoint: " ^ path)))
          | `GET, "/kb/v1/jobs" ->
              with_query "agentkb_jobs"
                [ Val.int ~min:1 ~max:500 "limit"; Val.string "status" ]
                (fun args ->
                  api.jobs ~ctx:principal ~limit:(opt_int "limit" args)
                    ~status:(opt_str "status" args))
          | `POST, "/kb/v1/memory/sync" ->
              with_json "agentkb_memory_sync" [] (fun _ -> api.memory_sync ~ctx:principal ())
          | `GET, "/kb/v1/memory/wake" ->
              with_query "agentkb_memory_wake"
                [ Val.string "project"; Val.string "cwd"; Val.int "maxLines" ~min:1 ~max:200; Val.int "maxBytes" ~min:512 ~max:65536; Val.int "verbatimLines" ~min:0 ~max:200 ]
                (fun args ->
                  api.memory_wake ~ctx:principal ~project:(opt_str "project" args)
                    ~cwd:(opt_str "cwd" args) ~max_lines:(opt_int "maxLines" args)
                    ~max_bytes:(opt_int "maxBytes" args)
                    ~verbatim_lines:(opt_int "verbatimLines" args))
          | _ -> Error (Err.make Err.Not_found ("no such endpoint: " ^ path))))

let parse_auth_header (h : string option) : [ `None | `Bearer of string ] =
  match h with
  | None -> `None
  | Some raw ->
      let s = String.trim raw in
      let prefix = "bearer " in
      let lp = String.length prefix in
      if String.length s > lp && String.lowercase_ascii (String.sub s 0 lp) = prefix
      then
        let tok = String.trim (String.sub s lp (String.length s - lp)) in
        if tok = "" then `None else `Bearer tok
      else `None

let authenticate (meta : meta) (h : string option) : (auth, Err.t) result =
  match parse_auth_header h with
  | `None -> Ok Anonymous
  | `Bearer token -> (
      match meta.api.authenticate token with
      | Ok ctx -> Ok (Bearer { token; ctx })
      | Error e -> Error e)

let handle (meta : meta) (req : request) : response =
  let path = req.path in
  if req.meth = `GET && path = "/kb/health" then
    match guard (fun () -> meta.health ()) with
    | Ok j -> ok_response j
    | Error e -> err_response e
  else if
    req.meth = `OTHER "OPTIONS"
    && meta.allowed_origins <> []
    && path = "/kb/mcp"
  then
    (* CORS preflight for browser-based MCP clients. *)
    { status = 204; body = `Null }
  else if String.length req.body > max_body_bytes then
    err_response
      (Err.make Err.Body_too_large
         (Printf.sprintf "request body exceeds %d bytes" max_body_bytes))
  else if req.meth = `POST && path = "/kb/mcp" then
    (* MCP: authenticate first (the projection enforces capabilities per tool). *)
    match authenticate meta req.authorization with
    | Error e -> err_response e
    | Ok auth -> (
        match guard (fun () -> Ok ((!mcp_handler) ~meta ~auth ~body:req.body)) with
        | Ok r -> r
        | Error e -> err_response e)
  else
    match authenticate meta req.authorization with
    | Error e -> err_response e
    | Ok Anonymous ->
        err_response
          (Err.make Err.Missing_key "Authorization: Bearer sk-kb-… required")
    | Ok (Bearer { ctx; _ }) -> (
        match guard (fun () -> route_authed meta ~principal:ctx ~meth:req.meth ~path ~query:req.query ~body:req.body) with
        | Ok j -> ok_response j
        | Error e -> err_response e)

(* ---- server ---- *)

type server_config = {
  bind : string;
  sock_mode : int;
  cors_origins : string list;
}

let listen_address s =
  match String.split_on_char ':' s with
  | [ "tcp"; host; port ] -> (
      match int_of_string_opt port with
      | Some p -> `Tcp (host, p)
      | None -> invalid_arg ("bad tcp bind port: " ^ s))
  | _ -> `Unix s

let listen ~sw (net : [> 'tag Eio.Net.ty ] Eio.Resource.t) (cfg : server_config) : 'tag Eio.Net.listening_socket_ty Eio.Resource.t =
  match listen_address cfg.bind with
  | `Unix path ->
      (match Sys.file_exists path with
      | true ->
          let st = Unix.lstat path in
          if st.Unix.st_kind = Unix.S_SOCK then Unix.unlink path
      | false -> ());
      let sock =
        Eio.Net.listen ~sw ~backlog:128 net (`Unix path)
      in
      Unix.chmod path cfg.sock_mode;
      sock
  | `Tcp (host, port) ->
      if host <> "127.0.0.1" && host <> "::1" then
        invalid_arg ("agentkb binds loopback only, not " ^ host);
      let addr =
        match Ipaddr.of_string host with
        | Ok ip -> Eio.Net.Ipaddr.of_raw (Ipaddr.to_octets ip)
        | Error _ -> invalid_arg ("bad bind host: " ^ host)
      in
      Eio.Net.listen ~sw ~backlog:128 net (`Tcp (addr, port))

let meth_of_cohttp : Cohttp.Code.meth -> [ `GET | `POST | `DELETE | `OTHER of string ] =
  function
  | `GET -> `GET
  | `POST -> `POST
  | `DELETE -> `DELETE
  | m -> `OTHER (Cohttp.Code.string_of_method m)

let req_of_cohttp (req : Cohttp.Request.t) body : request =
  let uri = Cohttp.Request.uri req in
  let path = Uri.path uri in
  let query = Option.value (Uri.verbatim_query uri) ~default:"" in
  {
    meth = meth_of_cohttp (Cohttp.Request.meth req);
    path;
    query;
    authorization = Cohttp.Header.get (Cohttp.Request.headers req) "authorization";
    body;
  }

let header_block_size (h : Cohttp.Header.t) : int =
  Cohttp.Header.fold
    (fun k v acc -> acc + String.length k + String.length v + 4)
    h 0

let json_body (j : Yojson.Safe.t) = Yojson.Safe.to_string j ^ "\n"

let log_line ~meth ~path ~status ~ms ~principal =
  Printf.eprintf "%s %s %d %.1fms principal=%s\n%!" meth path status ms principal

let status_code (n : int) : Cohttp.Code.status_code =
  match Cohttp.Code.code_of_status (Cohttp.Code.status_of_code n) with
  | c when c = n -> Cohttp.Code.status_of_code n
  | _ -> `Internal_server_error

(** Default per-request wall-clock timeout: [request_timeout] argument, else
    [AGENTKB_HANDLER_TIMEOUT_SECONDS] env, else [handler_timeout_seconds]. *)
let default_request_timeout () =
  match Sys.getenv_opt "AGENTKB_HANDLER_TIMEOUT_SECONDS" with
  | Some s -> (
      match float_of_string_opt (String.trim s) with
      | Some f when Float.is_finite f && f > 0. -> f
      | _ -> handler_timeout_seconds)
  | None -> handler_timeout_seconds

let serve ?stop ?(clock : _ Eio.Time.clock option)
    ?(request_timeout : float option) ?(max_connections : int option) (meta : meta)
    (socket : [> [> `Generic ] Eio.Net.listening_socket_ty ] Eio.Resource.t) : unit =
  let clock = Option.get clock in
  let timeout_s =
    max 0.05 (Option.value request_timeout ~default:(default_request_timeout ()))
  in
  let max_conn = max 1 (Option.value max_connections ~default:default_max_connections) in
  let callback (_conn : _) (req : Cohttp.Request.t) (body : Cohttp_eio.Body.t) :
      Cohttp_eio.Server.response_action =
    let t0 = Eio.Time.now clock in
    let m = meth_of_cohttp (Cohttp.Request.meth req) in
    let path = Uri.path (Cohttp.Request.uri req) in
    let principal_id = ref "-" in
    let respond status body_str =
      let ms = (Eio.Time.now clock -. t0) *. 1000. in
      if ms > handler_timeout_seconds *. 1000. then
        Printf.eprintf "agentkb: slow request %s %s took %.0fms (> %.0fs budget)\n%!"
          (meth_name m) path ms handler_timeout_seconds;
      log_line ~meth:(meth_name m) ~path ~status ~ms ~principal:!principal_id;
      (* One request per connection: cohttp-eio's keep-alive loop does not
         exit on shutdown while a client holds the connection open. *)
      let headers =
        Cohttp.Header.of_list
          ([ ("content-type", "application/json"); ("connection", "close") ]
          @ (match meta.allowed_origins with
             | [] -> []
             | origins -> [ ("access-control-allow-origin", String.concat ", " origins) ]))
      in
      Cohttp_eio.Server.respond_string ~status:(status_code status) ~headers
        ~body:body_str ()
    in
    let compute_response () =
      let req_headers = Cohttp.Request.headers req in
      let body_res =
      if header_block_size req_headers > max_header_bytes then
        Error (Err.make Err.Body_too_large "request headers exceed 16 KiB")
      else
        let too_large =
          Err.make Err.Body_too_large
            (Printf.sprintf "request body exceeds %d bytes" max_body_bytes)
        in
        match Cohttp.Header.get req_headers "content-length" with
        | Some cl -> (
            match int_of_string_opt (String.trim cl) with
            | Some n when n > max_body_bytes -> Error too_large
            | Some n when n < 0 ->
                Error (Err.make Err.Wrong_type "invalid Content-Length")
            | _ ->
                let cap = Eio.Buf_read.of_flow ~max_size:(max_body_bytes + 1) body in
                (try
                   let s = Eio.Buf_read.take_all cap in
                   if String.length s > max_body_bytes then Error too_large else Ok s
                 with
                 | Eio.Io _ | End_of_file -> Error too_large))
        | None ->
            (* No Content-Length: a body-less request (a GET, or a POST with
               zero bytes). RFC 9112 allows a missing length for such
               requests; cohttp-eio ends the body at the end of the request,
               and the cap keeps a streamed body bounded. A POST/PUT/DELETE
               with an empty body still fails the JSON parse in the handler
               as wrong_type, as before. *)
            let cap = Eio.Buf_read.of_flow ~max_size:(max_body_bytes + 1) body in
            (try
               let s = Eio.Buf_read.take_all cap in
               if String.length s > max_body_bytes then Error too_large else Ok s
             with Eio.Io _ | End_of_file -> Error too_large)
    in
      match body_res with
      | Error e -> err_response e
      | Ok body_str ->
          let r = req_of_cohttp req body_str in
          (match authenticate meta r.authorization with
           | Ok Anonymous -> ()
           | Ok (Bearer { ctx; _ }) ->
               principal_id := ctx.principal.Store_sig.principal_id
           | Error _ -> ());
          handle meta r
    in
    let resp =
      try Eio.Time.with_timeout_exn clock timeout_s compute_response with
      | Eio.Time.Timeout ->
          Printf.eprintf "agentkb: request timed out after %.1fs: %s %s\n%!"
            timeout_s (meth_name m) path;
          err_response
            (Err.make Err.Unreachable (Printf.sprintf "request timed out after %.1fs" timeout_s))
    in
    `Response (respond resp.status (json_body resp.body))
  in
  let server = Cohttp_eio.Server.make_response_action ~callback () in
  (* cohttp-eio's client reads a response on a second domain (the server's
     [Cohttp_eio.Client.call] waits on a domain) — without extra domains in
     the process, cohttp clients deadlock on our socket. A small executor is
     cheap and also keeps a slow handler from stalling the accept loop. *)
  Cohttp_eio.Server.run ?stop ~max_connections:max_conn
    ~on_error:(fun exn ->
      Printf.eprintf "agentkb: connection error: %s\n%!" (Printexc.to_string exn))
    socket server

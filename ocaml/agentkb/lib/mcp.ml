(** MCP projection of the knowledge service. See mcp.mli. *)

let server_name = "agentkb"
let server_version = "agentkb-0.1.0"
let default_protocol_version = "2025-03-26"

type tool = {
  name : string;
  description : string;
  input_schema : Yojson.Safe.t;
  read_only : bool;
  capability : Store_sig.capability option;
}

(* Property helpers for schemas; the HTTP validator ([Http.Val]) is the
   authoritative check, the schema is what the client sees. *)
let p_str ?desc name = (name, `Assoc [ ("type", `String "string"); ("description", `String (Option.value desc ~default:name)) ])
let p_int ?desc ?(min = 0) ?(max = 1000000) name =
  (name, `Assoc [ ("type", `String "integer"); ("minimum", `Int min); ("maximum", `Int max); ("description", `String (Option.value desc ~default:name)) ])
let p_bool ?desc name =
  (name, `Assoc [ ("type", `String "boolean"); ("description", `String (Option.value desc ~default:name)) ])
let p_enum ?desc name values =
  ( name,
    `Assoc
      [ ("type", `String "string");
        ("enum", `List (List.map (fun v -> `String v) values));
        ("description", `String (Option.value desc ~default:name)) ] )

let schema ?(required = []) props =
  `Assoc
    [
      ("type", `String "object");
      ("properties", `Assoc props);
      ("additionalProperties", `Bool false);
      ("required", `List (List.map (fun n -> `String n) required));
    ]

let knowledge_tools : tool list =
  [
    {
      name = "knowledge_list";
      description = "List the knowledge bases available to this caller (memory bases only with the memory capability).";
      input_schema = schema [];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_get";
      description = "Get one knowledge base manifest (class, authority, indexGeneration, stats).";
      input_schema = schema ~required:[ "kbName" ] [ p_str "kbName" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_pages_list";
      description = "List one directory level of a knowledge base, directories first.";
      input_schema =
        schema
          [ p_str "kbName"; p_str "path"; p_int ~min:1 ~max:300 "limit"; p_int ~min:0 "offset" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_read_page";
      description = "Read one page of a knowledge base (bounded by maxBytes, default 49152, max 524288).";
      input_schema =
        schema
          [ p_str "kbName"; p_str "path"; p_int ~min:1024 ~max:524288 "maxBytes" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_read_ref";
      description = "Read a page, section, turn or thread by reference (kb:path, agentos://…, decodex://…, thread:<id>#turn-<n>).";
      input_schema =
        schema ~required:[ "ref" ] [ p_str "ref"; p_int ~min:1024 ~max:524288 "maxBytes" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_search";
      description = "BM25 search within one knowledge base.";
      input_schema =
        schema ~required:[ "q" ]
          [
            p_str "kbName"; p_str "q"; p_int ~min:1 ~max:100 "limit";
            p_str "project"; p_str "engine"; p_str "origin";
          ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_search_all";
      description = "Search across knowledge bases, grouped per base with rank round-robin; memory only when boundaryType=personal or sourceMode=session.";
      input_schema =
        schema
          [
            p_str "q";
            p_int ~min:1 ~max:100 "limit";
            p_int ~min:1 ~max:50 "perKbLimit";
            p_enum "boundaryType" [ "shared"; "personal" ];
            p_enum "sourceMode" [ "git"; "session" ];
            p_str "project"; p_str "engine"; p_str "origin";
          ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_discovery";
      description = "Discovery snapshot (catalog, top concepts, concept map, clusters, entrypoints) for one base.";
      input_schema =
        schema [ p_str "kbName"; p_bool "refresh"; p_bool "reindex" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_discovery_all";
      description = "Discovery snapshots across all shared knowledge bases (never memory).";
      input_schema =
        schema
          [ p_enum "boundaryType" [ "shared"; "personal" ]; p_enum "sourceMode" [ "git"; "session" ]; p_bool "refresh" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_links";
      description = "Outbound links of a page in a knowledge base.";
      input_schema =
        schema ~required:[ "kbName"; "path" ] [ p_str "kbName"; p_str "path"; p_bool "resolve" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_links_ref";
      description = "Outbound links of a page given by reference.";
      input_schema = schema ~required:[ "ref" ] [ p_str "ref"; p_bool "resolve" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_hypertext_ref";
      description = "Hypertext document (headings, links, backlinks) for a page reference.";
      input_schema = schema ~required:[ "ref" ] [ p_str "ref" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_backlinks_ref";
      description = "Backlinks to a page reference, with memory backlinks only when the memory capability is present.";
      input_schema = schema ~required:[ "ref" ] [ p_str "ref"; p_int ~min:1 ~max:100 "limit" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_entrypoints";
      description = "Ranked entrypoint pages of a knowledge base.";
      input_schema = schema [ p_str "kbName"; p_int ~min:1 ~max:100 "limit" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_unresolved_links";
      description = "Links whose target page or anchor does not exist.";
      input_schema = schema [ p_str "kbName"; p_int ~min:1 ~max:500 "limit" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_graph";
      description = "OKF concept graph (concepts and typed edges) of a knowledge base.";
      input_schema = schema [ p_str "kbName"; p_str "type" ];
      read_only = true;
      capability = None;
    };
    {
      name = "knowledge_write_page";
      description = "Write a page into a knowledge base. Always refused: knowledge bases are Git-sourced; edit the source repository and sync.";
      input_schema =
        schema ~required:[ "kbName"; "page"; "content" ]
          [ p_str "kbName"; p_str "page"; p_str "content" ];
      read_only = false;
      capability = None;
    };
  ]

let admin_tools : tool list =
  [
    {
      name = "agentkb_project_register";
      description = "Register a Git project (admin). Creates its library base and memory base.";
      input_schema =
        schema ~required:[ "root" ]
          [ p_str "root"; p_str "name"; p_str "ref"; p_str "path"; p_str "description" ];
      read_only = false;
      capability = Some Store_sig.Admin;
    };
    {
      name = "agentkb_project_list";
      description = "List registered projects.";
      input_schema = schema [];
      read_only = true;
      capability = None;
    };
    {
      name = "agentkb_project_remove";
      description = "Remove a registered project (admin). Refuses while jobs are open.";
      input_schema = schema ~required:[ "id" ] [ p_str "id" ];
      read_only = false;
      capability = Some Store_sig.Admin;
    };
    {
      name = "agentkb_sync";
      description = "Trigger a sync of one knowledge base (admin).";
      input_schema = schema ~required:[ "kbName" ] [ p_str "kbName"; p_bool "force" ];
      read_only = false;
      capability = Some Store_sig.Admin;
    };
    {
      name = "agentkb_rebuild";
      description = "Enqueue a full rebuild of one knowledge base (admin); poll agentkb_jobs.";
      input_schema =
        schema ~required:[ "kbName" ] [ p_str "kbName"; p_str "extractorVersion"; p_str "reason" ];
      read_only = false;
      capability = Some Store_sig.Admin;
    };
    {
      name = "agentkb_status";
      description = "Service status: database, bases, memory, indexer.";
      input_schema = schema [];
      read_only = true;
      capability = None;
    };
    {
      name = "agentkb_jobs";
      description = "List indexer jobs and counts.";
      input_schema = schema [ p_int ~min:1 ~max:500 "limit"; p_str "status" ];
      read_only = true;
      capability = None;
    };
  ]

let tools = knowledge_tools @ admin_tools

(* ---- JSON-RPC ---- *)

let jsonrpc_version = "2.0"

let rpc_result id result = `Assoc [ ("jsonrpc", `String jsonrpc_version); ("id", id); ("result", result) ]

let rpc_error id code message =
  `Assoc
    [
      ("jsonrpc", `String jsonrpc_version);
      ("id", id);
      ("error", `Assoc [ ("code", `Int code); ("message", `String message) ]);
    ]

let text_result ~is_error (text : string) =
  `Assoc
    [
      ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String text) ] ]);
      ("isError", `Bool is_error);
    ]

let err_text (e : Err.t) = Yojson.Safe.to_string (Err.to_json e)

let tool_list_json =
  `List
    (List.map
       (fun t ->
         `Assoc
           [
             ("name", `String t.name);
             ("description", `String t.description);
             ("inputSchema", t.input_schema);
             ("annotations", `Assoc [ ("readOnlyHint", `Bool t.read_only) ]);
           ])
       tools)

let tool_by_name name = List.find_opt (fun t -> t.name = name) tools

let has_capability (ctx : Http.ctx) (cap : Store_sig.capability) =
  let caps = ctx.token.Store_sig.capabilities in
  List.mem cap caps || List.mem Store_sig.Admin caps

let capability_required (cap : Store_sig.capability) =
  let name = match cap with Store_sig.Admin -> "admin" | Read -> "read" | Memory -> "memory"
    | Admin_register -> "admin:register" | Admin_tokens -> "admin:tokens" | Admin_memory -> "admin:memory" in
  Err.make (Err.Capability_required name)
    (Printf.sprintf "this tool requires the \"%s\" capability" name)

let auth_ctx = function
  | Http.Anonymous ->
      Error (Err.make Err.Missing_key "Authorization: Bearer sk-kb-… required")
  | Http.Bearer { ctx; _ } -> Ok ctx

let require_str where name (args : (string * Http.Arg.t) list) =
  match List.assoc_opt name args with
  | Some (Http.Arg.Str s) -> Ok s
  | _ ->
      Error
        (Err.make Err.Missing_required
           (Printf.sprintf "%s requires \"%s\"" where name))

let opt_str name args =
  match List.assoc_opt name args with Some (Http.Arg.Str s) -> Some s | _ -> None

let opt_int name args =
  match List.assoc_opt name args with Some (Http.Arg.Int n) -> Some n | _ -> None

let get_bool name args =
  match List.assoc_opt name args with Some (Http.Arg.Bool b) -> b | _ -> false

(** Dispatch one tool call against the api. Returns the [Err.t] result; the
    caller turns it into [isError]. *)
let call_tool ~api ~(ctx : Http.ctx) ~name (args : (string * Http.Arg.t) list) :
    (Yojson.Safe.t, Err.t) result =
  match name with
  | "knowledge_list" -> api.Http.Api.list_bases ~ctx ()
  | "knowledge_get" -> (
      match require_str name "kbName" args with
      | Error e -> Error e
      | Ok kb -> api.get_base ~ctx ~kb)
  | "knowledge_pages_list" -> (
      match require_str name "kbName" args with
      | Error e -> Error e
      | Ok kb ->
          api.pages_list ~ctx ~kb ~path:(opt_str "path" args)
            ~limit:(opt_int "limit" args) ~offset:(opt_int "offset" args))
  | "knowledge_read_page" -> (
      match (require_str name "kbName" args, require_str name "path" args) with
      | Ok kb, Ok path ->
          api.read_page ~ctx ~kb ~path ~max_bytes:(opt_int "maxBytes" args)
      | Error e, _ | _, Error e -> Error e)
  | "knowledge_read_ref" -> (
      match require_str name "ref" args with
      | Error e -> Error e
      | Ok ref_ -> api.read_ref ~ctx ~ref_ ~max_bytes:(opt_int "maxBytes" args))
  | "knowledge_search" -> (
      match (require_str name "kbName" args, require_str name "q" args) with
      | Ok kb, Ok q ->
          api.search ~ctx ~kb ~q ~limit:(opt_int "limit" args)
            ~project:(opt_str "project" args) ~engine:(opt_str "engine" args)
            ~origin:(opt_str "origin" args)
      | Error e, _ | _, Error e -> Error e)
  | "knowledge_search_all" -> (
      match require_str name "q" args with
      | Error e -> Error e
      | Ok q ->
          api.search_all ~ctx ~q ~limit:(opt_int "limit" args)
            ~per_kb_limit:(opt_int "perKbLimit" args)
            ~boundary_type:(opt_str "boundaryType" args)
            ~source_mode:(opt_str "sourceMode" args)
            ~project:(opt_str "project" args) ~engine:(opt_str "engine" args)
            ~origin:(opt_str "origin" args))
  | "knowledge_discovery" -> (
      match require_str name "kbName" args with
      | Error e -> Error e
      | Ok kb ->
          api.discovery ~ctx ~kb ~refresh:(get_bool "refresh" args)
            ~reindex:(get_bool "reindex" args))
  | "knowledge_discovery_all" ->
      api.discovery_all ~ctx ~boundary_type:(opt_str "boundaryType" args)
        ~source_mode:(opt_str "sourceMode" args)
        ~refresh:(get_bool "refresh" args)
  | "knowledge_links" -> (
      match (require_str name "kbName" args, require_str name "path" args) with
      | Ok kb, Ok path ->
          api.page_links ~ctx ~kb ~path ~resolve:(get_bool "resolve" args)
      | Error e, _ | _, Error e -> Error e)
  | "knowledge_links_ref" -> (
      match require_str name "ref" args with
      | Error e -> Error e
      | Ok ref_ -> api.links_ref ~ctx ~ref_ ~resolve:(get_bool "resolve" args))
  | "knowledge_hypertext_ref" -> (
      match require_str name "ref" args with
      | Error e -> Error e
      | Ok ref_ -> api.hypertext_ref ~ctx ~ref_)
  | "knowledge_backlinks_ref" -> (
      match require_str name "ref" args with
      | Error e -> Error e
      | Ok ref_ -> api.backlinks_ref ~ctx ~ref_ ~limit:(opt_int "limit" args))
  | "knowledge_entrypoints" -> (
      match require_str name "kbName" args with
      | Error e -> Error e
      | Ok kb -> api.entrypoints ~ctx ~kb ~limit:(opt_int "limit" args))
  | "knowledge_unresolved_links" -> (
      match require_str name "kbName" args with
      | Error e -> Error e
      | Ok kb -> api.unresolved ~ctx ~kb ~limit:(opt_int "limit" args))
  | "knowledge_graph" -> (
      match require_str name "kbName" args with
      | Error e -> Error e
      | Ok kb -> api.graph ~ctx ~kb ~type_:(opt_str "type" args))
  | "knowledge_write_page" -> (
      match
        ( require_str name "kbName" args,
          require_str name "page" args,
          require_str name "content" args )
      with
      | Ok kb, Ok page, Ok content -> api.write_page ~ctx ~kb ~page ~content
      | Error e, _, _ | _, Error e, _ | _, _, Error e -> Error e)
  | "agentkb_project_register" -> (
      match require_str name "root" args with
      | Error e -> Error e
      | Ok root ->
          api.project_register ~ctx ~root ~name:(opt_str "name" args)
            ~ref_:(opt_str "ref" args) ~path:(opt_str "path" args)
            ~description:(opt_str "description" args))
  | "agentkb_project_list" -> api.projects_list ~ctx ()
  | "agentkb_project_remove" -> (
      match require_str name "id" args with
      | Error e -> Error e
      | Ok id -> api.project_remove ~ctx ~id)
  | "agentkb_sync" -> (
      match require_str name "kbName" args with
      | Error e -> Error e
      | Ok kb -> api.sync ~ctx ~kb ~force:(get_bool "force" args))
  | "agentkb_rebuild" -> (
      match require_str name "kbName" args with
      | Error e -> Error e
      | Ok kb ->
          api.rebuild ~ctx ~kb ~extractor_version:(opt_str "extractorVersion" args)
            ~reason:(opt_str "reason" args))
  | "agentkb_status" -> api.status ~ctx ()
  | "agentkb_jobs" ->
      api.jobs ~ctx ~limit:(opt_int "limit" args) ~status:(opt_str "status" args)
  | _ ->
      Error
        (Err.make (Err.Invalid_argument (Printf.sprintf "unknown tool: %s" name)) "unknown tool")

(** Property table for validation, derived from the tool's JSON schema so the
    schema and the validator cannot drift. *)
let schema_props_of (t : tool) : Http.Val.prop list =
  match t.input_schema with
  | `Assoc fields ->
      let required =
        match List.assoc_opt "required" fields with
        | Some (`List l) -> List.filter_map (function `String s -> Some s | _ -> None) l
        | _ -> []
      in
      let props =
        match List.assoc_opt "properties" fields with
        | Some (`Assoc ps) -> ps
        | _ -> []
      in
      List.map
        (fun (name, s) ->
          let req = List.mem name required in
          let get k = match s with `Assoc f -> List.assoc_opt k f | _ -> None in
          match get "type" with
          | Some (`String "integer") ->
              let min = match get "minimum" with Some (`Int n) -> n | _ -> 0 in
              let max = match get "maximum" with Some (`Int n) -> n | _ -> 1000000 in
              Http.Val.int ~required:req ~min ~max name
          | Some (`String "boolean") -> Http.Val.bool ~required:req name
          | _ -> (
              match get "enum" with
              | Some (`List l) ->
                  let allowed =
                    List.filter_map (function `String x -> Some x | _ -> None) l
                  in
                  Http.Val.string ~enum:allowed ~required:req name
              | _ -> Http.Val.string ~required:req name))
        props
  | _ -> []


let handle_tools_call ~api ~auth id (params : Yojson.Safe.t) =
  match params with
  | `Assoc fields -> (
      let name = match List.assoc_opt "name" fields with Some (`String s) -> Some s | _ -> None in
      let raw_args = match List.assoc_opt "arguments" fields with Some a -> a | None -> `Assoc [] in
      match name with
      | None ->
          rpc_error id (-32602) "tools/call requires \"name\""
      | Some name -> (
          match tool_by_name name with
          | None -> rpc_error id (-32602) (Printf.sprintf "unknown tool: %s" name)
          | Some tool -> (
              match auth_ctx auth with
              | Error e ->
                  rpc_result id (text_result ~is_error:true (err_text e))
              | Ok ctx -> (
                  let cap_check =
                    match tool.capability with
                    | Some cap when not (has_capability ctx cap) ->
                        Error (capability_required cap)
                    | _ -> Ok ()
                  in
                  match cap_check with
                  | Error e -> rpc_result id (text_result ~is_error:true (err_text e))
                  | Ok () -> (
                      let props = schema_props_of tool in
                      match Http.Val.json ~where:name ~props raw_args with
                      | Error e -> rpc_result id (text_result ~is_error:true (err_text e))
                      | Ok args -> (
                          let res =
                            try call_tool ~api ~ctx ~name args
                            with exn ->
                              Error
                                (Err.make Err.Internal
                                   ("internal error (" ^ Printexc.to_string exn ^ ")"))
                          in
                          match res with
                          | Ok j ->
                              rpc_result id
                                (text_result ~is_error:false (Yojson.Safe.to_string j))
                          | Error e ->
                              rpc_result id (text_result ~is_error:true (err_text e))))))))
  | _ -> rpc_error id (-32602) "tools/call params must be an object"

let handle_object ~api ~version ~auth (j : Yojson.Safe.t) : Yojson.Safe.t option =
  match j with
  | `Assoc fields -> (
      let id = match List.assoc_opt "id" fields with Some id -> id | None -> `Null in
      let method_ = match List.assoc_opt "method" fields with Some (`String m) -> Some m | _ -> None in
      let params = match List.assoc_opt "params" fields with Some p -> p | None -> `Assoc [] in
      if not (List.mem_assoc "id" fields) then
        (* Notification: never answered. *)
        None
      else
        match method_ with
        | Some "initialize" ->
            let protocol_version =
              match params with
              | `Assoc pf -> (
                  match List.assoc_opt "protocolVersion" pf with
                  | Some (`String v) -> v
                  | _ -> default_protocol_version)
              | _ -> default_protocol_version
            in
            Some
              (rpc_result id
                 (`Assoc
                    [
                      ( "protocolVersion",
                        `String protocol_version );
                      ("capabilities", `Assoc [ ("tools", `Assoc [ ("listChanged", `Bool false) ]) ]);
                      ( "serverInfo",
                        `Assoc [ ("name", `String server_name); ("version", `String version) ] );
                      ("instructions", `String "agentkb knowledge service: search, read, link and discover indexed knowledge; agentkb_* tools administer projects, sync, rebuild and jobs.");
                    ]))
        | Some "notifications/initialized" | Some "initialized" -> None
        | Some "ping" -> Some (rpc_result id (`Assoc []))
        | Some "tools/list" ->
            Some (rpc_result id (`Assoc [ ("tools", tool_list_json) ]))
        | Some "tools/call" -> Some (handle_tools_call ~api ~auth id params)
        | Some "resources/list" -> Some (rpc_result id (`Assoc [ ("resources", `List []) ]))
        | Some "prompts/list" -> Some (rpc_result id (`Assoc [ ("prompts", `List []) ]))
        | Some m -> Some (rpc_error id (-32601) ("method not found: " ^ m))
        | None -> Some (rpc_error id (-32600) "invalid JSON-RPC request: missing method"))
  | _ -> Some (rpc_error `Null (-32600) "invalid JSON-RPC request")

let handle_message ~api ~version ~auth (j : Yojson.Safe.t) : Yojson.Safe.t option =
  handle_object ~api ~version ~auth j

let handle_http ~api ~version ~auth ~body : Yojson.Safe.t =
  match Json.of_string body with
  | Error msg -> rpc_error `Null (-32700) ("parse error: " ^ msg)
  | Ok (`List msgs) ->
      let replies =
        List.filter_map (handle_object ~api ~version ~auth) msgs
      in
      if replies = [] then `Null else `List replies
  | Ok j -> (
      match handle_object ~api ~version ~auth j with
      | Some r -> r
      | None -> `Null)

let handle_line ~api ~version ~auth ~line : string option =
  let line = String.trim line in
  if line = "" then None
  else
    match Json.of_string line with
    | Error msg -> Some (Yojson.Safe.to_string (rpc_error `Null (-32700) ("parse error: " ^ msg)))
    | Ok j -> (
        match handle_object ~api ~version ~auth j with
        | Some r -> Some (Yojson.Safe.to_string r)
        | None -> None)

let stdio ~api ~version ~auth ~stdin ~stdout =
  let rec loop () =
    match input_line stdin with
    | line -> (
        match handle_line ~api ~version ~auth ~line with
        | Some out ->
            output_string stdout out;
            output_char stdout '\n';
            flush stdout;
            loop ()
        | None -> loop ())
    | exception End_of_file -> ()
  in
  loop ()

(* Install the streamable-http handler into the HTTP router. *)
let () =
  Http.set_mcp_handler (fun ~meta ~auth ~body ->
      let j = handle_http ~api:meta.Http.api ~version:meta.Http.version ~auth ~body in
      { Http.status = 200; body = j })

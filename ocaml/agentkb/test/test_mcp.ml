(* MCP projection tests: initialize, tools/list, tools/call over the
   projection functions and over the stdio loop (pipes). *)

open Agentkb

let mk_ctx ?(caps = [ Store_sig.Read ]) () : Http.ctx =
  {
    Http.token =
      {
        Store_sig.token_id = "tok-1";
        token_hash = "h";
        principal_id = "agent:a1";
        capabilities = caps;
        project_scope = None;
        memory_owner = None;
        expires_at = None;
        revoked_at = None;
      };
    principal =
      {
        Store_sig.principal_id = "agent:a1";
        kind = Store_sig.Agent;
        unix_uid = None;
        agentos_agent_id = Some "a1";
        role = None;
      };
  }

let auth_read () = Http.Bearer { token = "sk-kb-good"; ctx = mk_ctx () }
let auth_admin () = Http.Bearer { token = "sk-kb-admin"; ctx = mk_ctx ~caps:[ Store_sig.Read; Store_sig.Admin ] () }

let calls = ref []

let record name args = calls := (name, args) :: !calls

let fake_api () : Http.Api.t =
  let echo name args =
    record name args;
    Ok (`Assoc [ ("tool", `String name); ("ok", `Bool true) ])
  in
  ({
    authenticate =
      (function
      | "sk-kb-good" -> Ok (mk_ctx ())
      | "sk-kb-admin" -> Ok (mk_ctx ~caps:[ Store_sig.Read; Store_sig.Admin ] ())
      | _ -> Error (Err.make Err.Unknown_key "unknown key"));
    health = (fun () -> Ok (`Assoc [ ("ok", `Bool true) ]));
    list_bases = (fun ~ctx:_ () -> echo "knowledge_list" []);
    get_base = (fun ~ctx:_ ~kb -> echo "knowledge_get" [ ("kbName", kb) ]);
    pages_list = (fun ~ctx:_ ~kb ~path ~limit ~offset -> echo "knowledge_pages_list" [ ("kbName", kb); ("path", Option.value path ~default:"-"); ("limit", string_of_int (Option.value limit ~default:0)); ("offset", string_of_int (Option.value offset ~default:0)) ]);
    read_page = (fun ~ctx:_ ~kb ~path ~max_bytes -> echo "knowledge_read_page" [ ("kbName", kb); ("path", path); ("maxBytes", string_of_int (Option.value max_bytes ~default:0)) ]);
    read_ref = (fun ~ctx:_ ~ref_ ~max_bytes -> echo "knowledge_read_ref" [ ("ref", ref_); ("maxBytes", string_of_int (Option.value max_bytes ~default:0)) ]);
    search = (fun ~ctx:_ ~kb ~q ~limit ~project ~engine ~origin -> ignore (project, engine, origin); echo "knowledge_search" [ ("kbName", kb); ("q", q); ("limit", string_of_int (Option.value limit ~default:0)) ]);
    search_all = (fun ~ctx:_ ~q ~limit ~per_kb_limit ~boundary_type ~source_mode ~project ~engine ~origin -> ignore (limit, per_kb_limit, boundary_type, source_mode, project, engine, origin); echo "knowledge_search_all" [ ("q", q) ]);
    discovery = (fun ~ctx:_ ~kb ~refresh ~reindex -> ignore (refresh, reindex); echo "knowledge_discovery" [ ("kbName", kb) ]);
    discovery_all = (fun ~ctx:_ ~boundary_type ~source_mode ~refresh -> ignore (boundary_type, source_mode, refresh); echo "knowledge_discovery_all" []);
    page_links = (fun ~ctx:_ ~kb ~path ~resolve -> ignore resolve; echo "knowledge_links" [ ("kbName", kb); ("path", path) ]);
    links_ref = (fun ~ctx:_ ~ref_ ~resolve -> ignore resolve; echo "knowledge_links_ref" [ ("ref", ref_) ]);
    hypertext_ref = (fun ~ctx:_ ~ref_ -> echo "knowledge_hypertext_ref" [ ("ref", ref_) ]);
    backlinks_ref = (fun ~ctx:_ ~ref_ ~limit -> ignore limit; echo "knowledge_backlinks_ref" [ ("ref", ref_) ]);
    entrypoints = (fun ~ctx:_ ~kb ~limit -> ignore limit; echo "knowledge_entrypoints" [ ("kbName", kb) ]);
    unresolved = (fun ~ctx:_ ~kb ~limit -> ignore limit; echo "knowledge_unresolved_links" [ ("kbName", kb) ]);
    graph = (fun ~ctx:_ ~kb ~type_ -> ignore type_; echo "knowledge_graph" [ ("kbName", kb) ]);
    write_page =
      (fun ~ctx:_ ~kb ~page ~content ->
        ignore (kb, page, content);
        Error (Err.make Err.Read_only "knowledge bases are Git-sourced; edit the repository and sync"));
    status = (fun ~ctx:_ () -> echo "agentkb_status" []);
    projects_list = (fun ~ctx:_ () -> echo "agentkb_project_list" []);
    project_register = (fun ~ctx:_ ~root ~name ~ref_ ~path ~description -> ignore (name, ref_, path, description); echo "agentkb_project_register" [ ("root", root) ]);
    project_remove = (fun ~ctx:_ ~id -> echo "agentkb_project_remove" [ ("id", id) ]);
    base_remove = (fun ~ctx:_ ~kb -> echo "agentkb_base_remove" [ ("kbName", kb) ]);
    sync = (fun ~ctx:_ ~kb ~force -> ignore force; echo "agentkb_sync" [ ("kbName", kb) ]);
    rebuild = (fun ~ctx:_ ~kb ~extractor_version ~reason -> ignore (extractor_version, reason); echo "agentkb_rebuild" [ ("kbName", kb) ]);
    generations = (fun ~ctx:_ ~kb -> echo "agentkb_generations" [ ("kbName", kb) ]);
    jobs = (fun ~ctx:_ ~limit ~status -> ignore (limit, status); echo "agentkb_jobs" []);
    content_resolve = (fun ~ctx:_ ~kb ~path ~revision -> ignore revision; echo "agentkb_content_resolve" [ ("kbName", kb); ("path", path) ]);
    memory_sync = (fun ~ctx:_ () -> Ok (`Assoc [ ("kind", `String "memory-sync") ]));
    memory_wake =
      (fun ~ctx:_ ~project ~cwd ~max_lines ~max_bytes ~verbatim_lines ->
        ignore (project, cwd, max_lines, max_bytes, verbatim_lines);
        Ok (`Assoc [ ("kind", `String "memory-wake") ]));
  } : Http.Api.t)

let version = Version.service_version

let rpc ~auth ~api line =
  match Mcp.handle_line ~api ~version ~auth ~line with
  | Some out -> Json.of_string out |> Result.get_ok
  | None -> Alcotest.fail ("no reply to " ^ line)

let req id meth params =
  Yojson.Safe.to_string
    (`Assoc
       [
         ("jsonrpc", `String "2.0");
         ("id", `Int id);
         ("method", `String meth);
         ("params", params);
       ])

let test_initialize () =
  let api = fake_api () in
  let r =
    rpc ~auth:(auth_read ()) ~api
      (req 1 "initialize" (`Assoc [ ("protocolVersion", `String "2025-03-26") ]))
  in
  let result = Json.member_opt "result" r in
  Alcotest.(check (option string)) "server name" (Some "agentkb")
    (Option.bind result (fun j -> Json.string_opt "name" (Json.member_opt "serverInfo" j |> Option.value ~default:`Null)));
  Alcotest.(check (option string)) "version" (Some version)
    (Option.bind result (fun j ->
         Json.string_opt "version"
           (Json.member_opt "serverInfo" j |> Option.value ~default:`Null)))

let test_tools_list () =
  let api = fake_api () in
  let r = rpc ~auth:(auth_read ()) ~api (req 2 "tools/list" (`Assoc [])) in
  let tools =
    match Json.member_opt "tools" (Json.member_opt "result" r |> Option.value ~default:`Null) with
    | Some (`List l) -> l
    | _ -> Alcotest.fail "no tools list"
  in
  let names =
    List.map (fun t -> Option.value (Json.string_opt "name" t) ~default:"") tools
  in
  Alcotest.(check int) "24 tools" 24 (List.length tools);
  let knowledge = List.filter (fun n -> String.length n >= 10 && String.sub n 0 10 = "knowledge_") names in
  let admin = List.filter (fun n -> String.length n >= 8 && String.sub n 0 8 = "agentkb_") names in
  Alcotest.(check int) "17 knowledge tools" 17 (List.length knowledge);
  Alcotest.(check int) "7 admin tools" 7 (List.length admin);
  List.iter
    (fun n -> Alcotest.(check bool) ("has " ^ n) true (List.mem n names))
    [
      "knowledge_list"; "knowledge_get"; "knowledge_pages_list"; "knowledge_read_page";
      "knowledge_read_ref"; "knowledge_search"; "knowledge_search_all"; "knowledge_discovery";
      "knowledge_discovery_all"; "knowledge_links"; "knowledge_links_ref";
      "knowledge_hypertext_ref"; "knowledge_backlinks_ref"; "knowledge_entrypoints";
      "knowledge_unresolved_links"; "knowledge_graph"; "knowledge_write_page";
      "agentkb_project_register"; "agentkb_project_list"; "agentkb_project_remove";
      "agentkb_sync"; "agentkb_rebuild"; "agentkb_status"; "agentkb_jobs";
    ];
  (* every tool advertises a schema and readOnlyHint *)
  List.iter
    (fun t ->
      let ann = Json.member_opt "annotations" t |> Option.value ~default:`Null in
      Alcotest.(check bool) "readOnlyHint" true
        (Option.value (Json.bool_opt "readOnlyHint" ann) ~default:false);
      match Json.member_opt "inputSchema" t with
      | Some (`Assoc _) -> ()
      | _ -> Alcotest.fail "missing inputSchema")
    (List.filter
       (fun t ->
         let n = Option.value (Json.string_opt "name" t) ~default:"" in
         List.mem n
           [
             "knowledge_list"; "knowledge_get"; "knowledge_pages_list"; "knowledge_read_page";
             "knowledge_read_ref"; "knowledge_search"; "knowledge_search_all"; "knowledge_discovery";
             "knowledge_discovery_all"; "knowledge_links"; "knowledge_links_ref";
             "knowledge_hypertext_ref"; "knowledge_backlinks_ref"; "knowledge_entrypoints";
             "knowledge_unresolved_links"; "knowledge_graph"; "agentkb_project_list";
             "agentkb_status"; "agentkb_jobs";
           ])
       tools);
  let wp =
    List.find (fun t -> Json.string_opt "name" t = Some "knowledge_write_page") tools
  in
  Alcotest.(check (option bool)) "write page not read-only" (Some false)
    (Json.bool_opt "readOnlyHint" (Json.member_opt "annotations" wp |> Option.value ~default:`Null))

let result_text r =
  let result = Json.member_opt "result" r |> Option.value ~default:`Null in
  let content = Json.member_opt "content" result |> Option.value ~default:`Null in
  match content with
  | `List [ c ] -> ( Option.value (Json.bool_opt "isError" result) ~default:false,
                     Option.value (Json.string_opt "text" c) ~default:"" )
  | _ -> Alcotest.fail "unexpected tool result shape"

let test_tools_call_search () =
  calls := [];
  let api = fake_api () in
  let r =
    rpc ~auth:(auth_read ()) ~api
      (req 3 "tools/call"
         (`Assoc
            [
              ("name", `String "knowledge_search");
              ("arguments", `Assoc [ ("kbName", `String "lib"); ("q", `String "qemu"); ("limit", `Int 5) ]);
            ]))
  in
  let is_error, text = result_text r in
  Alcotest.(check bool) "no error" false is_error;
  let j = Json.of_string text |> Result.get_ok in
  Alcotest.(check (option string)) "tool" (Some "knowledge_search") (Json.string_opt "tool" j)

let test_tools_call_error_is_result () =
  calls := [];
  let api = fake_api () in
  let r =
    rpc ~auth:(auth_read ()) ~api
      (req 4 "tools/call"
         (`Assoc
            [
              ("name", `String "knowledge_search");
              ("arguments", `Assoc [ ("kbName", `String "lib"); ("q", `String "x"); ("bogus", `Int 1) ]);
            ]))
  in
  Alcotest.(check bool) "no transport error" true
    (Json.member_opt "error" r = None);
  let is_error, text = result_text r in
  Alcotest.(check bool) "isError" true is_error;
  let j = Json.of_string text |> Result.get_ok in
  let code = Json.string_opt "code" (Json.member_opt "error" j |> Option.value ~default:`Null) in
  Alcotest.(check (option string)) "unknown_field" (Some "unknown_field") code

let test_write_page_refused () =
  let api = fake_api () in
  let r =
    rpc ~auth:(auth_read ()) ~api
      (req 5 "tools/call"
         (`Assoc
            [
              ("name", `String "knowledge_write_page");
              ("arguments", `Assoc [ ("kbName", `String "lib"); ("page", `String "a.md"); ("content", `String "x") ]);
            ]))
  in
  let is_error, text = result_text r in
  Alcotest.(check bool) "isError" true is_error;
  let j = Json.of_string text |> Result.get_ok in
  Alcotest.(check (option string)) "read_only"
    (Some "read_only")
    (Json.string_opt "code" (Json.member_opt "error" j |> Option.value ~default:`Null))

let test_admin_tool_requires_admin () =
  let api = fake_api () in
  let r =
    rpc ~auth:(auth_read ()) ~api
      (req 6 "tools/call"
         (`Assoc
            [ ("name", `String "agentkb_project_register"); ("arguments", `Assoc [ ("root", `String "/x") ]) ]))
  in
  let is_error, text = result_text r in
  Alcotest.(check bool) "isError" true is_error;
  let j = Json.of_string text |> Result.get_ok in
  Alcotest.(check (option string)) "capability_required"
    (Some "capability_required")
    (Json.string_opt "code" (Json.member_opt "error" j |> Option.value ~default:`Null));
  let r =
    rpc ~auth:(auth_admin ()) ~api
      (req 7 "tools/call"
         (`Assoc
            [ ("name", `String "agentkb_project_register"); ("arguments", `Assoc [ ("root", `String "/x") ]) ]))
  in
  let is_error, _ = result_text r in
  Alcotest.(check bool) "admin ok" false is_error

let test_unknown_method_and_tool () =
  let api = fake_api () in
  let r = rpc ~auth:(auth_read ()) ~api (req 8 "bogus/method" (`Assoc [])) in
  Alcotest.(check bool) "jsonrpc error" true (Json.member_opt "error" r <> None);
  let r =
    rpc ~auth:(auth_read ()) ~api
      (req 9 "tools/call" (`Assoc [ ("name", `String "nope"); ("arguments", `Assoc []) ]))
  in
  Alcotest.(check bool) "jsonrpc error for unknown tool" true (Json.member_opt "error" r <> None)

let test_notification_no_reply () =
  let api = fake_api () in
  let out =
    Mcp.handle_line ~api ~version ~auth:(auth_read ())
      ~line:{|{"jsonrpc":"2.0","method":"notifications/initialized"}|}
  in
  Alcotest.(check bool) "no reply" true (out = None)

let test_parse_error () =
  let api = fake_api () in
  match Mcp.handle_line ~api ~version ~auth:(auth_read ()) ~line:"not json" with
  | Some out ->
      let j = Json.of_string out |> Result.get_ok in
      let err = Json.member_opt "error" j |> Option.value ~default:`Null in
      Alcotest.(check (option int)) "code -32700" (Some (-32700)) (Json.int_opt "code" err)
  | None -> Alcotest.fail "expected a parse error reply"

(* stdio over real pipes: fork a child that runs the loop on a pipe pair. *)
let test_stdio_loop () =
  let api = fake_api () in
  let r_in, w_in = Unix.pipe () in
  let r_out, w_out = Unix.pipe () in
  let pid = Unix.fork () in
  if pid = 0 then (
    Unix.close r_in;
    Unix.close w_out;
    let ic = Unix.in_channel_of_descr r_out in
    let oc = Unix.out_channel_of_descr w_in in
    Mcp.stdio ~api ~version ~auth:(auth_read ()) ~stdin:ic ~stdout:oc;
    exit 0);
  Unix.close w_in;
  Unix.close r_out;
  let oc = Unix.out_channel_of_descr w_out in
  let ic = Unix.in_channel_of_descr r_in in
  let send s = output_string oc s; output_char oc '\n'; flush oc in
  send (req 1 "initialize" (`Assoc [ ("protocolVersion", `String "2025-03-26") ]));
  send (req 2 "tools/list" (`Assoc []));
  send (req 3 "tools/call" (`Assoc [ ("name", `String "knowledge_list"); ("arguments", `Assoc []) ]));
  let lines = [ input_line ic; input_line ic; input_line ic ] in
  close_out oc;
  ignore (Unix.waitpid [] pid);
  let by_id =
    List.map
      (fun l ->
        let j = Json.of_string l |> Result.get_ok in
        Alcotest.(check (option string)) "jsonrpc" (Some "2.0") (Json.string_opt "jsonrpc" j);
        (Option.value (Json.int_opt "id" j) ~default:0, j))
      lines
  in
  let find id = List.assoc id by_id in
  let init = find 1 in
  let info = Json.member_opt "serverInfo" (Json.member_opt "result" init |> Option.value ~default:`Null) in
  Alcotest.(check (option string)) "serverInfo.name" (Some "agentkb")
    (Option.bind info (fun j -> Json.string_opt "name" j));
  let list = find 2 in
  let tools = Json.list_opt "tools" (Json.member_opt "result" list |> Option.value ~default:`Null) in
  Alcotest.(check int) "24 tools" 24 (List.length (Option.value tools ~default:[]));
  let third = find 3 in
  let is_error, text = result_text third in
  Alcotest.(check bool) "tool ok" false is_error;
  let j = Json.of_string text |> Result.get_ok in
  Alcotest.(check (option string)) "tool" (Some "knowledge_list") (Json.string_opt "tool" j)

let test_http_body () =
  let api = fake_api () in
  let j =
    Mcp.handle_http ~api ~version ~auth:(auth_read ())
      ~body:(req 1 "tools/list" (`Assoc []))
  in
  Alcotest.(check bool) "tools in result" true
    (match Json.member_opt "result" j with Some (`Assoc _) -> true | _ -> false);
  let j = Mcp.handle_http ~api ~version ~auth:(auth_read ()) ~body:"{" in
  let err = Json.member_opt "error" j |> Option.value ~default:`Null in
  Alcotest.(check (option int)) "parse error" (Some (-32700)) (Json.int_opt "code" err)

let () =
  Alcotest.run "agentkb mcp"
    [
      ( "mcp",
        [
          Alcotest.test_case "initialize" `Quick test_initialize;
          Alcotest.test_case "tools/list" `Quick test_tools_list;
          Alcotest.test_case "tools/call search" `Quick test_tools_call_search;
          Alcotest.test_case "tool error is result" `Quick test_tools_call_error_is_result;
          Alcotest.test_case "write page refused" `Quick test_write_page_refused;
          Alcotest.test_case "admin tool gating" `Quick test_admin_tool_requires_admin;
          Alcotest.test_case "unknown method/tool" `Quick test_unknown_method_and_tool;
          Alcotest.test_case "notification no reply" `Quick test_notification_no_reply;
          Alcotest.test_case "parse error" `Quick test_parse_error;
          Alcotest.test_case "stdio loop" `Quick test_stdio_loop;
          Alcotest.test_case "http body" `Quick test_http_body;
        ] );
    ]

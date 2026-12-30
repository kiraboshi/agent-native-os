let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let cell ?(sid = None) () =
  `Assoc
    [
      ("id", `String "c-1");
      ( "dsh",
        `Assoc
          (match sid with
           | Some s -> [ ("root_session_id", `String s) ]
           | None -> []) );
    ]

let test_root_session () =
  check (Dsh_session_contract.root_session_id ~cell:(cell ()) = None) "none";
  check (Dsh_session_contract.root_session_id ~cell:(cell ~sid:(Some "s1") ()) = Some "s1") "some";
  check (Dsh_session_contract.existing_or_create ~cell:(cell ()) = `Create) "create";
  check (Dsh_session_contract.existing_or_create ~cell:(cell ~sid:(Some "s1") ()) = `Existing "s1") "existing";
  let c2 = Dsh_session_contract.set_root_session_id ~cell:(cell ()) ~session_id:"s2" in
  check (Dsh_session_contract.root_session_id ~cell:c2 = Some "s2") "set";
  check (Dsh_session_contract.workspace ~cell_dir:"/c" = "/c/workspace") "workspace";
  let req = Dsh_session_contract.session_create_request ~workspace:"/c/workspace" in
  check (Json_util.string_default "cwd" (Option.get (Json_util.member "request" req)) "" = "/c/workspace") "cwd";
  check (Dsh_session_contract.session_id_of_value (`Assoc [ ("sessionId", `String "s") ]) = Ok "s") "value";
  check (match Dsh_session_contract.session_id_of_value (`Assoc []) with Error _ -> true | _ -> false) "missing value"

let test_prompt () =
  check (Dsh_session_contract.mode_or_default None = "queue") "default mode";
  check (Dsh_session_contract.mode_or_default (Some "steer") = "steer") "mode";
  let req =
    Dsh_session_contract.prompt_request ~request_id:"cell-abc" ~session_id:"s1"
      ~mode:"queue" ~text:"hello"
  in
  let r = Option.get (Json_util.member "request" req) in
  check (Json_util.string_default "requestId" r "" = "cell-abc") "requestId";
  check (Json_util.string_default "sessionId" r "" = "s1") "sessionId";
  check (Json_util.string_default "mode" r "" = "queue") "mode";
  let content = Option.get (Json_util.member "content" r) in
  check (match content with `List [ `Assoc _ ] -> true | _ -> false) "content";
  let out =
    Dsh_session_contract.prompt_response ~cell_id:"c-1" ~accepted:true
      ~session_id:"s1" ~request_id:"cell-abc"
  in
  check (Json_util.bool_default "ok" out false) "ok";
  check (Json_util.bool_default "accepted" out false) "accepted";
  check (Json_util.string_default "request_id" out "" = "cell-abc") "request_id";
  check (Json_util.string_default "session_id" out "" = "s1") "session_id";
  check (Dsh_session_contract.prompt_missing |> Yojson.Safe.to_string |> String.length > 0) "missing";
  check (Dsh_session_contract.prompt_timeout = 30.0) "timeout"

let test_api_request () =
  let j =
    `Assoc
      [
        ("action", `String "prompt");
        ("params", `Assoc [ ("cell_id", `String "c-1"); ("text", `String "hi"); ("mode", `String "steer"); ("session", `String "s2") ]);
      ]
  in
  let r = Api.request_of_json j in
  check (r.session = Some "s2") "api session";
  check (r.mode = "steer") "api mode";
  let r = Api.request_of_json (`Assoc [ ("action", `String "prompt"); ("params", `Assoc []) ]) in
  check (r.mode = "queue") "api default mode"

let () =
  test_root_session ();
  test_prompt ();
  test_api_request ();
  print_endline "ok - dsh session contract"

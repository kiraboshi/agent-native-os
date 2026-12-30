let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_session () =
  let r = Dsh_session.prompt_request ~request_id:"cell-1" ~session_id:"s" ~mode:"queue" ~text:"hi" in
  check (match Json_util.member "request" r with Some req -> Json_util.string_default "sessionId" req "" = "s" | _ -> false) "request";
  let p = Dsh_session.prompt_response ~cell_id:"c" ~accepted:true ~session_id:"s" ~request_id:"r" in
  check (Json_util.bool_default "ok" p false) "response";
  let c = `Assoc [ ("id", `String "c"); ("dsh", `Assoc []) ] in
  let c2 = Dsh_session.root_session_update ~cell:c ~session_id:"s1" in
  check (Dsh_session.root_session_id ~cell:c2 = Some "s1") "update";
  check (Dsh_session.prompt_missing |> Yojson.Safe.to_string |> String.length > 0) "missing"

let () = test_session (); print_endline "ok - dsh session"

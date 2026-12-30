let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_list () =
  let s = `Assoc [ ("id", `String "session-98"); ("status", `String "running"); ("display", `Int 98); ("cdp_port", `Int 9225); ("pids", `Assoc []) ] in
  let r = Session_list.row ~session:s in
  check (Json_util.string_default "id" r "" = "session-98") "row";
  check (String.length (Session_list.line r) > 10) "line";
  check (List.length (Session_list.output ~sessions:[ s ]) = 1) "output"

let () = test_list (); print_endline "ok - session list"

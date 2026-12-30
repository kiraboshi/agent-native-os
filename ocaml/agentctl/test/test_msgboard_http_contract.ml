let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_http () =
  check (Msgboard_http_contract.channels_path = "/v1/channels") "channels";
  check (Msgboard_http_contract.messages_path "c1" 10 = "/v1/channels/c1/messages?limit=10") "messages";
  check (Msgboard_http_contract.channel_id_by_name ~channels:(`Assoc [ ("channels", `List [ `Assoc [ ("name", `String "general"); ("id", `String "x") ] ]) ]) ~name:"general" = Some "x") "lookup";
  check (Msgboard_http_contract.messages_from_response ~data:(`Assoc [ ("messages", `List [ `Assoc [] ]) ]) |> List.length = 1) "parse";
  check (Msgboard_http_contract.default_limit = 200) "limit";
  check (Msgboard_http_contract.auth_header ~token:"t" = ("Authorization", "Bearer t")) "auth"

let () = test_http (); print_endline "ok - msgboard http contract"

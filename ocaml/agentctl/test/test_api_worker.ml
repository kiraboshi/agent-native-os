let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_errors () =
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":1,\"action\":\"status\",\"params\":{}}" in
  check (match line with `Assoc f -> List.assoc_opt "id" f = Some (`Int 1) | _ -> false) "id";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":2,\"action\":\"nope\"}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "error";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":3,\"action\":\"quota_show\",\"params\":{\"cell_id\":\"c-1\"}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "quota error";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":4,\"action\":\"doctor\",\"params\":{}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool true) | _ -> false) | _ -> false) "doctor ok";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":5,\"action\":\"bootstrap\",\"params\":{\"cell_id\":\"c-1\"}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "bootstrap missing";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":6,\"action\":\"start\",\"params\":{\"cell_id\":\"c-1\"}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "start missing";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":7,\"action\":\"stop\",\"params\":{\"cell_id\":\"c-1\"}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "stop missing";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":8,\"action\":\"dsh_session\",\"params\":{\"cell_id\":\"c-1\"}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "dsh session missing";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":9,\"action\":\"provision\",\"params\":{\"cell_id\":\"c-1\"}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "provision missing";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":10,\"action\":\"prompt\",\"params\":{\"cell_id\":\"c-1\",\"text\":\"hi\"}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "prompt missing";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":11,\"action\":\"exec\",\"params\":{\"cell_id\":\"c-1\",\"command\":[\"true\"]}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool true) | _ -> false) | _ -> false) "exec ok"

let () = test_errors (); print_endline "ok - api worker"

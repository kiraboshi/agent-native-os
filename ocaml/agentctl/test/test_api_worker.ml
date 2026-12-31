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
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> (match List.assoc_opt "checks" o with Some (`List _) -> List.mem_assoc "ok" o | _ -> false) | _ -> false) | _ -> false) "doctor ok";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":5,\"action\":\"bootstrap\",\"params\":{\"cell_id\":\"c-1\"}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "bootstrap missing";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":20,\"action\":\"show\",\"params\":{\"cell_id\":\"c-1\"}}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "show missing bare";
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
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "exec missing";
  let line = Api_worker.handle_line ~root:"/tmp/no" "[]" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "non object";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":12,\"action\":\"list\",\"params\":1}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool false) | _ -> false) | _ -> false) "bad params";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":13,\"action\":\"list\",\"params\":[\"ab\"]}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool true) | _ -> false) | _ -> false) "pair params";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":14,\"action\":\"list\",\"params\":[\"ab\",\"cd\"]}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool true) | _ -> false) | _ -> false) "pair params multiple";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":15,\"action\":\"list\",\"params\":[[\"a\",\"b\"]]}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool true) | _ -> false) | _ -> false) "nested pair params";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":16,\"action\":\"list\",\"params\":[[\"abc\",\"d\"]]}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool true) | _ -> false) | _ -> false) "long pair params";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":17,\"action\":\"list\",\"params\":[[\"a\",1]]}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool true) | _ -> false) | _ -> false) "value pair params";
  let line = Api_worker.handle_line ~root:"/tmp/no" "{\"id\":18,\"action\":\"list\",\"params\":[[\"a\",[\"b\"]]]}" in
  check (match line with `Assoc f -> (match List.assoc_opt "out" f with Some (`Assoc o) -> List.assoc_opt "ok" o = Some (`Bool true) | _ -> false) | _ -> false) "nested value pair params"

let test_bootstrap_params () =
  let d = Filename.temp_file "agentctl-api-bootstrap-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  (try
     let spec = Spec.parse Spec.default_toml in
     match Cell_create.create ~root:d ~euid:1000 ~egid:1000 spec with
     | Error _ -> failwith "create"
     | Ok cell ->
         let cid = Json_util.string_default "id" cell "" in
         let line =
           Api_worker.handle_line ~root:d
             (Printf.sprintf "{\"id\":1,\"action\":\"bootstrap\",\"params\":{\"cell_id\":\"%s\",\"only\":\"register\",\"skip_online_wait\":true}}" cid)
         in
         let out = match line with `Assoc f -> Option.get (List.assoc_opt "out" f) | _ -> failwith "response" in
         check (Json_util.bool_default "ok" out false) "bootstrap register via worker";
         let c = match State_store.read_cell d cid with Ok c -> c | Error _ -> failwith "read" in
         check (Json_util.string_default "status" c "" = "active") "active after register";
         cleanup ()
   with e ->
     cleanup ();
     raise e)

let () = test_errors (); test_bootstrap_params (); print_endline "ok - api worker"

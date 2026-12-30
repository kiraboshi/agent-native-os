let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let with_root f =
  let d = Filename.temp_file "agentctl-status-budget-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try
    let x = f d in
    cleanup ();
    x
  with e ->
    cleanup ();
    raise e

let test_budget () =
  with_root (fun root ->
      let cell_id = "c-00000001" in
      let cell =
        `Assoc
          [
            ("id", `String cell_id);
            ("status", `String "active");
            ("tier", `String "same-uid");
            ("mirror", `Assoc [ ("integrity", `String "best-effort") ]);
            ("cgroup", `Assoc [ ("memory_max", `String "4G") ]);
            ("ports", `Assoc []);
            ("xmpp", `Assoc [ ("domain", `String "d") ]);
          ]
      in
      State_store.write_cell root cell_id cell;
      match Cell_status.status_view ~root ~cell_id () with
      | Error e -> fail "status error: %s" e
      | Ok j ->
          let b = Option.get (Json_util.member "budget" j) in
          check (Json_util.bool_default "ok" b false) "budget ok";
          check (Json_util.int_default "requested_sessions" b 0 = 1) "sessions";
          check (Json_util.int_default "session_memory_bytes" b 0 = 4294967296) "session bytes";
          check (Json_util.int_default "cell_memory_max" b 0 = 4294967296) "cell cap";
          check (Json_util.int_default "needed" b 0 = 4294967296) "needed")

let () = test_budget (); print_endline "ok - cell status budget"

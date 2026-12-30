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

let write path text =
  State_store.rec_mkdir (Filename.dirname path);
  let oc = open_out_bin path in
  output_string oc text;
  close_out oc

let test_budget () =
  with_root (fun root ->
      let cell_id = "c-00000001" in
      let runtime = Filename.concat root "runtime" in
      let data = Msgboard_argv_contract.shared_vhost_data_dir ~shared_xmpp_dir:(Filename.concat runtime "xmpp-shared") ~domain:"c-1.cells.local" in
      write (Filename.concat (Filename.concat data "accounts") "a.dat") "1234567890";
      write (Filename.concat (Filename.concat data "accounts") "b.dat") "12345";
      let cell =
        `Assoc
          [
            ("id", `String cell_id);
            ("status", `String "active");
            ("tier", `String "same-uid");
            ("mirror", `Assoc [ ("integrity", `String "best-effort") ]);
            ("ports", `Assoc []);
            ( "xmpp",
              `Assoc
                [
                  ("domain", `String "c-1.cells.local");
                  ("mode", `String "shared-vhost");
                  ("shared_accounts_max", `Int 1);
                  ("shared_bytes_max", `Int 100);
                ] );
          ]
      in
      State_store.write_cell root cell_id cell;
      match Cell_status.status_view ~root ~cell_id () with
      | Error e -> fail "status error: %s" e
      | Ok j ->
          let h = Option.get (Json_util.member "health" j) in
          let b = Option.get (Json_util.member "shared_budget" h) in
          check (Json_util.bool_default "ok" b true = false) "budget over";
          check (Json_util.int_default "accounts" b 0 = 2) "accounts";
          check (Json_util.int_default "bytes" b 0 = 15) "bytes";
          check (Json_util.string_default "state" j "" = "DEGRADED") "degraded")

let () = test_budget (); print_endline "ok - cell status shared budget"

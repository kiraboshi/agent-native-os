let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let with_root f =
  let d = Filename.temp_file "agentctl-status-live-" "" in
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

let test_live () =
  with_root (fun root ->
      let cell_id = "c-00000001" in
      let cdir = Filename.concat (Filename.concat root "cells") cell_id in
      write (Filename.concat (Filename.concat cdir "run") "dsh.pid") (string_of_int (Unix.getpid ()));
      write (Filename.concat (Filename.concat (Filename.concat cdir "comms") "prosody") "prosody.pid")
        (string_of_int (Unix.getpid ()));
      let cell =
        `Assoc
          [
            ("id", `String cell_id);
            ("status", `String "active");
            ("tier", `String "same-uid");
            ("mirror", `Assoc [ ("integrity", `String "best-effort") ]);
            ("ports", `Assoc []);
            ("xmpp", `Assoc [ ("domain", `String "d") ]);
          ]
      in
      State_store.write_cell root cell_id cell;
      match Cell_status.status_view ~root ~cell_id () with
      | Error e -> fail "status error: %s" e
      | Ok j ->
          let live = Option.get (Json_util.member "live" j) in
          check (Json_util.int_default "dsh_pid" live 0 = Unix.getpid ()) "dsh pid";
          check (Json_util.int_default "prosody_pid" live 0 = Unix.getpid ()) "prosody pid";
          check (Json_util.string_default "state" j "" = "active") "state")

let () = test_live (); print_endline "ok - cell status live pids"

let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let with_root f =
  let d = Filename.temp_file "agentctl-status-spool-" "" in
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

let test_lag () =
  with_root (fun root ->
      let cell_id = "c-00000001" in
      let cdir = Filename.concat (Filename.concat root "cells") cell_id in
      let spool = Filename.concat (Filename.concat cdir "mirror") "spool" in
      List.iter
        (fun name -> write (Filename.concat spool name) "{}")
        [ "1.json"; "2.json"; "10.json"; "bad.json"; "3.txt" ];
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
          let h = Option.get (Json_util.member "health" j) in
          check (Json_util.int_default "mirror_lag" h 0 = 7) "lag";
          check (Json_util.string_default "state" j "" = "DEGRADED") "degraded")

let () = test_lag (); print_endline "ok - cell status spool lag"

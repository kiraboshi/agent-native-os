let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f = let d = Filename.temp_file "agentctl-sstatus-" "" in Sys.remove d; Unix.mkdir d 0o700; let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_status () =
  with_root (fun runtime ->
      ignore (Session_store.create ~runtime ~display:98 ~cdp_port:9225 ~http_port:18765 ~network_mode:"isolated");
      check (match Session_status.status_view ~runtime ~sid:"session-98" with Ok j -> Json_util.string_default "status" j "" = "created" | _ -> false) "status";
      check (match Session_status.stop ~runtime ~sid:"session-98" with Ok j -> Json_util.bool_default "ok" j false | _ -> false) "stop";
      check (match Session_status.status_view ~runtime ~sid:"session-98" with Ok j -> Json_util.string_default "status" j "" = "stopped" | _ -> false) "stopped")

let () = test_status (); print_endline "ok - session status"

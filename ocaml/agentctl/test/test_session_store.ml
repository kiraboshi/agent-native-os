let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f = let d = Filename.temp_file "agentctl-session-" "" in Sys.remove d; Unix.mkdir d 0o700; let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_create () =
  with_root (fun runtime ->
      match Session_store.create ~runtime ~display:98 ~cdp_port:9225 ~http_port:18765 ~network_mode:"isolated" with
      | Error e -> fail "%s" e
      | Ok j ->
          check (Json_util.string_default "id" j "" = "session-98") "id";
          check (match State_store.read_session runtime "session-98" with Ok _ -> true | _ -> false) "state";
          check (match Session_store.create ~runtime ~display:98 ~cdp_port:9225 ~http_port:18765 ~network_mode:"isolated" with Error _ -> true | _ -> false) "duplicate";
          check (match Session_store.destroy ~runtime ~sid:"session-98" with Ok j -> Json_util.bool_default "ok" j false | _ -> false) "destroy";
          check (not (Sys.file_exists (State_store.session_dir runtime "session-98"))) "removed")

let () = test_create (); print_endline "ok - session store"

let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f =
  let d = Filename.temp_file "agentctl-store-" "" in
  Sys.remove d; Unix.mkdir d 0o700;
  let finally () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try let x = f d in finally (); x with e -> finally (); raise e

let test_roundtrip () =
  with_root (fun root ->
      let runtime = Filename.concat root "runtime" in
      let sid = "session-1" in
      let state = `Assoc [ ("id", `String sid); ("display", `Int 98) ] in
      State_store.write_session runtime sid state;
      check (match State_store.read_session runtime sid with Ok (_, j) -> Json_util.int_default "display" j 0 = 98 | _ -> false) "session";
      check (match State_store.find_session runtime ~sid () with Ok (s, _) -> s = sid | _ -> false) "find";
      let h = State_store.host_record ~host_id:"h1" ~root:(State_store.host_dir root "h1") ~created_at:"now" ~service_account:None ~display_base:200 ~port_base:20000 ~network_policy:"isolated" ~stage_dir:"/stage" in
      State_store.write_host root "h1" h;
      check (match State_store.read_host root "h1" with Ok j -> Json_util.string_default "id" j "" = "h1" | _ -> false) "host";
      check (State_store.valid_host_id "h-1_ok") "host id";
      check (not (State_store.valid_host_id "bad/id")) "bad host id";
      let c = `Assoc [ ("id", `String "c-00000001") ] in
      State_store.write_cell root "c-00000001" c;
      check (match State_store.read_cell root "c-00000001" with Ok j -> Json_util.string_default "id" j "" = "c-00000001" | _ -> false) "cell";
      check (List.length (State_store.session_paths runtime sid) = 9) "paths")

let test_missing () =
  with_root (fun root ->
      check (match State_store.find_session (Filename.concat root "runtime") ~sid:"nope" () with Error _ -> true | _ -> false) "missing session")

let () =
  List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1)
    [ ("state roundtrip", test_roundtrip); ("missing state", test_missing) ]

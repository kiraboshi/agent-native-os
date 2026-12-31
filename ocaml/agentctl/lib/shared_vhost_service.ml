(** P2 shared-vhost Prosody lifecycle. *)

let root_dir root = Filename.concat (Paths.runtime_of_root root) "xmpp-shared"
let pidfile root = Filename.concat (root_dir root) "prosody.pid"

let data_dir_of_cell root _cell_id cell =
  let dom = Comms_service.domain_of_cell cell in
  Filename.concat (Filename.concat (root_dir root) "data") (Msgboard_argv_contract.prosody_path_encode dom)

let dir_stats dir =
  let total = ref 0 in
  let rec walk p =
    if Sys.file_exists p && Sys.is_directory p then
      Array.iter (fun n -> walk (Filename.concat p n)) (Sys.readdir p)
    else if Sys.file_exists p && not (Sys.is_directory p) then
      (try total := !total + (Unix.stat p).st_size with _ -> ())
  in
  if Sys.file_exists dir then walk dir;
  let acc_dir = Filename.concat dir "accounts" in
  let accounts =
    if Sys.file_exists acc_dir && Sys.is_directory acc_dir then
      Sys.readdir acc_dir |> Array.to_list |> List.filter (fun n -> Filename.check_suffix n ".dat") |> List.length
    else 0
  in
  (accounts, !total)

let accounting ~root ~cell_id ~cell =
  let data_dir = data_dir_of_cell root cell_id cell in
  let accounts, bytes = dir_stats data_dir in
  Shared_vhost_accounting_contract.accounting ~cell_id ~data_dir ~accounts ~bytes

let budget ~root ~cell_id ~cell =
  let a = accounting ~root ~cell_id ~cell in
  let accounts = Json_util.int_default "accounts" a 0 in
  let bytes = Json_util.int_default "bytes" a 0 in
  let xmpp = match Json_util.member "xmpp" cell with Some x -> x | None -> `Assoc [] in
  Shared_vhost_accounting_contract.budget ~accounts ~bytes ~accounts_max:(Shared_vhost_accounting_contract.accounts_max ~xmpp) ~bytes_max:(Shared_vhost_accounting_contract.bytes_max ~xmpp)

let record ~root ~cell_id ~cell =
  let a = accounting ~root ~cell_id ~cell in
  let b = budget ~root ~cell_id ~cell in
  let updated = Shared_vhost_accounting_contract.record_accounting ~cell ~accounting:a ~budget:b in
  State_store.write_cell root cell_id updated;
  (a, b)


let cells root =
  let d = Filename.concat root "cells" in
  if not (Sys.file_exists d) then []
  else Sys.readdir d |> Array.to_list |> List.sort String.compare |> List.filter_map (fun id ->
    let p = Filename.concat (Filename.concat d id) "cell.json" in
    match State_store.read_json p with
    | Ok (`Assoc _ as c) -> (match Json_util.member "xmpp" c with Some x when Json_util.string_default "mode" x "" = "shared-vhost" -> Some (id, c) | _ -> None)
    | _ -> None)

let run ~root ~mode =
  let shared = root_dir root in
  State_store.rec_mkdir (Filename.concat shared "data");
  let cs = cells root in
  let cfg = Filename.concat shared "prosody.cfg.lua" in
  let vhost_cfgs = List.map (fun (id, c) -> Comms_register_service.render_shared_vhost ~root ~cell_id:id ~cell:c) cs in
  let checkout = Option.value ~default:(Sys.getcwd ()) (Sys.getenv_opt "AGENTCTL_CHECKOUT") in
  let plugin_paths = Filename.concat (Filename.concat checkout "spec") "prosody-modules" in
  let cfg_text = Shared_prosody_contract.shared_cfg ~plugin_paths ~shared_dir:shared ~includes:vhost_cfgs in
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 cfg in output_string oc cfg_text; close_out oc;
  match mode with
  | "status" | "render" ->
      let accs = List.map (fun (id, c) -> let a, _ = record ~root ~cell_id:id ~cell:c in a) cs in
      let buds = List.map (fun (id, c) -> let _, b = record ~root ~cell_id:id ~cell:c in b) cs in
      `Assoc [ ("config", `String cfg); ("cells", `List (List.map (fun (id, _) -> `String id) cs)); ("count", `Int (List.length cs)); ("accounting", `List accs); ("budgets", `List buds) ]
  | "check" ->
      let missing = ref [] in
      if Comms_service.find_binary "prosody" = None then missing := "prosody binary not found on PATH" :: !missing;
      let probe = Filename.concat (Filename.concat shared "data") ".write-test" in
      (try let f = open_out probe in output_string f "ok"; close_out f; Unix.unlink probe with _ -> missing := "shared data dir not writable" :: !missing);
      let ok = !missing = [] in
      `Assoc [ ("ok", `Bool ok); ("prosody", `String (Option.value ~default:"" (Comms_service.find_binary "prosody"))); ("config", `String cfg); ("shared_dir", `String shared); ("cells", `List (List.map (fun (id, _) -> `String id) cs)); ("missing", `List (List.map (fun s -> `String s) !missing)) ]
  | "start" ->
      let pf = pidfile root in
      let already =
        match State_store.read_file pf with
        | Some s -> (try Host_executor.pid_alive (int_of_string (String.trim s)) with _ -> false)
        | None -> false
      in
      if already then `Assoc [ ("ok", `Bool true); ("already_running", `Bool true) ]
      else
        let bin = Option.value ~default:"prosody" (Comms_service.find_binary "prosody") in
        let pid = Host_executor.spawn_detached ~argv:[ bin; "--config"; cfg; "-F" ] ~log_path:(Filename.concat shared "prosody.out.log") ~pidfile:pf in
        `Assoc [ ("ok", `Bool true); ("pid", `Int pid); ("config", `String cfg) ]
  | "stop" ->
      ignore (Host_executor.stop_pidfile (pidfile root));
      `Assoc [ ("ok", `Bool true); ("stopped", `Bool true) ]
  | _ -> Json_util.error "usage" "shared-vhost: status|render|check|start|stop"

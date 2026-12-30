(** P2 real comms account registration and shared-vhost helpers. *)

let shared_root ~root = Filename.concat (Filename.concat root "runtime") "xmpp-shared"

let shared_cfg ~root ~cell_id = Filename.concat (Filename.concat (shared_root ~root) "vhosts") (cell_id ^ ".cfg.lua")

let render_shared_vhost ~root ~cell_id ~cell =
  let dom = Comms_service.domain_of_cell cell in
  let shared = shared_root ~root in
  let data = Filename.concat (Filename.concat (Filename.concat shared "data") (Msgboard_argv_contract.prosody_path_encode dom)) "" in
  State_store.rec_mkdir data;
  let inc = shared_cfg ~root ~cell_id in
  State_store.rec_mkdir (Filename.dirname inc);
  let cfg =
    Printf.sprintf "VirtualHost %S\n  data_path = %S\n  modules_enabled = { \"roster\", \"saslauth\", \"mam\", \"offline\", \"cell_quota\" }\n  modules_disabled = { \"s2s\" }\n  cell_quota_accounts_max = 50\n  cell_quota_bytes_max = %d\n  cell_quota_data_dir = %S\nComponent \"conference.%s\" \"muc\"\n  name = \"Cell %s conferences\"\n" dom data (100 * 1024 * 1024) data dom cell_id
  in
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 inc in
  output_string oc cfg;
  close_out oc;
  inc

let register ~root ~cell_id ~cell ~name =
  if name = "" then Json_util.error "usage" "agentctl: --name required"
  else
    let cfg =
      match Json_util.member "xmpp" cell with
      | Some x when Json_util.string_default "mode" x "" = "shared-vhost" -> render_shared_vhost ~root ~cell_id ~cell
      | _ ->
          let c = Comms_service.config_path ~root cell_id in
          if not (Sys.file_exists c) then c
          else c
    in
    if not (Sys.file_exists cfg) then Json_util.error "bad_state" "comms not rendered yet; run cell comms start first"
    else
      let domain = Comms_service.domain_of_cell cell in
      let pw = Comms_service.generate_password () in
      let binary = Option.value ~default:"prosodyctl" (Comms_service.find_binary "prosodyctl") in
      let env = ("PROSODY_CONFIG", cfg) :: Comms_service.base_env ~root ~cell_id ~cell in
      let rc = Comms_service.run_command ~argv:[ binary; "register"; name; domain; pw ] ~env in
      if rc <> 0 then Json_util.error "comms_failed" "prosodyctl register failed"
      else (
        let accts = Comms_service.read_accounts ~root cell_id in
        let accts = Comms_accounts.accounts_update ~existing:accts ~name ~domain ~password:pw in
        State_store.atomic_write ~mode:0o600 (Comms_service.account_path ~root cell_id) accts;
        let jid = Comms_accounts.jid ~name ~domain in
        let detail = Comms_accounts.audit_detail ~jid ~password:pw in
        ignore (Audit_store.append_cell root cell_id ~action:"comms.account.create" ~detail);
        Comms_accounts.register_response ~jid)

let audit ~root ~cell_id =
  let cdir = State_store.cell_dir root cell_id in
  let data = Filename.concat (Filename.concat (Filename.concat cdir "comms") "msgboard") "board-data" in
  let hits = ref [] in
  let rec walk p =
    if Sys.file_exists p && Sys.is_directory p then Array.iter (fun n -> walk (Filename.concat p n)) (Sys.readdir p)
    else if Sys.file_exists p && not (Sys.is_directory p) then (
      match State_store.read_file p with
      | Some s when String.length s > 0 ->
          let re = Str.regexp "fbt_[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]\\.[A-Za-z0-9_-]+" in
          if (try ignore (Str.search_forward re s 0); true with Not_found -> false) then hits := p :: !hits
      | _ -> ())
  in
  walk data;
  let count = List.length !hits in
  if count > 0 then ignore (Audit_store.append_cell root cell_id ~action:"comms.token_leak" ~detail:(`Assoc [ ("count", `Int count); ("targets", `List (List.map (fun p -> `String p) !hits)) ]));
  Json_util.with_ok true (`Assoc [ ("cell", `String cell_id); ("ok", `Bool (count = 0)); ("hits", `Int count) ])

(** P2 real DSH profile materialization. *)

let checkout_root () = Option.value ~default:(Sys.getcwd ()) (Sys.getenv_opt "AGENTCTL_CHECKOUT")

let replace_all ~sub ~by s =
  let re = Str.regexp_string sub in
  Str.global_replace re by s

let render_file ~src ~dst ~replacements =
  match State_store.read_file src with
  | None -> None
  | Some text ->
      let text = List.fold_left (fun acc (sub, by) -> replace_all ~sub ~by acc) text replacements in
      State_store.rec_mkdir (Filename.dirname dst);
      let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 dst in
      output_string oc text;
      close_out oc;
      Some text

let rec copy_tree src dst =
  if Sys.file_exists src then (
    let st = Unix.stat src in
    if st.st_kind = Unix.S_DIR then (
      State_store.rec_mkdir dst;
      Array.iter (fun n -> copy_tree (Filename.concat src n) (Filename.concat dst n)) (Sys.readdir src))
    else if st.st_kind = Unix.S_REG then (
      State_store.rec_mkdir (Filename.dirname dst);
      match State_store.read_file src with Some data -> let oc = open_out_bin dst in output_string oc data; close_out oc | None -> ()))

let init ~root ~cell_id ~cell =
  let cdir = State_store.cell_dir root cell_id in
  let repo = checkout_root () in
  let domain = Comms_service.domain_of_cell cell in
  let xmpp = match Json_util.member "xmpp" cell with Some x -> x | None -> `Assoc [] in
  let muc = Json_util.string_default "muc_domain" xmpp "" in
  let profile = match Json_util.member "dsh" cell with Some d -> Json_util.string_default "profile" d "cell" | None -> "cell" in
  let prof_dir = Filename.concat (Filename.concat (Filename.concat cdir "dsh-home") "profiles") profile in
  State_store.rec_mkdir prof_dir;
  let pkg_src = Filename.concat repo "dsh/cell-profile/package.json" in
  let patch_src = Filename.concat repo "dsh/cell-profile/cordis.patch.yml" in
  let wake_link = Filename.concat repo "dsh/plugins/dsh-xmpp-wake" in
  let knowledge_link = Filename.concat repo "dsh/plugins/dsh-knowledge" in
  let pkg = render_file ~src:pkg_src ~dst:(Filename.concat prof_dir "package.json") ~replacements:[ ("{{XMPP_WAKE_LINK}}", wake_link); ("{{KNOWLEDGE_LINK}}", knowledge_link) ] in
  let patch = render_file ~src:patch_src ~dst:(Filename.concat prof_dir "cordis.patch.yml") ~replacements:[ ("{{CELL_ID}}", cell_id); ("{{DOMAIN}}", domain); ("{{MUC_DOMAIN}}", muc); ("{{XMPP_PORT}}", string_of_int (if Cell_isolation_service.active ~cell then 5222 else Cell_lifecycle_service.port_of_cell cell "xmpp_c2s" 5222)); ("{{MSGBOARD_PORT}}", string_of_int (if Cell_isolation_service.active ~cell then 8080 else Cell_lifecycle_service.port_of_cell cell "msgboard" 8080)); ("{{ROOT_ROLE}}", match Json_util.member "dsh" cell with Some d -> Json_util.string_default "root_agent_role" d "lead" | None -> "lead") ] in
  let digest = match pkg, patch with Some a, Some b -> Digestif.SHA256.(to_hex (digest_string (a ^ b))) | _ -> "" in
  let src_skill = Filename.concat (Filename.concat (Option.value ~default:"/root" (Sys.getenv_opt "HOME")) ".dsh") "skills/agent-xmpp" in
  let dst_skill = Filename.concat (Filename.concat (Filename.concat cdir "dsh-home") "skills") "agent-xmpp" in
  if Sys.file_exists src_skill && not (Sys.file_exists dst_skill) then copy_tree src_skill dst_skill;
  let roles_src = Filename.concat repo "dsh/fleet-roles" in
  let roles_dst = Filename.concat (Filename.concat (Filename.concat cdir "workspace") ".dsh/agents") "roles" in
  State_store.rec_mkdir roles_dst;
  (if Sys.file_exists roles_src && Sys.is_directory roles_src then Array.iter (fun name -> if Filename.check_suffix name ".md" then ignore (render_file ~src:(Filename.concat roles_src name) ~dst:(Filename.concat roles_dst name) ~replacements:[ ("{{DOMAIN}}", domain); ("{{MUC_DOMAIN}}", muc); ("{{MSGBOARD_PORT}}", string_of_int (if Cell_isolation_service.active ~cell then 8080 else Cell_lifecycle_service.port_of_cell cell "msgboard" 8080)) ])) (Sys.readdir roles_src));
  let nm = Filename.concat (Filename.concat prof_dir "node_modules") "@local" in
  State_store.rec_mkdir nm;
  let link p target = if not (Sys.file_exists p) then try Unix.symlink target p with Unix.Unix_error _ -> () in
  link (Filename.concat nm "dsh-xmpp-wake") wake_link;
  link (Filename.concat nm "dsh-knowledge") knowledge_link;
  let updated = match cell with `Assoc f -> let d = match List.assoc_opt "dsh" f with Some (`Assoc x) -> x | _ -> [] in `Assoc (("dsh", `Assoc (("profile_digest", `String digest) :: List.remove_assoc "profile_digest" d)) :: List.remove_assoc "dsh" f) | _ -> cell in
  State_store.write_cell root cell_id updated;
  ignore (Cell_quota_service.rewrite_profile ~root ~cell_id ~cell:updated);
  ignore (Audit_store.append_cell root cell_id ~action:"dsh.profile.init" ~detail:(`Assoc [ ("profile", `String profile); ("digest", `String digest) ]));
  Json_util.with_ok true (`Assoc [ ("profile_dir", `String prof_dir); ("digest", `String digest) ])

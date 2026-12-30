let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_config () =
  let cell = `Assoc [ ("ports", `Assoc [ ("xmpp_c2s", `Int 5222); ("msgboard", `Int 5224) ]) ] in
  check (Cell_config.comms_ports ~cell = (5222, 5224)) "ports";
  let pkg, patch, digest = Cell_config.render_profile ~cell_id:"c-1" ~domain:"d" ~muc_domain:"m" ~xmpp_port:5222 ~msgboard_port:5224 ~root_role:"lead" ~wake_link:"/w" ~knowledge_link:"/k" ~package_tpl:"wake={{XMPP_WAKE_LINK}} know={{KNOWLEDGE_LINK}}" ~patch_tpl:"{{CELL_ID}} {{DOMAIN}} {{MUC_DOMAIN}} {{XMPP_PORT}} {{MSGBOARD_PORT}} {{ROOT_ROLE}}" in
  check (String.length digest = 64) "digest";
  check (patch = "c-1 d m 5222 5224 lead") "patch";
  check (pkg = "wake=/w know=/k") "pkg";
  check (Cell_config.render_role ~domain:"d" ~muc_domain:"m" ~msgboard_port:5224 "{{DOMAIN}} {{MSGBOARD_PORT}}" = "d 5224") "role";
  check (String.length (Cell_config.profile_dir ~root:"/r" ~cell_id:"c-1" ~profile:"cell") > 0) "path"

let () = test_config (); print_endline "ok - cell config"

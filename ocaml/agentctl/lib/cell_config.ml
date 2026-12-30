(** Pure cell comms and DSH profile path/config contracts. *)

let comms_ports ~(cell : Yojson.Safe.t) =
  let ports = match Json_util.member "ports" cell with Some v -> v | None -> `Assoc [] in
  (Json_util.int_default "xmpp_c2s" ports 0, Json_util.int_default "msgboard" ports 0)

let profile_dir ~root ~cell_id ~profile =
  Filename.concat (Filename.concat (Filename.concat (Filename.concat root "cells") cell_id) "dsh-home/profiles") profile

let roles_dir ~root ~cell_id =
  Filename.concat (Filename.concat (Filename.concat (Filename.concat (Filename.concat root "cells") cell_id) "workspace/.dsh/agents") "roles") ""

let dsh_home ~root ~cell_id = Filename.concat (Filename.concat (Filename.concat root "cells") cell_id) "dsh-home"

let comms_dir ~root ~cell_id = Filename.concat (Filename.concat (Filename.concat root "cells") cell_id) "comms"

let render_profile ~cell_id ~domain ~muc_domain ~xmpp_port ~msgboard_port ~root_role ~wake_link ~knowledge_link ~package_tpl ~patch_tpl =
  let package =
    package_tpl
    |> Str.global_replace (Str.regexp_string "{{XMPP_WAKE_LINK}}") wake_link
    |> Str.global_replace (Str.regexp_string "{{KNOWLEDGE_LINK}}") knowledge_link
  in
  let patch =
    patch_tpl
    |> Str.global_replace (Str.regexp_string "{{CELL_ID}}") cell_id
    |> Str.global_replace (Str.regexp_string "{{DOMAIN}}") domain
    |> Str.global_replace (Str.regexp_string "{{MUC_DOMAIN}}") muc_domain
    |> Str.global_replace (Str.regexp_string "{{XMPP_PORT}}") (string_of_int xmpp_port)
    |> Str.global_replace (Str.regexp_string "{{MSGBOARD_PORT}}") (string_of_int msgboard_port)
    |> Str.global_replace (Str.regexp_string "{{ROOT_ROLE}}") root_role
  in
  (package, patch, Digestif.SHA256.(to_hex (digest_string (package ^ patch))))

let render_role ~domain ~muc_domain ~msgboard_port text =
  text
  |> Str.global_replace (Str.regexp_string "{{DOMAIN}}") domain
  |> Str.global_replace (Str.regexp_string "{{MUC_DOMAIN}}") muc_domain
  |> Str.global_replace (Str.regexp_string "{{MSGBOARD_PORT}}") (string_of_int msgboard_port)

let comms_start_response ~cell_id ~c2s ~msgboard =
  `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("c2s_port", `Int c2s); ("msgboard_port", `Int msgboard) ]

let dsh_profile_response ~profile_dir ~digest = `Assoc [ ("ok", `Bool true); ("profile_dir", `String profile_dir); ("digest", `String digest) ]

(** P2 shared-vhost configuration service. *)

let render ~root ~cell_id ~cell = Comms_register_service.render_shared_vhost ~root ~cell_id ~cell
let status ~root ~cell_id =
  let cfg = Comms_register_service.shared_cfg ~root ~cell_id in
  Json_util.with_ok true (`Assoc [ ("config", `String cfg); ("exists", `Bool (Sys.file_exists cfg)) ])

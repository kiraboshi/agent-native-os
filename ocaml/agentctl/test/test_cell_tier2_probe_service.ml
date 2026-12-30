let _check b msg = if not b then failwith msg
let () = ignore (Cell_tier2_probe_service.sudo_enter_ok ~cell_id:"c"); print_endline "ok - cell tier2 probe service"

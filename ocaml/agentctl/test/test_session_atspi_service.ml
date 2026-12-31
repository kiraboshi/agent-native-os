let check b msg = if not b then failwith msg
let () = check (Session_atspi_service.bus_ready ~dbus_send:"/bin/false" = false) "bus false"; print_endline "ok - session atspi service"

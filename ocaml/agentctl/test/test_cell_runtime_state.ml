let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_runtime () =
  check (Cell_runtime_state.comms_stop_status "active" = "stopped") "status";
  let s = Cell_runtime_state.comms_status ~cell_id:"c-1" ~isolated:true ~c2s:5222 ~mport:5224 ~p_open:true ~m_open:true ~msgboard_health:(Some (`Assoc [ ("ok", `Bool true) ])) in
  check (match Json_util.member "msgboard" s with Some (`Assoc f) -> List.mem_assoc "health" f | _ -> false) "health";
  let cell = `Assoc [ ("id", `String "c-1"); ("tier", `String "same-uid"); ("xmpp", `Assoc [ ("domain", `String "d") ]); ("port_base", `Int 19300); ("display_base", `Int 120) ] in
  let reg = Cell_runtime_state.fleet_registry ~existing:None ~cell in
  check (match reg with `Assoc f -> (match List.assoc_opt "cells" f with Some (`Assoc c) -> List.mem_assoc "c-1" c | _ -> false) | _ -> false) "registry";
  check (Json_util.int_default "stopped" (Cell_runtime_state.dsh_stop_response ~pid:(Some 42)) 0 = 42) "dsh"

let () = test_runtime (); print_endline "ok - cell runtime state"

let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_bridge () =
  let env = `Assoc [ ("cell_id", `String "c-1"); ("seq", `Int 1); ("hash", `String "h"); ("kind", `String "bridge.heartbeat"); ("payload", `Assoc []); ("ts", `Float 1.0) ] in
  let sig_ = Bridge_health.sign ~key:"k" env in
  let env = match env with `Assoc f -> `Assoc (f @ [ ("sig", `String sig_) ]) | _ -> env in
  check (Bridge_health.verify ~key:"k" env) "verify";
  check (Bridge_health.canonical_body env = Json_util.canonical_json (Bridge_health.envelope_body env)) "canonical";
  let h = Bridge_health.health_view ~now:10.0 ~gap_timeout:2.0 ~last_hb:[ ("c-1", 1.0) ] in
  check (match h with `Assoc f -> (match List.assoc_opt "cells" f with Some (`Assoc c) -> List.mem_assoc "c-1" c | _ -> false) | _ -> false) "health";
  check (String.length (Bridge_health.no_listener |> Yojson.Safe.to_string) > 0) "no listener"

let () = test_bridge (); print_endline "ok - bridge health"

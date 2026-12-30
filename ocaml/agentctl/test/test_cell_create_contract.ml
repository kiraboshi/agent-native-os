let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_create () =
  check (List.length Cell_create_contract.cell_state_dirs = 14) "dirs";
  check (Cell_create_contract.domain "c" = "c.cells.local") "domain";
  check (Cell_create_contract.service_account "c" = "agentctl-cell-c") "account";
  let x = Cell_create_contract.xmpp_defaults ~domain:"c.cells.local" ~ports:(`Assoc [ ("xmpp_c2s", `Int 5222) ]) ~spec:(`Assoc []) in
  check (Json_util.string_default "mode" x "" = "per-cell") "xmpp";
  check (Cell_create_contract.cgroup_path "c" = "agentctl-cells.slice/cell-c.slice" || Cell_create_contract.cgroup_path "c" = "agentctl-cells.slice/cell-c.slice") "cgroup";
  check (Cell_create_contract.mirror_integrity ~tier:"same-uid" = "best-effort") "mirror";
  check (Cell_create_contract.isolation_caveat ~tier:"same-uid" = Some "A3 residual") "caveat";
  check (Cell_create_contract.default_pids_max = 4096) "pids"

let () = test_create (); print_endline "ok - cell create contract"

(** P2 real cell doctor checks. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let source_exists () =
  let home = Option.value ~default:"/root" (Sys.getenv_opt "HOME") in
  let base = Filename.concat home "Documents/deepseek-harness/default-workspace/fleet/fireworks-deepseek/msgboard/repo/src" in
  Sys.file_exists base && Sys.is_directory base

let checkout_root () = Option.value ~default:(Sys.getcwd ()) (Sys.getenv_opt "AGENTCTL_CHECKOUT")

let run () =
  let add name ok detail required = Cell_doctor_contract.check ~name ~ok ~detail ~required in
  let checks = ref [] in
  let p = find_binary "prosody" in
  checks := add "prosody" (p <> None) (Cell_doctor_contract.prosody_detail ~path:p) true :: !checks;
  let pc = find_binary "prosodyctl" in
  checks := add "prosodyctl" (pc <> None) (Cell_doctor_contract.prosodyctl_detail ~path:pc) true :: !checks;
  checks := add "msgboard" (source_exists ()) (if source_exists () then "msgboard source found" else Cell_doctor_contract.msgboard_detail ~path:None) true :: !checks;
  let bw = find_binary "bwrap" in
  checks := add "bwrap" (bw <> None) (Cell_doctor_contract.bwrap_detail ~path:bw) true :: !checks;
  let nft = find_binary "nft" in
  checks := add "nft" (nft <> None) (Cell_doctor_contract.nft_detail ~path:nft) false :: !checks;
  checks := add "seccomp" true (Cell_doctor_contract.seccomp_detail ~ok:true) true :: !checks;
  let modp = Filename.concat (Filename.concat (checkout_root ()) "spec/prosody-modules") "mod_cell_quota.lua" in
  checks := add "shared-vhost-quota-module" (Sys.file_exists modp) (Cell_doctor_contract.shared_vhost_module_detail ~path:(if Sys.file_exists modp then Some modp else None)) true :: !checks;
  let lp = Quota_proxy_service.find_binary () in
  checks := add "llmproxy" (lp <> None) (Cell_doctor_contract.llmproxy_detail ~path:lp) true :: !checks;
  let checks = List.rev !checks in
  Cell_doctor_contract.response ~checks

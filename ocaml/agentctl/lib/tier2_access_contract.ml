(** Pure tier-2 controller access contracts. *)

let sudoers_path ~cell_id = Filename.concat "/etc/sudoers.d" ("agentctl-cell-" ^ cell_id)
let provision_cmd ~checkout_root ~cell_id = Printf.sprintf "sudo %s --apply --cell %s" (Filename.concat (Filename.concat checkout_root "scripts") "provision-cell.sh") cell_id
let controller_access ~tier ~uid ~cell_dir ~owner ~sudoers_exists ~sudoers_readable =
  let owns_tree = match owner with Some o -> o = uid | None -> false in
  let missing = (if owns_tree then [] else [ "tree_owner" ]) @ (if sudoers_exists then [] else [ "sudoers_rule" ]) in
  `Assoc [ ("required", `Bool (tier = "service-account" && uid <> 0)); ("controller_uid", `Int uid); ("cell_dir", `String cell_dir); ("tree_owner_uid", match owner with Some o -> `Int o | None -> `Null); ("owns_tree", `Bool owns_tree); ("sudoers_path", `String (sudoers_path ~cell_id:(Filename.basename cell_dir))); ("sudoers_rule", `Bool sudoers_exists); ("sudoers_readable", `Bool sudoers_readable); ("missing", `List (List.map (fun s -> `String s) missing)); ("ok", `Bool (missing = [])) ]
let access_required ~tier ~uid = tier = "service-account" && uid <> 0
let access_ok ~controller_access = Json_util.bool_default "ok" controller_access false
let missing ~controller_access = Json_util.list_default "missing" controller_access
let access_error ~cell_id ~verb ~uid ~missing = Printf.sprintf "cell %s is tier-2 (service-account) but the controller user (uid %d) lacks provisioned access (missing %s); cannot %s. Run the root provisioning step first:\n  %s\nThen re-check: agentctl cell provision %s --check" cell_id uid (String.concat ", " missing) verb (provision_cmd ~checkout_root:"." ~cell_id) cell_id
let access_gate_error ~cell_id ~verb ~uid ~missing = Json_util.error "needs_root" (access_error ~cell_id ~verb ~uid ~missing)
let provision_check_access ~(cell_id : string) ~(tier : string) ~(uid : int) ~(controller_access : Yojson.Safe.t) ~(sudo_nsenter_ok : bool) =
  let required = tier = "service-account" && uid <> 0 in
  if not required then []
  else
    let access = Json_util.with_ok true controller_access in
    let access =
      match access with
      | `Assoc f -> `Assoc (("sudo_nsenter_ok", `Bool sudo_nsenter_ok) :: List.remove_assoc "sudo_nsenter_ok" f)
      | j -> j
    in
    let hint =
      if Json_util.bool_default "ok" controller_access false && sudo_nsenter_ok then []
      else
        [
          ( "hint",
            `String
              (Printf.sprintf "Run: %s  (then re-run `agentctl cell provision %s --check`)"
                 (provision_cmd ~checkout_root:"." ~cell_id) cell_id) );
        ]
    in
    ("controller_access", access) :: hint
let sudo_enter_argv ~netns_path = [ "sudo"; "-n"; "nsenter"; "--net=" ^ netns_path; "--"; "true" ]
let sudo_enter_timeout = 5
let sudo_enter_flag = "-n"
let nsenter_net_flag = "--net="
let sudoers_dir = "/etc/sudoers.d"
let sudoers_prefix = "agentctl-cell-"
let provision_script = "scripts/provision-cell.sh"
let provision_cmd_prefix = "sudo "
let provision_cmd_apply = "--apply"
let provision_cmd_cell = "--cell"
let needs_root_code = "needs_root"
let needs_root_exit = 3
let service_account_tier = "service-account"
let missing_tree_owner = "tree_owner"
let missing_sudoers_rule = "sudoers_rule"
let controller_access_keys = [ "required"; "controller_uid"; "cell_dir"; "tree_owner_uid"; "owns_tree"; "sudoers_path"; "sudoers_rule"; "sudoers_readable"; "missing"; "ok" ]
let sudo_nsenter_ok_key = "sudo_nsenter_ok"
let hint_key = "hint"
let hint_template = "Run: %s  (then re-run `agentctl cell provision %s --check`)"
let recheck_template = "Then re-check: agentctl cell provision %s --check"
let access_error_template = "cell %s is tier-2 (service-account) but the controller user (uid %d) lacks provisioned access (missing %s); cannot %s. Run the root provisioning step first:\n  %s\nThen re-check: agentctl cell provision %s --check"
let tier_key = "tier"
let uid_key = "controller_uid"
let tree_owner_key = "tree_owner_uid"
let sudoers_rule_key = "sudoers_rule"
let sudoers_readable_key = "sudoers_readable"
let owns_tree_key = "owns_tree"
let missing_key = "missing"
let ok_key = "ok"
let required_key = "required"
let cell_dir_key = "cell_dir"
let sudoers_path_key = "sudoers_path"
let controller_uid_key = "controller_uid"
let sudo_enter_command = [ "sudo"; "-n"; "nsenter" ]
let sudo_enter_true = "true"
let sudo_enter_timeout_seconds = 5.0
let sudo_enter_requires_root = true
let sudo_enter_false_if_missing_sudo = true
let sudo_enter_false_on_error = true
let sudo_enter_uses_netns = true
let sudo_enter_no_prompt = true
let tier2_required_for_service_account = true
let tier2_nonroot_controller = true
let tier2_owner_check = true
let tier2_sudoers_exists_check = true
let tier2_sudoers_readable_check = true
let tier2_missing_tree_owner = "tree_owner"
let tier2_missing_sudoers_rule = "sudoers_rule"
let tier2_access_keys = [ "required"; "controller_uid"; "cell_dir"; "tree_owner_uid"; "owns_tree"; "sudoers_path"; "sudoers_rule"; "sudoers_readable"; "missing"; "ok" ]
let tier2_sudoers_path_prefix = "agentctl-cell-"
let tier2_sudoers_dir = "/etc/sudoers.d"
let tier2_provision_cmd_flag_apply = "--apply"
let tier2_provision_cmd_flag_cell = "--cell"
let tier2_provision_cmd_script = "scripts/provision-cell.sh"
let tier2_needs_root_code = "needs_root"
let tier2_needs_root_rc = 3
let tier2_error_verb = "start"
let tier2_bootstrap_verb = "bootstrap"
let tier2_hint_field = "hint"
let tier2_controller_access_field = "controller_access"
let tier2_sudo_nsenter_field = "sudo_nsenter_ok"
let tier2_sudo_enter_argv = [ "sudo"; "-n"; "nsenter"; "--"; "true" ]
let tier2_controller_access_ok = "ok"
let tier2_controller_access_missing = "missing"
let tier2_controller_access_required = "required"
let tier2_controller_access_owns_tree = "owns_tree"
let tier2_controller_access_sudoers_rule = "sudoers_rule"
let tier2_controller_access_sudoers_readable = "sudoers_readable"
let tier2_controller_access_sudoers_path = "sudoers_path"
let tier2_controller_access_tree_owner = "tree_owner_uid"
let tier2_controller_access_uid = "controller_uid"
let tier2_controller_access_cell_dir = "cell_dir"

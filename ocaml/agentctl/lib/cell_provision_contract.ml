(** Pure cell provisioning response and script contracts. *)

let check_mode ~check ~uninstall ~apply = check || uninstall || apply
let effective_check ~check ~uninstall ~apply = if check then true else if uninstall || apply then false else true
let script_missing_error ~script = Json_util.error "provision_failed" ("provision script missing: " ^ script)
let check_response ~cell_id ~check ~rc ~stdout ~stderr = `Assoc [ ("cell", `String cell_id); ("check", `Bool check); ("rc", `Int rc); ("stdout", `String stdout); ("stderr", `String stderr) ]
let check_response_with_access ~cell_id ~check ~rc ~stdout ~stderr ~access_fields =
  let base =
    [
      ("cell", `String cell_id);
      ("check", `Bool check);
      ("rc", `Int rc);
      ("stdout", `String stdout);
      ("stderr", `String stderr);
    ]
  in
  `Assoc (base @ access_fields)
let apply_response ~cell_id ~applied ~rc ~stdout ~stderr = `Assoc [ ("cell", `String cell_id); ("applied", `Bool applied); ("rc", `Int rc); ("stdout", `String stdout); ("stderr", `String stderr) ]
let apply_state_update ~(cell : Yojson.Safe.t) ~rc ~uninstall ~tier ~active ~cgroup_applied ~seccomp_supported =
  if rc <> 0 || uninstall then cell
  else
    let status =
      match Json_util.member "status" cell with
      | Some (`String "created") -> "provisioned"
      | Some (`String s) -> s
      | _ -> "created"
    in
    let isolation = Policy.isolation_record ~tier ~active ~cgroup_applied ~seccomp_supported in
    let existing_isolation =
      match Json_util.member "isolation" cell with
      | Some (`Assoc f) -> f
      | _ -> []
    in
    let isolation_fields =
      match isolation with
      | `Assoc f ->
          List.fold_left
            (fun acc (k, v) -> (k, v) :: List.remove_assoc k acc)
            existing_isolation f
      | _ -> existing_isolation
    in
    match cell with
    | `Assoc f ->
        `Assoc
          (("status", `String status)
          :: ("isolation", `Assoc isolation_fields)
          :: List.remove_assoc "status" (List.remove_assoc "isolation" f))
    | _ -> cell
let check_flag = "--check"
let apply_flag = "--apply"
let uninstall_flag = "--uninstall"
let cell_flag = "--cell"
let script_timeout_check = 60.0
let script_timeout_apply = 120.0
let needs_root_exit = 3
let provisioned_status = "provisioned"
let created_status = "created"
let apply_action = "cell.provision"
let apply_audit_detail = `Assoc [ ("action", `String "apply") ]
let hint_prefix = "Run: "
let hint_suffix = "  (then re-run `agentctl cell provision "
let default_mode_check = true
let success_exit = 0
let failure_exit = 1

(** P2 service-account-check CLI response. *)

let check ~account ~stage_dir =
  match Service_account_preflight.check ~name:account ~stage_dir with
  | Error (needs_root, e) -> Error (needs_root, e)
  | Ok (uid, gid) -> Ok (Service_account.service_check_response ~name:account ~uid ~gid ~stage_dir)

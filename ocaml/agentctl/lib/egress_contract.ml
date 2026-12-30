(** Pure service-account preflight and egress policy script contracts. *)

let account_name_valid name = String.trim name <> ""
let account_uid_valid ~uid ~gid = uid >= 100 && gid <> 0

let preflight_missing ~name ~account_exists ~manifest_exists ~missing_binaries =
  if not (account_name_valid name) then Error "agentctl: service account name is empty"
  else if not account_exists then Error (Printf.sprintf "NEEDS_ROOT: service account %S does not exist" name)
  else if missing_binaries <> [] then Error ("NEEDS_ROOT: missing service staging executable " ^ List.hd missing_binaries)
  else if not manifest_exists then Error "NEEDS_ROOT: service staging directory is not provisioned"
  else Ok ()

let egress_mode ~sandbox_policy ~session_network_mode =
  match sandbox_policy with
  | Some p -> (match Json_util.member "network" p with Some n -> Json_util.string_default "mode" n session_network_mode | None -> session_network_mode)
  | None -> session_network_mode

let egress_nft_script ~mode ~allow =
  let lines = [ "type filter hook output priority 0; policy drop"; "oif \"lo\" accept"; "ip daddr 127.0.0.0/8 accept"; "ip6 daddr ::1/128 accept" ] in
  let lines = lines @ (if mode = "egress" then List.map (fun a -> "ip daddr " ^ a ^ " accept") allow else []) in
  "table inet agentos_egress {\n  chain out {\n" ^ String.concat "\n" (List.map (fun l -> "    " ^ l) lines) ^ "\n  }\n}\n"

let egress_record ~applied ~mode ~returncode ~stderr = `Assoc [ ("applied", `Bool applied); ("mode", `String mode); ("returncode", `Int returncode); ("stderr", `String stderr) ]

let egress_apply_argv ~nsenter ~nft ~netns_pid = [ nsenter; Printf.sprintf "--net=/proc/%d/ns/net" netns_pid; nft; "-f"; "-" ]

let egress_result ~mode ~applied = if applied then Ok mode else Error "egress policy not applied"

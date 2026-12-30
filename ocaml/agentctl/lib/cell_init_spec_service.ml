(** `agentctl cell init-spec` — write the default cell.toml template. *)

let template = {|version = 1

[account]
tier = "same-uid"              # "same-uid" (P0) | "service-account" (P1, needs root)

[resources]
pids_max = 4096
memory_max = "8G"
cpu_max = "400000 100000"
max_depth = 1

[network]
policy = "loopback-only"       # "none" | "netns" | "loopback-only"
egress = []

[comms]
stack = "prosody+msgboard"

[xmpp]
mode = "per-cell"              # "per-cell" | "shared-vhost" (documented degrade)
shared_accounts_max = 50       # shared-vhost per-VirtualHost budget (accounts)
shared_bytes_max = 104857600   # shared-vhost per-VirtualHost budget (bytes)

[dsh]
profile = "cell"
root_agent_role = "cell-lead"
fleet_size_max = 8
tokens_per_hour = 2000000
concurrent_sessions = 4

[lifecycle]
ttl = "8h"
lease = "30m"
snapshot_retention = 3
on_ttl_expiry = "snapshot-destroy"   # "destroy" | "snapshot-destroy" | "stop"
|}

let init_spec ~out ~force =
  let out = match out with Some p when p <> "" -> p | _ -> "cell.toml" in
  if Sys.file_exists out && not force then Error (`Exists out)
  else
    let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_text ] 0o644 out in
    output_string oc template;
    close_out oc;
    Ok (`Assoc [ ("ok", `Bool true); ("spec", `String out) ])

external peer_uid_raw : Unix.file_descr -> int = "agentctl_peer_uid"
let peer_uid fd = try Some (peer_uid_raw fd) with _ -> None

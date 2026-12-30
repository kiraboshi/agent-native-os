(** Pure msgboard token-leak audit contracts. *)

let token_shape = Str.regexp "fbt_[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]\\.[A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-][A-Za-z0-9_-]"
let has_token text = try ignore (Str.search_forward token_shape text 0); true with Not_found -> false
let hit ~channel ~message_id = `Assoc [ ("channel", `String channel); ("message_id", `String message_id); ("match", `String "token-shaped string") ]
let file_hit ~file = `Assoc [ ("file", `String file); ("match", `String "token-shaped string") ]
let response ~cell_id ~leaks = `Assoc [ ("cell", `String cell_id); ("leaks", `List leaks); ("count", `Int (List.length leaks)) ]
let audit_detail ~leaks = `Assoc [ ("count", `Int (List.length leaks)); ("targets", `List (List.filteri (fun i _ -> i < 20) leaks)) ]
let scanned_channels = [ "general"; "tasks"; "alerts" ]
let message_limit = 200
let max_blob_bytes = 8 * 1024 * 1024
let leak_action = "comms.token_leak"
let rotate_on_leak = true
let audit_response ~cell_id ~leaks = response ~cell_id ~leaks

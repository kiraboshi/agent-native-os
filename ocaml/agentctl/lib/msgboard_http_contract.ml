(** Pure msgboard HTTP and message-listing contracts. *)

let channels_path = "/v1/channels"
let messages_path channel_id limit = Printf.sprintf "/v1/channels/%s/messages?limit=%d" channel_id limit
let invites_path = "/v1/invites"
let join_path = "/v1/join"
let channel_id_by_name ~channels ~name = match channels with `Assoc f -> (match List.assoc_opt "channels" f with Some (`List xs) -> List.find_map (fun c -> match Json_util.string_opt "name" c, Json_util.string_opt "id" c with Some n, Some i when n = name -> Some i | _ -> None) xs | _ -> None) | _ -> None
let messages_from_response ~data = match data with `Assoc f -> (match List.assoc_opt "messages" f with Some (`List xs) -> xs | _ -> []) | `List xs -> xs | _ -> []
let default_limit = 200
let channel_names = [ "general"; "tasks"; "alerts" ]
let channels_request = ("GET", channels_path)
let messages_request ~channel_id ~limit = ("GET", messages_path channel_id limit)
let invite_request ~body = ("POST", invites_path, body)
let join_request ~body = ("POST", join_path, body)
let auth_header ~token = ("Authorization", "Bearer " ^ token)
let request_timeout = 3.0
let channels_list_empty = `List []

(** Pure DSH web token, HTTP, and command response contracts. *)

let isolated_web_port = 3080 + 3080
let web_port ~isolated ~cell_ports = if isolated then isolated_web_port else Json_util.int_default "dsh_web" cell_ports 0
let token_path ~cell_dir = Filename.concat cell_dir "dsh-token"
let launch_token_re = Str.regexp "dsh web: http://[^ ]*[?]token=\\([^ \n]+\\)"
let latest_token ~texts =
  let re = Str.regexp "dsh web: http://[^ ]*[?]token=\\([^ \n]+\\)" in
  let best = ref None in
  List.iter (fun text ->
    let pos = ref 0 in
    (try while true do
       ignore (Str.search_forward re text !pos);
       best := Some (Str.matched_group 1 text);
       pos := Str.match_end ()
     done with Not_found -> ())) texts;
  !best
let http_headers headers = List.map (fun (k, v) -> (String.lowercase_ascii k, v)) headers
let connect_headers ~cookie = [ ("Cookie", cookie) ]
let rpc_headers ~cookie = [ ("Content-Type", "application/json"); ("Cookie", cookie) ]
let http_request_path ~method_ ~path = method_ ^ " " ^ path
let prompt_error message = Json_util.error "dsh_prompt_failed" message
let session_error message = Json_util.error "dsh_session_failed" message
let prompt_response ~cell_id ~accepted ~session_id ~request_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("accepted", `Bool accepted); ("session_id", `String session_id); ("request_id", `String request_id) ]
let session_response ~cell_id ~session_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("session_id", `String session_id) ]
let prompt_audit ~session_id ~request_id ~accepted = `Assoc [ ("session_id", `String session_id); ("request_id", `String request_id); ("accepted", `Bool accepted) ]
let session_audit ~session_id = `Assoc [ ("session_id", `String session_id) ]
let timeout_default = 10.0
let prompt_timeout_default = 30.0
let non_isolated_http_redirect_disabled = true

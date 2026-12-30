(** Pure cell exec command and response contracts. *)

let split_after_double_dash argv = let rec go acc = function [] -> None | "--" :: rest -> Some rest | x :: xs -> go (x :: acc) xs in go [] argv
let command_from_cli ~api_command ~exec_cmd ~argv = if api_command then exec_cmd else match split_after_double_dash argv with Some xs -> xs | None -> exec_cmd
let missing_error = Json_util.error "exec_missing" "cell exec needs a command after --"
let failed_error message = Json_util.error "exec_failed" ("exec failed: " ^ message)
let response ~rc ~stdout ~stderr = `Assoc [ ("ok", `Bool (rc = 0)); ("rc", `Int rc); ("stdout", `String stdout); ("stderr", `String stderr) ]
let audit_detail ~cmd ~rc = `Assoc [ ("cmd", `List (List.map (fun s -> `String s) cmd)); ("rc", `Int rc) ]
let exit_code rc = if rc = 0 then 0 else 1
let timeout = 120.0
let action = "cell.exec"
let command_separator = "--"
let stdout_capture = true
let stderr_capture = true

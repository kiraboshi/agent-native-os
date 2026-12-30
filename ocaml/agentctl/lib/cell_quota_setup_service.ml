(** P2 quota provider setup and key issuance. *)

let state_dir ~root ~cell_id = Quota_proxy_service.state_dir ~root ~cell_id
let key_file ~root ~cell_id = Filename.concat (state_dir ~root ~cell_id) "cell-key.json"

let run_llmproxy ~state ~args =
  match Quota_proxy_service.find_binary () with
  | None -> Error "llmproxy binary not found"
  | Some bin -> let rc, out, err = Cell_provision_service.run_command (Array.of_list (bin :: args @ [ "--state"; state ])) in if rc = 0 then Ok out else Error (if err <> "" then err else out)

let setup ~root ~cell_id ~cell =
  let state = state_dir ~root ~cell_id in
  let provider = "trymorse" in
  let provider_out = match Sys.getenv_opt "TRYMORSE_API_KEY" with
    | Some key when key <> "" ->
        let kp = Filename.concat state "provider.key" in
        let oc = open_out_gen [ Open_creat; Open_wronly; Open_text ] 0o600 kp in output_string oc key; close_out oc;
        (match run_llmproxy ~state ~args:[ "provider"; "add"; provider; "--base-url"; "https://inference.trymorse.ai/v1"; "--api-key-file"; kp; "--force" ] with Ok _ -> `Assoc [ ("provider_rc", `Int 0) ] | Error e -> `Assoc [ ("provider_error", `String e) ])
    | _ -> `Assoc [ ("provider_error", `String "no TRYMORSE_API_KEY credential on the controller") ]
  in
  let kf = key_file ~root ~cell_id in
  let key_out =
    if Sys.file_exists kf then `Assoc [ ("has_key", `Bool true) ]
    else
      match run_llmproxy ~state ~args:[ "key"; "issue"; "--principal"; "cell-" ^ cell_id; "--provider"; provider; "--max-tokens-per-hour"; string_of_int (Quota_proxy_service.quota_tokens ~cell) ] with
      | Error e -> `Assoc [ ("has_key", `Bool false); ("key_error", `String e) ]
      | Ok out ->
          let data = try Yojson.Safe.from_string out with _ -> `Assoc [] in
          let key = Json_util.string_default "key" data "" in
          if key <> "" then (
            State_store.rec_mkdir (Filename.dirname kf);
            let oc = open_out_gen [ Open_creat; Open_wronly; Open_text ] 0o600 kf in
            output_string oc key; close_out oc);
          `Assoc [ ("has_key", `Bool (key <> "")); ("key_id", match Json_util.member "id" data with Some v -> v | None -> `Null) ]
  in
  let base = [ ("state", `String state); ("tokens_per_hour", `Int (Quota_proxy_service.quota_tokens ~cell)) ] in
  let provider_fields = match provider_out with `Assoc f -> f | _ -> [] in
  let key_fields = match key_out with `Assoc f -> f | _ -> [] in
  `Assoc (base @ provider_fields @ key_fields)

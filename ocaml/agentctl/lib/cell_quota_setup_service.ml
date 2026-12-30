(** P2 quota provider setup and key issuance. *)

let state_dir ~root ~cell_id = Quota_proxy_service.state_dir ~root ~cell_id
let key_file ~root ~cell_id = Filename.concat (state_dir ~root ~cell_id) "cell-key.json"

let run_llmproxy_raw ~state ~args =
  match Quota_proxy_service.find_binary () with
  | None -> Error "llmproxy binary not found"
  | Some bin -> Ok (Cell_provision_service.run_command (Array.of_list (bin :: args @ [ "--state"; state ])))

let tail300 s = if String.length s <= 300 then s else String.sub s (String.length s - 300) 300

let setup ~root ~cell_id ~cell =
  let state = state_dir ~root ~cell_id in
  let provider = match Json_util.member "quota" cell with Some q -> Json_util.string_default "provider" q "trymorse" | None -> "trymorse" in
  let provider_out = match Sys.getenv_opt "TRYMORSE_API_KEY" with
    | Some key when key <> "" ->
        let kp = Filename.concat state "provider.key" in
        let run_add () = run_llmproxy_raw ~state ~args:[ "provider"; "add"; provider; "--base-url"; "https://inference.trymorse.ai/v1"; "--api-key-file"; kp; "--force" ] in
        (match run_add () with
         | Error e -> `Assoc [ ("provider_error", `String e) ]
         | Ok (rc1, out1, err1) ->
             let rc, out, err =
               if not (Sys.file_exists kp) then (
                 let oc = open_out_gen [ Open_creat; Open_wronly; Open_text ] 0o600 kp in output_string oc key; close_out oc;
                 match run_add () with Ok x -> x | Error e -> (1, "", e))
               else (rc1, out1, err1)
             in
             if rc = 0 then `Assoc [ ("provider_rc", `Int 0) ]
             else `Assoc [ ("provider_rc", `Int rc); ("provider_error", `String (tail300 (if err <> "" then err else out))) ])
    | _ -> `Assoc [ ("provider_error", `String (Quota_setup_contract.provider_error ~env:Quota_setup_contract.provider_api_key_env_default)) ]
  in
  let kf = key_file ~root ~cell_id in
  let existing_key = if Sys.file_exists kf then (match State_store.read_json kf with Ok j -> Json_util.string_opt "key" j | Error _ -> None) else None in
  let key_out =
    match existing_key with
    | Some _k -> `Assoc [ ("has_key", `Bool true); ("key_id", `Null) ]
    | None ->
      (match run_llmproxy_raw ~state ~args:[ "key"; "issue"; "--principal"; "cell-" ^ cell_id; "--provider"; provider; "--max-tokens-per-hour"; string_of_int (Quota_proxy_service.quota_tokens ~cell) ] with
      | Error e -> `Assoc [ ("has_key", `Bool false); ("key_error", `String e) ]
      | Ok (rc, out, err) ->
          if rc <> 0 then `Assoc [ ("has_key", `Bool false); ("key_error", `String (tail300 (if err <> "" then err else out))) ]
          else
            match Quota_gateway_contract.parse_cli_json out with
            | Error e -> `Assoc [ ("has_key", `Bool false); ("key_error", `String e) ]
            | Ok data ->
                let key = Json_util.string_default "key" data "" in
                if key <> "" then (
                  State_store.rec_mkdir (Filename.dirname kf);
                  State_store.atomic_write ~mode:0o600 kf (Quota_setup_contract.key_file_record ~id:(Json_util.string_opt "id" data) ~key:(Some key)));
                `Assoc [ ("has_key", `Bool (key <> "")); ("key_id", match Json_util.member "id" data with Some v -> v | None -> `Null) ])
  in
  let base = [ ("state", `String state); ("tokens_per_hour", `Int (Quota_proxy_service.quota_tokens ~cell)) ] in
  let provider_fields = match provider_out with `Assoc f -> f | _ -> [] in
  let key_fields = match key_out with `Assoc f -> f | _ -> [] in
  `Assoc (base @ provider_fields @ key_fields)


let setup_gateway ~root ~cell_id ~cell ~gateway =
  let key_path = Quota_proxy_contract.gateway_key_path ~cell_dir:(State_store.cell_dir root cell_id) in
  let state = Cell_quota_gateway_service.gateway_state () in
  let has_existing = Sys.file_exists key_path in
  let base = [ ("gateway", `String gateway); ("mode", `String "shared-gateway"); ("has_key", `Bool has_existing) ] in
  match state with
  | None -> `Assoc (base @ [ ("error", `String Quota_proxy_contract.gateway_key_error) ])
  | Some st ->
      if has_existing then `Assoc base
      else
        let provider = match Json_util.member "quota" cell with Some q -> Json_util.string_default "provider" q "trymorse" | None -> "trymorse" in
        let args = Quota_proxy_contract.gateway_key_issue_argv ~binary:(Option.value ~default:"llmproxy" (Quota_proxy_service.find_binary ())) ~state:st ~cell_id ~provider ~max_tokens:(Quota_proxy_service.quota_tokens ~cell) in
        let rc, out, err = Cell_provision_service.run_command (Array.of_list args) in
        if rc <> 0 then `Assoc (base @ [ ("key_error", `String (if err <> "" then err else out)) ])
        else
          let data = match Quota_gateway_contract.parse_cli_json out with Ok j -> j | Error _ -> `Assoc [] in
          let key = Json_util.string_default "key" data "" in
          if key <> "" then (
            State_store.rec_mkdir (Filename.dirname key_path);
            let oc = open_out_gen [ Open_creat; Open_wronly; Open_text ] 0o600 key_path in output_string oc key; close_out oc);
          `Assoc (base @ [ ("has_key", `Bool (key <> "")); ("key_id", match Json_util.member "id" data with Some v -> v | None -> `Null) ])

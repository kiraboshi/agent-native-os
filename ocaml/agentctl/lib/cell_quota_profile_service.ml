(** P2 quota profile rewriting. *)

let replace_field ~key ~value text =
  let lines = String.split_on_char '\n' text in
  let matched = ref false in
  let lines = List.map (fun line ->
      let trimmed = String.trim line in
      if String.starts_with ~prefix:(key ^ ":") trimmed then (matched := true; let indent = String.sub line 0 (String.length line - String.length (String.trim line)) in indent ^ key ^ ": " ^ value)
      else line) lines in
  (String.concat "\n" lines, !matched)

let rewrite ~cell_dir ~profile ~base_url ~proxy_key =
  let patch = Quota_proxy_contract.profile_patch_path ~cell_dir ~profile in
  match State_store.read_file patch with
  | None -> Error ("profile patch missing: " ^ patch)
  | Some text ->
      let text, _ = replace_field ~key:"baseURL" ~value:base_url text in
      let text, _ = replace_field ~key:"apiKeyEnv" ~value:Quota_proxy_contract.gateway_key_env text in
      let oc = open_out_bin patch in output_string oc text; close_out oc;
      (match proxy_key with
       | Some key when key <> "" ->
           let kf = Quota_proxy_contract.gateway_key_path ~cell_dir in
           let oc = open_out_gen [ Open_creat; Open_wronly; Open_text ] 0o600 kf in output_string oc key; close_out oc
       | _ -> ());
      Ok patch

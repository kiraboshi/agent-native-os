(** P2 unified cell quota show/reset/proxy CLI service. *)

let http_health_netns ~cell ~port =
  if port <= 0 then None
  else
    let script = Printf.sprintf "python3 -c 'import urllib.request,json; print(urllib.request.urlopen(\"http://127.0.0.1:%d/health\", timeout=3).read().decode())'" port in
    let argv = Session_isolation_service.wrap ~session_dir:(Session_isolation_service.default_session_dir cell) ~data:cell ~cmd:[ "/bin/sh"; "-c"; script ] in
    let rc, out, _ = Cell_provision_service.run_command (Array.of_list argv) in
    if rc <> 0 then None else (try Some (Yojson.Safe.from_string (String.trim out)) with _ -> None)

let http_health ~port =
  if port <= 0 then None
  else
    try
      let fd = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
      Unix.setsockopt_float fd Unix.SO_RCVTIMEO 3.0;
      Unix.connect fd (Unix.ADDR_INET (Unix.inet_addr_loopback, port));
      let req = Bytes.of_string (Printf.sprintf "GET /health HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n" |> fun s -> s) in
      ignore (Unix.write fd req 0 (Bytes.length req));
      let buf = Bytes.create 4096 in
      let n = Unix.read fd buf 0 4096 in
      Unix.close fd;
      let text = Bytes.sub_string buf 0 n in
      match String.index_opt text '{' with Some i -> Some (Yojson.Safe.from_string (String.sub text i (String.length text - i))) | None -> None
    with _ -> None

let show ~root ~cell_id ~cell =
  let state = Quota_proxy_service.show ~root ~cell_id ~cell in
  let port = Quota_proxy_service.quota_port ~cell in
  let isolated = Cell_isolation_service.active ~cell in
  let h = if isolated then http_health_netns ~cell ~port else http_health ~port in
  match h with
  | None -> state
  | Some h -> match state with `Assoc f -> `Assoc (("proxy_health", h) :: f) | _ -> state

let reset ~root ~cell_id = Quota_proxy_service.reset ~root ~cell_id

let gateway_url () = Cell_quota_gateway_service.gateway_url ()

let profile_name ~cell = match Json_util.member "dsh" cell with Some (`Assoc f) -> Json_util.string_default "profile" (`Assoc f) "default" | _ -> "default"

let rewrite_profile ~root ~cell_id ~cell =
  let cdir = State_store.cell_dir root cell_id in
  let port = Quota_proxy_service.quota_port ~cell in
  let gw = gateway_url () in
  let provider = match Json_util.member "quota" cell with Some q -> Json_util.string_default "provider" q "trymorse" | None -> "trymorse" in
  let base = if gw <> "" then gw ^ "/p/" ^ provider else Printf.sprintf "http://127.0.0.1:%d/v1" port in
  let proxy_key =
    if gw <> "" then (match State_store.read_file (Quota_proxy_contract.gateway_key_path ~cell_dir:cdir) with Some k when String.trim k <> "" -> Some (String.trim k) | _ -> None)
    else
      let kf = Cell_quota_setup_service.key_file ~root ~cell_id in
      match State_store.read_json kf with Ok j -> Json_util.string_opt "key" j | Error _ -> None
  in
  match Cell_quota_profile_service.rewrite ~cell_dir:cdir ~profile:(profile_name ~cell) ~base_url:base ~proxy_key with
  | Ok _ -> ()
  | Error e -> failwith e

let proxy ~root ~cell_id ~cell =
  let gw = gateway_url () in
  let cell =
    if gw <> "" then
      let updated, changed = Cell_quota_egress_service.ensure ~cell ~url:gw in
      if changed then State_store.write_cell root cell_id updated;
      updated
    else cell
  in
  if gw <> "" then
    let setup = Cell_quota_setup_service.setup_gateway ~root ~cell_id ~cell ~gateway:gw in
    let proxy = `Assoc [ ("started", `Bool false); ("skipped", `String "shared-gateway"); ("gateway", `String gw) ] in
    `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("setup", setup); ("proxy", proxy) ]
  else
  let setup = Cell_quota_setup_service.setup ~root ~cell_id ~cell in
  rewrite_profile ~root ~cell_id ~cell;
  let j = Quota_proxy_service.start ~root ~cell_id ~cell in
  let proxy = match j with `Assoc f -> `Assoc (List.remove_assoc "ok" (List.remove_assoc "cell" f)) | _ -> `Assoc [] in
  `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("setup", setup); ("proxy", proxy) ]

let stop ~root ~cell_id = Quota_proxy_service.stop ~root ~cell_id

let check b msg = if not b then failwith msg

let set_policy_none cell =
  match cell with
  | `Assoc f ->
      let network = match List.assoc_opt "network" f with Some (`Assoc n) -> n | _ -> [] in
      let network = ("policy", `String "none") :: List.remove_assoc "policy" network in
      `Assoc (("network", `Assoc network) :: List.remove_assoc "network" f)
  | _ -> cell


let with_root f =
  let d = Filename.temp_file "agentctl-quota-service-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try let x = f d in cleanup (); x with e -> cleanup (); raise e

let write_fake_llmproxy dir port =
  let p = Filename.concat dir "llmproxy" in
  let oc = open_out p in
  output_string oc (Printf.sprintf "#!/bin/sh\nexec python3 -m http.server %d\n" port);
  close_out oc;
  Unix.chmod p 0o755;
  p

let () =
  Unix.putenv "AGENTCTL_LLMPROXY_CONFIG" "/nonexistent/llmproxy-gateway.json";
  Unix.putenv "AGENTCTL_LLMPROXY_URL" "";
  ignore (Quota_proxy_service.port_open ~port:1);
  ignore (Quota_proxy_service.port_open_netns ~cell:(`Assoc []) ~port:1);
  ignore (Quota_proxy_contract.supervisor_missing ~port:9);
  ignore (Quota_proxy_service.stop ~root:"/tmp/no" ~cell_id:"c");
  with_root (fun root ->
      let port =
        let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
        Unix.setsockopt s Unix.SO_REUSEADDR true;
        Unix.bind s (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
        let p = match Unix.getsockname s with Unix.ADDR_INET (_, p) -> p | _ -> 19340 in
        Unix.close s;
        p
      in
      let bin = write_fake_llmproxy root port in
      let old = Sys.getenv_opt "PATH" in
      Unix.putenv "PATH" (Filename.dirname bin ^ ":" ^ (match old with Some p -> p | None -> "/usr/bin:/bin"));
      let spec = Spec.parse Spec.default_toml in
      match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
      | Error _ -> failwith "create"
      | Ok cell ->
          let cid = Json_util.string_default "id" cell "" in
          let ports = match Json_util.member "ports" cell with Some (`Assoc f) -> f | _ -> [] in
          let ports = List.map (fun (k, v) -> if k = "quota" then (k, `Int port) else (k, v)) ports in
          let quota = match Json_util.member "quota" cell with Some (`Assoc f) -> f | _ -> [] in
          let quota = List.map (fun (k, v) -> if k = "port" then (k, `Int port) else (k, v)) quota in
          let cell = set_policy_none cell in
          let cell = match cell with
            | `Assoc f -> `Assoc (("ports", `Assoc ports) :: ("quota", `Assoc quota) :: List.remove_assoc "ports" (List.remove_assoc "quota" f))
            | _ -> cell
          in
          State_store.write_cell root cid cell;
          let r = Quota_proxy_service.start ~root ~cell_id:cid ~cell in
          check (Json_util.bool_default "started" r false) "started";
          let stop = Quota_proxy_service.stop ~root ~cell_id:cid in
          check stop "stopped";
          let reset = Quota_proxy_service.reset ~root ~cell_id:cid in
          check (Json_util.bool_default "reset" reset false) "reset";
          (match old with Some p -> Unix.putenv "PATH" p | None -> ());
          print_endline "ok - quota proxy service")

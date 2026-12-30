(** P2 shared-vhost Prosody lifecycle. *)

let root_dir root = Filename.concat (Filename.concat root "runtime") "xmpp-shared"
let pidfile root = Filename.concat (root_dir root) "prosody.pid"

let cells root =
  let d = Filename.concat root "cells" in
  if not (Sys.file_exists d) then []
  else Sys.readdir d |> Array.to_list |> List.sort String.compare |> List.filter_map (fun id ->
    let p = Filename.concat (Filename.concat d id) "cell.json" in
    match State_store.read_json p with
    | Ok (`Assoc _ as c) -> (match Json_util.member "xmpp" c with Some x when Json_util.string_default "mode" x "" = "shared-vhost" -> Some (id, c) | _ -> None)
    | _ -> None)

let run ~root ~mode =
  let shared = root_dir root in
  State_store.rec_mkdir (Filename.concat shared "data");
  let cs = cells root in
  let cfg = Filename.concat shared "prosody.cfg.lua" in
  let vhost_cfgs = List.map (fun (id, c) -> Comms_register_service.render_shared_vhost ~root ~cell_id:id ~cell:c) cs in
  let includes = String.concat "\n" (List.map (fun p -> Printf.sprintf "Include %S\n" p) vhost_cfgs) in
  let cfg_text = Printf.sprintf "prosodyctl = true\n\nvirtualhosts = {}\n\n%s\n" includes in
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 cfg in output_string oc cfg_text; close_out oc;
  match mode with
  | "status" | "render" ->
      Json_util.with_ok true (`Assoc [ ("config", `String cfg); ("cells", `List (List.map (fun (id, _) -> `String id) cs)); ("count", `Int (List.length cs)) ])
  | "check" ->
      let missing = ref [] in
      if Comms_service.find_binary "prosody" = None then missing := "prosody binary not found on PATH" :: !missing;
      let probe = Filename.concat (Filename.concat shared "data") ".write-test" in
      (try let f = open_out probe in output_string f "ok"; close_out f; Unix.unlink probe with _ -> missing := "shared data dir not writable" :: !missing);
      let ok = !missing = [] in
      Json_util.with_ok ok (`Assoc [ ("prosody", `String (Option.value ~default:"" (Comms_service.find_binary "prosody"))); ("config", `String cfg); ("shared_dir", `String shared); ("cells", `List (List.map (fun (id, _) -> `String id) cs)); ("missing", `List (List.map (fun s -> `String s) !missing)) ])
  | "start" ->
      let pf = pidfile root in
      (match State_store.read_file pf with
      | Some s -> (try if Host_executor.pid_alive (int_of_string (String.trim s)) then () else raise Exit with _ -> ())
      | None -> ());
      let bin = Option.value ~default:"prosody" (Comms_service.find_binary "prosody") in
      let pid = Host_executor.spawn_detached ~argv:[ bin; "--config"; cfg; "-F" ] ~log_path:(Filename.concat shared "prosody.out.log") ~pidfile:pf in
      Json_util.with_ok true (`Assoc [ ("pid", `Int pid); ("config", `String cfg) ])
  | "stop" ->
      ignore (Host_executor.stop_pidfile (pidfile root));
      Json_util.with_ok true (`Assoc [ ("stopped", `Bool true) ])
  | _ -> Json_util.error "usage" "shared-vhost: status|render|check|start|stop"

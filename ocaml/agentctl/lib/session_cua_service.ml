(** P2 CUA runtime startup and invocation helpers. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let cua_socket sid = Printf.sprintf "/tmp/agentctl-%s.sock" sid
let cua_browser_socket sid = Printf.sprintf "/tmp/agentctl-%s-browser.sock" sid
let cua_pidfile runtime sid = Filename.concat (Filename.concat (State_store.session_dir runtime sid) "logs") "cua.pid"

let write_manifest path j =
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o644 path in
  output_string oc (Yojson.Safe.to_string j);
  close_out oc

let run ~root ~sid =
  let runtime = Filename.concat root "runtime" in
  match State_store.read_session runtime sid with
  | Error e -> Json_util.error "no_such_session" e
  | Ok (_, data) ->
      let cua = Option.value ~default:"cua-driver" (find_binary "cua-driver") in
      let socket = cua_socket sid in
      let env = Session_start_service.base_env runtime sid data in
      let pidfile = cua_pidfile runtime sid in
      let log = Filename.concat (Filename.concat (State_store.session_dir runtime sid) "logs") "cua.log" in
      let chrome_pid = match Json_util.member "pids" data with Some (`Assoc xs) -> (match List.assoc_opt "chrome" xs with Some (`Int p) -> p | _ -> 0) | _ -> 0 in
      let http_port = Json_util.int_default "http_port" data 18765 in
      let display = Json_util.int_default "display" data 98 in
      let window_id = match X11_window_service.run ~display ~pid:chrome_pid ~timeout:2.0 with Some w -> w | None -> 0 in
      let _ = Session_cua_manifest.write_for_session ~session_dir:(State_store.session_dir runtime sid) ~origin:(Printf.sprintf "http://127.0.0.1:%d" http_port) ~pid:chrome_pid ~window_id in
      let pid = Host_executor.spawn_detached_env ~argv:[ cua; "serve"; "--socket"; socket; "--pid-file"; pidfile ] ~env ~log_path:log ~pidfile in
      let data = Session_start_service.update_pid runtime sid data "cua" pid in
      State_store.write_session runtime sid data;
      ignore (Audit_store.append_cell root sid ~action:"cua_started" ~detail:(`Assoc [ ("pid", `Int pid); ("socket", `String socket) ]));
      Json_util.with_ok true (`Assoc [ ("pid", `Int pid); ("socket", `String socket); ("status", `String "started") ])

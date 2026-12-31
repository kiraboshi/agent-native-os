(** Filesystem adapters for host, session, and cell state.

The module deliberately uses only Unix file operations and Yojson. Process
lifecycle and privilege changes remain outside this layer.
*)

let rec_mkdir path =
  let rec go p =
    if p = "" || p = "/" || Sys.file_exists p then ()
    else (go (Filename.dirname p); Unix.mkdir p 0o755)
  in
  go path

let read_file path =
  try
    let ic = open_in_bin path in
    let text = In_channel.input_all ic in
    close_in ic;
    Some text
  with Sys_error _ -> None

let read_json path =
  match read_file path with
  | None -> Error ("state file does not exist: " ^ path)
  | Some text -> (
      match Yojson.Safe.from_string text with
      | j -> Ok j
      | exception Yojson.Json_error e -> Error e)

let atomic_write ?(mode = 0o600) path (j : Yojson.Safe.t) =
  let tmp = Printf.sprintf "%s.%d.tmp" path (Unix.getpid ()) in
  let text = Yojson.Safe.pretty_to_string j ^ "\n" in
  let rec attempt n =
    rec_mkdir (Filename.dirname path);
    try
      let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] mode tmp in
      output_string oc text;
      close_out oc;
      Unix.chmod tmp mode;
      Unix.rename tmp path
    with Sys_error _ when n > 0 -> attempt (n - 1)
  in
  attempt 3

let session_dir runtime sid = Filename.concat (Filename.concat runtime "sessions") sid
let session_state_path runtime sid = Filename.concat (session_dir runtime sid) "state.json"
let session_audit_path runtime sid = Filename.concat (session_dir runtime sid) "audit.jsonl"

let host_dir root host_id = Filename.concat (Filename.concat root "hosts") host_id
let host_state_path root host_id = Filename.concat (host_dir root host_id) "state.json"
let cell_dir root cell_id = Filename.concat (Filename.concat root "cells") cell_id
let cell_state_path root cell_id = Filename.concat (cell_dir root cell_id) "cell.json"
let cell_audit_path root cell_id = Filename.concat (Filename.concat (cell_dir root cell_id) "audit") "cell.jsonl"

let read_session runtime sid =
  match read_json (session_state_path runtime sid) with
  | Ok j -> Ok (sid, j)
  | Error e -> Error e

let read_host root host_id =
  match read_json (host_state_path root host_id) with
  | Ok j -> Ok j
  | Error e -> Error e

let read_cell root cell_id =
  match read_json (cell_state_path root cell_id) with
  | Ok j -> Ok j
  | Error e -> Error e

let write_session runtime sid data = atomic_write ~mode:0o600 (session_state_path runtime sid) data
let write_host root host_id data = atomic_write ~mode:0o640 (host_state_path root host_id) data
let write_cell root cell_id data = atomic_write ~mode:0o640 (cell_state_path root cell_id) data

let session_paths runtime sid =
  let dir = session_dir runtime sid in
  [
    ("home", Filename.concat dir "home");
    ("xauthority", Filename.concat (Filename.concat dir "home") ".Xauthority");
    ("cua_socket", "/tmp/agentctl-" ^ sid ^ ".sock");
    ("cua_browser_socket", "/tmp/agentctl-" ^ sid ^ "-browser.sock");
    ("tmp_dir", "/tmp/agentctl-" ^ sid ^ "-tmp");
    ("dbus_socket", "/tmp/agentctl-" ^ sid ^ "-dbus.sock");
    ("logs", Filename.concat dir "logs");
    ("state", session_state_path runtime sid);
    ("audit", session_audit_path runtime sid);
  ]

let find_session runtime ?sid () =
  match sid with
  | Some sid -> (
      match read_session runtime sid with
      | Ok x -> Ok x
      | Error e -> Error (Printf.sprintf "agentctl: no such session: %s (%s)" sid e))
  | None ->
      let base = Filename.concat runtime "sessions" in
      let entries = if Sys.file_exists base then Sys.readdir base |> Array.to_list else [] in
      let sessions =
        List.filter_map
          (fun name ->
            match read_session runtime name with Ok x -> Some x | Error _ -> None)
          entries
      in
      match List.rev sessions with
      | (_, j) :: _ -> Ok (Json_util.string_default "id" j "", j)
      | [] -> Error "agentctl: no session exists; run `agentctl create` first"

let all_sessions runtime =
  let base = Filename.concat runtime "sessions" in
  let entries = if Sys.file_exists base then Sys.readdir base |> Array.to_list |> List.sort String.compare else [] in
  List.filter_map (fun name -> match read_session runtime name with Ok x -> Some x | Error _ -> None) entries

let host_record ~host_id ~root ~created_at ~service_account ~display_base ~port_base ~network_policy ~stage_dir : Yojson.Safe.t =
  `Assoc
    [
      ("id", `String host_id);
      ("created_at", `String created_at);
      ("root", `String root);
      ("runtime", `String (Paths.runtime_of_root root));
      ("service_account", match service_account with Some s -> `String s | None -> `Null);
      ("display_base", `Int display_base);
      ("port_base", `Int port_base);
      ("network_policy", `String network_policy);
      ("stage_dir", `String stage_dir);
    ]

let valid_host_id id =
  String.length id > 0 && String.length id <= 24
  && String.for_all (fun c -> (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '-' || c = '_') id

let archive_path runtime name = Filename.concat (Filename.concat runtime "audit") ("archive/" ^ name)

let copy_file src dst =
  rec_mkdir (Filename.dirname dst);
  let ic = open_in_bin src in
  let text = In_channel.input_all ic in
  close_in ic;
  let oc = open_out_bin dst in
  output_string oc text;
  close_out oc

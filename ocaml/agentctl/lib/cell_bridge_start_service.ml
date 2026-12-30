(** P2 cell bridge start service: spawn a detached bridge process. *)

let run ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Error e
  | Ok _cell ->
      let cdir = State_store.cell_dir root cell_id in
      let key_path = Cell_bridge_service.key_path ~root ~cell_id in
      State_store.rec_mkdir (Filename.dirname key_path);
      if not (Sys.file_exists key_path) then (
        let oc = open_out_gen [ Open_creat; Open_wronly; Open_text ] 0o600 key_path in
        output_string oc (Digest.to_hex (Digest.string (cell_id ^ string_of_float (Unix.gettimeofday ())))); close_out oc);
      let socket = Cell_bridge_service.socket_path root in
      State_store.rec_mkdir (Filename.dirname socket);
      let key = Option.value ~default:"" (State_store.read_file key_path) in
      let key = String.trim key in
      let pid = Unix.fork () in
      if pid = 0 then (
        let rc = Sys.command (Printf.sprintf "exec agentctl cell bridge listen --bridge-socket %s --bridge-key %s --cell %s" (Filename.quote socket) (Filename.quote key) (Filename.quote cell_id)) in
        exit rc);
      State_store.rec_mkdir (Filename.concat cdir "run");
      let pid_path = Filename.concat (Filename.concat cdir "run") "bridge.pid" in
      let oc = open_out pid_path in output_string oc (string_of_int pid); close_out oc;
      Ok (`Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("pid", `Int pid); ("socket", `String socket) ])

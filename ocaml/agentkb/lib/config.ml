(** One configuration point for the database (owner ruling 6: one database for
    now, easy to change). The service never assumes more than these values. *)

type t = {
  database_url : string;
  schema : string;
  state_dir : string;
  bind : string;             (* Unix socket path; "tcp:127.0.0.1:PORT" optional *)
  read_pool : int;
  index_pool : int;
  db_volume : string;        (* filesystem path used for disk headroom *)
  sweep_seconds : float;
  poll_seconds : float;
  free_bytes : string -> int64;  (* free bytes on the filesystem holding a path *)
}

let default_schema = "agentos_knowledge"

(** Free bytes on the filesystem holding [path] (walks up to an existing
    ancestor). OCaml 5.4's Unix has no statfs, so this asks [df -Pk] once. *)
let free_bytes_of_path (path : string) : int64 =
  let rec existing p =
    if Sys.file_exists p then p
    else
      let parent = Filename.dirname p in
      if parent = p then "/" else existing parent
  in
  try
    let ic = Unix.open_process_in (Printf.sprintf "df -Pk %s" (Filename.quote (existing path))) in
    let _header = input_line ic in
    let line = input_line ic in
    ignore (Unix.close_process_in ic);
    let fields = List.filter (( <> ) "") (String.split_on_char ' ' line) in
    (match List.rev fields with
    | avail :: _ -> Int64.mul (Int64.of_string (String.trim avail)) 1024L
    | [] -> 0L)
  with _ -> 0L

let default () =
  {
    database_url = "postgresql:///agentkb";
    schema = default_schema;
    state_dir = "/var/lib/agent-native-os/knowledge";
    bind = "/run/agent-native-os/knowledge/knowledge.sock";
    read_pool = 4;
    index_pool = 2;
    db_volume = "/var/lib/agent-native-os";
    sweep_seconds = 600.;
    poll_seconds = 15.;
    free_bytes = free_bytes_of_path;
  }

let getenv_opt k = try Some (Sys.getenv k) with Not_found -> None

let of_env () =
  let d = default () in
  let int_env k d =
    match getenv_opt k with Some s -> (try int_of_string s with _ -> d) | None -> d
  in
  let float_env k d =
    match getenv_opt k with Some s -> (try float_of_string s with _ -> d) | None -> d
  in
  {
    database_url = Option.value (getenv_opt "AGENTKB_DATABASE_URL") ~default:d.database_url;
    schema = Option.value (getenv_opt "AGENTKB_SCHEMA") ~default:d.schema;
    state_dir = Option.value (getenv_opt "AGENTKB_STATE_DIR") ~default:d.state_dir;
    bind = Option.value (getenv_opt "AGENTKB_BIND") ~default:d.bind;
    read_pool = int_env "AGENTKB_READ_POOL" d.read_pool;
    index_pool = int_env "AGENTKB_INDEX_POOL" d.index_pool;
    db_volume = Option.value (getenv_opt "AGENTKB_DB_VOLUME") ~default:d.db_volume;
    sweep_seconds = float_env "AGENTKB_SWEEP_SECONDS" d.sweep_seconds;
    poll_seconds = float_env "AGENTKB_POLL_SECONDS" d.poll_seconds;
    free_bytes = d.free_bytes;
  }

let default () =
  {
    database_url = "postgresql:///agentkb";
    schema = default_schema;
    state_dir = "/var/lib/agent-native-os/knowledge";
    bind = "/run/agent-native-os/knowledge/knowledge.sock";
    read_pool = 4;
    index_pool = 2;
    db_volume = "/var/lib/agent-native-os";
    sweep_seconds = 600.;
    poll_seconds = 15.;
    free_bytes = free_bytes_of_path;
  }

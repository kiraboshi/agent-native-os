(** Pure cell probe request/result contracts. *)

let probe_id ~pid ~suffix = Printf.sprintf "p-%d-%s" pid suffix
let probe_dir ~cell_dir ~id = Filename.concat (Filename.concat (Filename.concat cell_dir "run") "probes") id
let cmd_path ~dir = Filename.concat dir "cmd"
let out_path ~dir = Filename.concat dir "out"
let rc_path ~dir = Filename.concat dir "rc"

let port_probe_script ~host ~port ~timeout =
  Printf.sprintf "import socket\ntry:\n socket.create_connection((%S,%d),%f); print('open')\nexcept OSError: print('closed')" host port timeout

let port_probe_open stdout = String.contains stdout 'o' && (try ignore (Str.search_forward (Str.regexp_string "open") stdout 0); true with Not_found -> false)

let probe_result ~stdout ~rc = (stdout, rc)
let probe_timeout_rc = 124
let probe_cleanup_required = true

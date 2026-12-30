(** Pure session spawn log and cgroup attach contracts. *)

let log_parent_created = true
let spawn_stdio = [ ("stdout", "log"); ("stderr", "log"); ("stdin", "devnull") ]
let spawn_new_session = true
let bwrap_wrapper_name = "bwrap"
let wrapper_child_timeout = 3.0
let cgroup_attach ~pid = string_of_int pid
let cgroup_attach_warning ~pid ~cgroup ~error = Printf.sprintf "warning: could not add pid %d to cgroup %s: %s" pid cgroup error
let wrapper_child_pid ~parent ~child = match child with Some p -> p | None -> parent
let should_attach_cgroup = function Some _ -> true | None -> false
let log_append_mode = true
let spawn_cwd ~root = root

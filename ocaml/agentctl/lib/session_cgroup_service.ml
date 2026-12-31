(** P2 session cgroup v2 setup and pid placement (Python ensure_cgroup parity). *)

let read_file p = try let ic = open_in p in let s = In_channel.input_all ic in close_in ic; s with _ -> ""

let write_file p s =
  let oc = open_out p in
  output_string oc s;
  close_out oc

let split_ws s = String.split_on_char ' ' (String.trim s) |> List.filter (fun x -> x <> "")
let split_ws_any s =
  String.to_seq s |> Seq.map (fun c -> if c = '\n' || c = '\t' || c = '\r' then ' ' else c) |> String.of_seq |> split_ws

let self_cgroup_dir () =
  try
    let t = read_file "/proc/self/cgroup" in
    let lines = String.split_on_char '\n' t in
    let line = List.find (fun l -> String.length l >= 3 && String.sub l 0 3 = "0::") lines in
    let rel = String.sub line 3 (String.length line - 3) in
    let rel = String.trim rel in
    let rel = if String.length rel > 0 && rel.[0] = '/' then String.sub rel 1 (String.length rel - 1) else rel in
    Some (Filename.concat "/sys/fs/cgroup" rel)
  with _ -> None

let env_default name default = match Sys.getenv_opt name with Some v when v <> "" -> v | _ -> default

let set_cgroup data rec_ =
  match data with `Assoc f -> `Assoc (("cgroup", rec_) :: List.remove_assoc "cgroup" f) | _ -> data

let ensure ~root ~sid ~data =
  let existing =
    match Json_util.member "cgroup" data with
    | Some (`Assoc f) -> (match List.assoc_opt "enabled" f, List.assoc_opt "path" f with Some (`Bool true), Some (`String p) -> Some p | _ -> None)
    | _ -> None
  in
  match existing with
  | Some p when Sys.file_exists p && Sys.is_directory p -> (match Json_util.member "cgroup" data with Some c -> (data, c) | None -> (data, `Assoc []))
  | _ ->
      (match self_cgroup_dir () with
      | None ->
          let rec_ = `Assoc [ ("enabled", `Bool false); ("reason", `String "cannot read /proc/self/cgroup") ] in
          let data = set_cgroup data rec_ in
          ignore (Audit_store.append_session_detail root sid ~event:"cgroup_unavailable" (`Assoc [ ("reason", `String "cannot read /proc/self/cgroup") ]));
          (data, rec_)
      | Some cur ->
          let pol = match Json_util.member "sandbox_policy" data with Some p -> p | None -> `Assoc [] in
          let res = match Json_util.member "resources" pol with Some r -> r | None -> `Assoc [] in
          let cpus = Json_util.int_default "cpus" res 2 in
          let pids = Json_util.int_default "pids" res 1024 in
          let mem = Json_util.int_default "memory_mb" res 4096 in
          let quota = cpus * 100000 in
          let defaults =
            [
              ("pids.max", env_default "AGENTCTL_CGROUP_PIDS_MAX" (string_of_int pids));
              ("memory.max", env_default "AGENTCTL_CGROUP_MEMORY_MAX" (Printf.sprintf "%dM" mem));
              ("cpu.max", env_default "AGENTCTL_CGROUP_CPU_MAX" (Printf.sprintf "%d 100000" quota));
            ]
          in
          let root_dir = "/sys/fs/cgroup" in
          let parent = ref (Filename.dirname cur) in
          let tried = ref [] in
          let rec attempt () =
            let child = Filename.concat !parent ("agentctl-" ^ sid) in
            try
              (try Unix.mkdir child 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
              (* expose controllers *)
              (try
                 let cur_ctrl = read_file (Filename.concat !parent "cgroup.subtree_control") in
                 let current = split_ws cur_ctrl in
                 let needed = List.filter (fun c -> not (List.mem c current)) [ "cpu"; "memory"; "pids" ] in
                 if needed <> [] then write_file (Filename.concat !parent "cgroup.subtree_control") (String.concat " " (List.map (fun c -> "+" ^ c) needed))
               with _ -> ());
              let controllers = split_ws_any (read_file (Filename.concat child "cgroup.controllers")) in
              let limits =
                List.map
                  (fun (fname, value) ->
                    let controller = match String.index_opt fname '.' with Some i -> String.sub fname 0 i | None -> fname in
                    if not (List.mem controller controllers) then
                      (fname, `Assoc [ ("value", `String value); ("applied", `Bool false); ("error", `String "controller not delegated") ])
                    else
                      try
                        write_file (Filename.concat child fname) value;
                        (fname, `Assoc [ ("value", `String value); ("applied", `Bool true) ])
                      with e -> (fname, `Assoc [ ("value", `String value); ("applied", `Bool false); ("error", `String (Printexc.to_string e)) ]))
                  defaults
              in
              let rec_ = `Assoc [ ("enabled", `Bool true); ("path", `String child); ("parent", `String !parent); ("controllers", `List (List.map (fun s -> `String s) controllers)); ("limits", `Assoc limits) ] in
              let data = set_cgroup data rec_ in
              ignore (Audit_store.append_session_detail root sid ~event:"cgroup_created" (`Assoc [ ("path", `String child); ("parent", `String !parent); ("controllers", `List (List.map (fun s -> `String s) controllers)); ("limits", `Assoc limits) ]));
              (data, rec_)
            with e ->
              tried := Printf.sprintf "%s: %s" !parent (Printexc.to_string e) :: !tried;
              if !parent = root_dir then (
                let rec_ = `Assoc [ ("enabled", `Bool false); ("reason", `String "no writable delegated cgroup ancestor"); ("tried", `List (List.map (fun s -> `String s) !tried)) ] in
                let data = set_cgroup data rec_ in
                ignore (Audit_store.append_session_detail root sid ~event:"cgroup_unavailable" (`Assoc [ ("reason", `String "no writable delegated cgroup ancestor"); ("tried", `List (List.map (fun s -> `String s) !tried)) ]));
                (data, rec_))
              else (parent := Filename.dirname !parent; attempt ())
          in
          attempt ())

let add_pid ~data pid =
  match Json_util.member "cgroup" data with
  | Some (`Assoc f) -> (match List.assoc_opt "enabled" f, List.assoc_opt "path" f with Some (`Bool true), Some (`String p) when Sys.file_exists p -> (try let oc = open_out_gen [ Open_creat; Open_wronly; Open_append ] 0o600 (Filename.concat p "cgroup.procs") in output_string oc (string_of_int pid ^ "\n"); close_out oc; true with _ -> false) | _ -> false)
  | _ -> false

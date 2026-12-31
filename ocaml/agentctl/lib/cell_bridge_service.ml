(** P2 cell bridge status, paths and envelope verification. *)

let runtime root = Paths.runtime_of_root root
let socket_path root = Filename.concat (Filename.concat (runtime root) "controller") "bridge.sock"
let health_path root = Filename.concat (Filename.concat (runtime root) "controller") "bridge-health.json"

let status ~root =
  let path = health_path root in
  if not (Sys.file_exists path) then `Assoc [ ("cells", `Assoc []); ("note", `String "no bridge listener data") ]
  else
    let data = match State_store.read_json path with Ok j -> j | Error _ -> `Assoc [ ("cells", `Assoc []) ] in
    let now = Unix.gettimeofday () in
    let gt = match Json_util.member "gap_timeout" data with Some (`Float f) -> f | Some (`Int i) -> float_of_int i | Some (`String s) -> (try float_of_string s with _ -> 0.0) | _ -> 0.0 in
    match data with
    | `Assoc f ->
        `Assoc
          (List.map
             (fun (k, v) ->
               if k = "cells" then
                 match v with
                 | `Assoc cells ->
                     ( k,
                       `Assoc
                         (List.map
                            (fun (cid, recv) ->
                              match recv with
                              | `Assoc rf ->
                                  let last_hb = match List.assoc_opt "last_heartbeat" rf with Some (`Float f) -> f | Some (`Int i) -> float_of_int i | _ -> 0.0 in
                                  let age = max 0.0 (now -. last_hb) in
                                  let age = Float.round (age *. 1000.0) /. 1000.0 in
                                  let gap = gt <> 0.0 && age > gt in
                                  (cid, `Assoc (rf @ [ ("age_seconds", `Float age); ("gap", `Bool gap) ]))
                              | _ -> (cid, recv))
                            cells) )
                 | _ -> (k, v)
               else (k, v))
             f)
    | _ -> data

let key_path ~root ~cell_id = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "comms") "bridge.key"

let envelope_mac ~key ~body = Digestif.SHA256.(to_hex (digest_string (key ^ body)))

let constant_time_equal a b =
  if String.length a <> String.length b then false
  else
    let diff = ref 0 in
    String.iteri (fun i c -> diff := !diff lor (Char.code c lxor Char.code b.[i])) a;
    !diff = 0

let verify_envelope ~key ~body ~mac =
  let expected = envelope_mac ~key ~body in
  constant_time_equal expected mac

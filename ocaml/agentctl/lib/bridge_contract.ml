(** Pure bridge health and status contracts. *)

let health_path runtime = Filename.concat (Filename.concat runtime "cells") "bridge-health.json"
let socket_path runtime = Filename.concat (Filename.concat runtime "cells") "bridge.sock"
let key_path ~cell_dir = Filename.concat (Filename.concat cell_dir "comms") "bridge.key"
let health_update ~now ~gap_timeout ~last_hb =
  let cells =
    List.map
      (fun (cid, t) ->
        let age = Json_util.round3 (max 0.0 (now -. t)) in
        ( cid,
          `Assoc
            [
              ("last_heartbeat", `Float t);
              ("age_seconds", `Float age);
              ("gap", `Bool (gap_timeout > 0.0 && age > gap_timeout));
            ] ))
      last_hb
  in
  `Assoc [ ("updated_at", `Float now); ("gap_timeout", `Float gap_timeout); ("cells", `Assoc cells) ]
let status_response ~data ~now ~gap_timeout =
  let cells =
    match Json_util.member "cells" data with
    | Some (`Assoc xs) ->
        List.map
          (fun (cid, record) ->
            let t =
              match Json_util.member "last_heartbeat" record with
              | Some (`Float x) -> x
              | Some (`Int x) -> float_of_int x
              | _ -> 0.0
            in
            let age = Json_util.round3 (max 0.0 (now -. t)) in
            ( cid,
              `Assoc
                (("age_seconds", `Float age)
                :: ("gap", `Bool (gap_timeout > 0.0 && age > gap_timeout))
                :: (match record with `Assoc f -> List.remove_assoc "age_seconds" (List.remove_assoc "gap" f) | _ -> [])) ))
          xs
    | _ -> []
  in
  match data with
  | `Assoc fields ->
      `Assoc
        (("cells", `Assoc cells)
        :: List.remove_assoc "cells"
             (match List.assoc_opt "gap_timeout" fields with
             | Some _ -> fields
             | None -> ("gap_timeout", `Float gap_timeout) :: fields))
  | _ -> `Assoc [ ("cells", `Assoc cells); ("gap_timeout", `Float gap_timeout) ]
let no_data_response = `Assoc [ ("cells", `Assoc []); ("note", `String "no bridge listener data") ]
let write_health ~runtime ~now ~gap_timeout ~last_hb =
  let path = health_path runtime in
  let payload = health_update ~now ~gap_timeout ~last_hb in
  State_store.rec_mkdir (Filename.dirname path);
  let tmp = path ^ ".tmp" in
  let text = Yojson.Safe.pretty_to_string payload ^ "\n" in
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 tmp in
  output_string oc text;
  close_out oc;
  Unix.rename tmp path;
  payload

let status_from_file ~runtime ~now =
  let path = health_path runtime in
  if not (Sys.file_exists path) then no_data_response
  else
    let data =
      match State_store.read_json path with
      | Ok j -> j
      | Error _ -> `Assoc [ ("cells", `Assoc []) ]
    in
    let gap_timeout =
      match Json_util.member "gap_timeout" data with
      | Some (`Float x) -> x
      | Some (`Int x) -> float_of_int x
      | _ -> 0.0
    in
    status_response ~data ~now ~gap_timeout

let listen_response ~received = `Assoc [ ("ok", `Bool true); ("received", `Int received) ]
let heartbeat_kind = "bridge.heartbeat"
let report_action = "cell.report"
let report_gap_action = "cell.report_gap"
let report_bad_sig_action = "cell.report_bad_sig"
let max_datagram_bytes = 1048576
let recv_timeout = 1.0
let gap_timeout_default = 0.0
let bridge_subcommands = [ "status"; "listen"; "drain"; "start"; "stop" ]
let default_subcommand = "listen"
let key_size = 32
let key_mode = 0o600
let health_file_name = "bridge-health.json"
let socket_file_name = "bridge.sock"
let key_file_name = "bridge.key"
let report_kind = "bridge.report"
let heartbeat_action = "bridge.heartbeat"

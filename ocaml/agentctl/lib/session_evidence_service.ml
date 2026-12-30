(** P2 top-level session evidence collection. *)

let copy_file src dst =
  let ic = open_in_bin src in
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 dst in
  let buf = Bytes.create 65536 in
  let rec loop () = match input ic buf 0 65536 with 0 -> () | n -> output oc buf 0 n; loop () in
  loop (); close_in ic; close_out oc

let latest_demo_report runtime sid =
  let ev = Filename.concat runtime "evidence" in
  if not (Sys.file_exists ev && Sys.is_directory ev) then None
  else
    let prefix = Printf.sprintf "demo-%s-" sid in
    let cands =
      Sys.readdir ev |> Array.to_list
      |> List.filter (fun n -> String.length n >= String.length prefix && String.sub n 0 (String.length prefix) = prefix)
      |> List.map (fun n -> Filename.concat (Filename.concat (Filename.concat ev n) "") "report.json")
      |> List.filter Sys.file_exists
    in
    match List.sort (fun a b -> compare (Unix.stat a).st_mtime (Unix.stat b).st_mtime) cands with
    | [] -> None
    | xs -> Some (List.hd (List.rev xs))

let run ~root ~sid ~out_opt =
  let runtime = Filename.concat root "runtime" in
  match State_store.read_session runtime sid with
  | Error e -> Json_util.error "no_such_session" e
  | Ok (_, _data) ->
      let sdir = State_store.session_dir runtime sid in
      let out = match out_opt with Some p -> p | None -> Filename.concat (Filename.concat runtime "evidence") (Printf.sprintf "collect-%s-%s" sid (Evidence_collect_contract.timestamp_of_time (Unix.localtime (Unix.time ())))) in
      State_store.rec_mkdir out;
      let copied = ref [] in
      List.iter (fun name ->
          let src = match name with
            | "audit.jsonl" -> State_store.session_audit_path runtime sid
            | "state.json" -> State_store.session_state_path runtime sid
            | "capability-manifest.json" -> Filename.concat sdir "capability-manifest.json"
            | "desktop-capability-manifest.json" -> Filename.concat sdir "desktop-capability-manifest.json"
            | _ -> Filename.concat sdir name
          in
          if Sys.file_exists src then (copy_file src (Filename.concat out name); copied := !copied @ [ name ])) [ "audit.jsonl"; "state.json"; "capability-manifest.json"; "desktop-capability-manifest.json" ];
      (match latest_demo_report runtime sid with Some src -> copy_file src (Filename.concat out "latest-report.json"); copied := !copied @ [ "latest-report.json" ] | None -> ());
      let audit_result = Audit.verify_chain (State_store.session_audit_path runtime sid) in
      State_store.atomic_write ~mode:0o600 (Filename.concat out "audit-verify.json") audit_result;
      copied := !copied @ [ "audit-verify.json" ];
      Json_util.with_ok true (`Assoc [ ("session", `String sid); ("out", `String out); ("copied", `List (List.map (fun s -> `String s) !copied)); ("audit", audit_result) ])

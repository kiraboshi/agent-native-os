(** Pure session list row and text output contracts. *)

let row ~(session : Yojson.Safe.t) =
  let id = Json_util.string_default "id" session "" in
  let status = Json_util.string_default "status" session "" in
  let display = Json_util.int_default "display" session 0 in
  let cdp = Json_util.int_default "cdp_port" session 0 in
  let alive = match Json_util.member "pids" session with Some (`Assoc p) -> List.map (fun (k, v) -> (k, match v with `Int pid -> Exec.pid_alive pid | _ -> false)) p | _ -> [] in
  `Assoc
    [
      ("id", `String id);
      ("status", `String status);
      ("display", `Int display);
      ("cdp_port", `Int cdp);
      ("procs", `Assoc (List.map (fun (k, v) -> (k, `Bool v)) alive));
    ]

let rows ~sessions = List.map (fun session -> row ~session) sessions

let line row =
  let id = Json_util.string_default "id" row "" in
  let status = Json_util.string_default "status" row "" in
  let display = Json_util.int_default "display" row 0 in
  let cdp = Json_util.int_default "cdp_port" row 0 in
  let procs = match Json_util.member "procs" row with Some (`Assoc p) -> p | _ -> [] in
  Printf.sprintf "%s\tstatus=%s\tdisplay=%d\tcdp=%d\tprocs=%s" id status display cdp
    (String.concat ", " (List.map (fun (k, v) -> Printf.sprintf "%s=%b" k (match v with `Bool b -> b | _ -> false)) procs))

let output ~sessions = rows ~sessions |> List.map line

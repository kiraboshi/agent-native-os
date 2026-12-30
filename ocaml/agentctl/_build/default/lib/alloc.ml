(** Cell allocation plan: deterministic display/port ranges and UID selection. *)

type plan = {
  index : int;
  display_base : int;
  port_base : int;
  xmpp_c2s : int;
  msgboard : int;
  cdp_base : int;
  http_base : int;
  dsh_web : int;
  quota : int;
  uid : int;
}

let display_base = 120
let display_step = 10
let port_base = 19300
let port_step = 100
let max_cells = 100
let uid_base = 20000
let port_c2s = 0
let port_msgboard = 2
let port_cdp0 = 10
let port_http0 = 20
let port_dsh_web = 30
let port_quota = 31

let plan_for_index ?(taken : int list = []) (idx : int) : plan =
  let db = display_base + (display_step * idx) in
  let pb = port_base + (port_step * idx) in
  let uid =
    let candidate = uid_base + idx in
    if not (List.mem candidate taken) then candidate
    else
      let rec find u =
        if u >= uid_base + (max_cells * 10) then failwith "agentctl cell: no free uid in 20000-29999"
        else if List.mem u taken then find (u + 1)
        else u
      in
      find uid_base
  in
  {
    index = idx;
    display_base = db;
    port_base = pb;
    xmpp_c2s = pb + port_c2s;
    msgboard = pb + port_msgboard;
    cdp_base = pb + port_cdp0;
    http_base = pb + port_http0;
    dsh_web = pb + port_dsh_web;
    quota = pb + port_quota;
    uid;
  }

let to_json (p : plan) : Yojson.Safe.t =
  `Assoc
    [
      ("index", `Int p.index);
      ("display_base", `Int p.display_base);
      ("port_base", `Int p.port_base);
      ("uid", `Int p.uid);
      ("ports",
        `Assoc
          [
            ("xmpp_c2s", `Int p.xmpp_c2s);
            ("msgboard", `Int p.msgboard);
            ("cdp_base", `Int p.cdp_base);
            ("http_base", `Int p.http_base);
            ("dsh_web", `Int p.dsh_web);
            ("quota", `Int p.quota);
          ]);
    ]

let alloc_index (used : int list) (cell_index : int option) : (int, string) result =
  match cell_index with
  | Some i -> Ok i
  | None ->
      let rec find i =
        if i >= max_cells then Error "agentctl cell: allocation exhausted (100-cell cap)"
        else if List.mem i used then find (i + 1)
        else Ok i
      in
      find 0

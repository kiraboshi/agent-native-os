let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let with_root f =
  let d = Filename.temp_file "agentctl-status-health-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try
    let x = f d in
    cleanup ();
    x
  with e ->
    cleanup ();
    raise e

let write path text =
  let oc = open_out_bin path in
  output_string oc text;
  close_out oc

let test_health () =
  with_root (fun root ->
      let cell_id = "c-00000001" in
      let cgroup_root = Filename.concat root "cgroup" in
      let cg = Filename.concat (Filename.concat cgroup_root "agentctl-cells") ("cell-" ^ cell_id ^ ".slice") in
      State_store.rec_mkdir cg;
      write (Filename.concat cg "memory.pressure") "some avg10=26.00 avg60=0.00\nfull avg10=0.00\n";
      write (Filename.concat cg "memory.events") "oom 0\noom_kill 1\n";
      let cell =
        `Assoc
          [
            ("id", `String cell_id);
            ("status", `String "active");
            ("tier", `String "same-uid");
            ("mirror", `Assoc [ ("integrity", `String "best-effort") ]);
            ("cgroup", `Assoc [ ("path", `String ("agentctl-cells.slice/cell-" ^ cell_id ^ ".slice")) ]);
            ("ports", `Assoc []);
            ("xmpp", `Assoc [ ("domain", `String "d") ]);
          ]
      in
      State_store.write_cell root cell_id cell;
      match Cell_status.status_view ~cgroup_root ~root ~cell_id () with
      | Error e -> fail "status error: %s" e
      | Ok j ->
          check (Json_util.string_default "state" j "" = "DEGRADED") "degraded";
          let h = Option.get (Json_util.member "health" j) in
          check (Json_util.bool_default "cgroup_available" h false) "cgroup";
          check (match Json_util.member "memory_pressure_avg10" h with Some (`Float f) -> f = 26.0 | _ -> false) "pressure";
          check (Json_util.int_default "oom_kill" h 0 = 1) "oom")

let () = test_health (); print_endline "ok - cell status health"

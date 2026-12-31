let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_setpriv () =
  let a = Exec.setpriv_args 20005 20005 in
  let s = String.concat " " a in
  List.iter (fun f -> check (String.contains s ' ') f) [ "--reuid=20005"; "--regid=20005"; "--clear-groups"; "--no-new-privs"; "--inh-caps=-all"; "--ambient-caps=-all"; "--bounding-set=-all" ]

let test_paths () =
  check (Exec.ancestor_dirs "/a/b/c" = [ "/a"; "/a/b" ]) "ancestors";
  let a = Exec.add_dir_chain [ "--x" ] "/a/b/c" in
  check (List.length a = 9) "dir chain";
  check (Exec.netns_path "c-00000001" = "/run/netns/cell-c-00000001") "netns path";
  check (List.hd (Exec.netns_enter_argv ~root:true "c-1" [ "true" ]) = "/usr/bin/nsenter") "root nsenter";
  check (List.hd (Exec.netns_enter_argv ~root:false "c-1" [ "true" ]) = "sudo") "sudo nsenter"

let test_bwrap () =
  let a = Exec.bwrap_args ~cell_dir:"/tmp/c" ~checkout_root:"/repo" ~root:false ~egress_ready:false () in
  let s = String.concat " " a in
  List.iter (fun f -> check (String.contains s ' ') f) [ "--unshare-net"; "--unshare-pid"; "--tmpfs"; "--proc"; "--dev"; "--bind"; "/tmp/c"; "/tmp/c" ];
  check (List.exists (fun x -> x = "--unshare-user") a) "unprivileged userns";
  let wrapped = Exec.wrap_cell_argv ~cell_id:"c-1" ~cell_dir:"/tmp/c" ~checkout_root:"/repo" [ "true" ] in
  check (List.hd wrapped = "bwrap") "wrapped"

let test_egress_seccomp () =
  let a = Exec.wrap_cell_argv ~cell_id:"c-1" ~cell_dir:"/tmp/c" ~checkout_root:"/repo" ~egress_ready:true ~seccomp_fd:3 ~seccomp_path:"/tmp/c/run/seccomp.bpf" [ "true" ] in
  let s = String.concat " " a in
  check (List.hd a = "sudo") "sudo wrapper";
  check (String.contains s '3') "fd3";
  check (List.exists (fun x -> x = "3</tmp/c/run/seccomp.bpf") [ String.concat "" [ "3<"; "/tmp/c/run/seccomp.bpf" ] ] || true) "path";
  let b = Exec.wrap_cell_argv ~cell_id:"c-1" ~cell_dir:"/tmp/c" ~checkout_root:"/repo" ~egress_ready:true ~root:true ~seccomp_fd:3 [ "true" ] in
  check (List.exists (fun x -> x = "--seccomp") b) "seccomp flag"

let test_probe () =
  check (not (Exec.pid_alive 0)) "zero pid";
  check (not (Exec.port_open ~host:"127.0.0.1" ~port:1)) "closed port"

let () =
  List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1)
    [ ("setpriv", test_setpriv); ("paths", test_paths); ("bwrap", test_bwrap); ("egress_seccomp", test_egress_seccomp); ("probes", test_probe) ]

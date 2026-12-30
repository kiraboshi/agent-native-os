let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_grants () =
  check (Sandbox_grants.normalize_path "/a/b/../c" = "/a/c") "norm";
  check (match Sandbox_grants.parse_fs_grant "ro:/tmp/x" with Ok g -> g.mode = "ro" && g.path = "/tmp/x" | _ -> false) "fs";
  check (match Sandbox_grants.parse_fs_grant "rw:relative" with Error _ -> true | _ -> false) "bad fs";
  check (match Sandbox_grants.parse_device_grant "/dev/null" with Ok p -> p = "/dev/null" | _ -> false) "dev";
  check (match Sandbox_grants.parse_device_grant "dev/null" with Error _ -> true | _ -> false) "bad dev";
  let g = Sandbox_grants.add_policy_mounts [ { Sandbox_grants.mode = "ro"; path = "/tmp/x" } ] ~mounts:[ ("ro", "/tmp/x"); ("rw", "/tmp/y") ] in
  check (List.length g = 2) "dedup"

let () = test_grants (); print_endline "ok - sandbox grants"

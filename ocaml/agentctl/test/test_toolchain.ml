let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_toolchain () =
  let j = Toolchain.show ~flake:"/tmp/missing/flake.nix" ~out_link:"/tmp/missing-current" in
  check (not (Json_util.bool_default "flake_exists" j true)) "flake missing";
  check (match Toolchain.build_gate ~euid:1000 ~flake:"/repo/flake.nix" ~flake_exists:true ~nix_bin:(Some "/nix") with Error e -> String.length e > 0 | _ -> false) "root gate";
  check (Toolchain.build_gate ~euid:0 ~flake:"/repo/flake.nix" ~flake_exists:true ~nix_bin:(Some "/nix") = Ok ()) "ok";
  check (List.length (Toolchain.build_argv ~nix_bin:"/nix" ~flake:"/repo/flake.nix" ~out_link:"/stage/current") = 7) "argv";
  check (match Toolchain.find_nix ~env:"/nonexistent" ~which:"/nonexistent" () with Some p -> Sys.file_exists p | None -> true) "find"

let () = test_toolchain (); print_endline "ok - toolchain"

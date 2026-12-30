let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-toolchain-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let flake = Filename.concat root "flake.nix" in
  let oc = open_out flake in output_string oc "{}"; close_out oc;
  let r = Toolchain_service.show ~flake ~out_link:(Filename.concat root "current") in
  check (Json_util.bool_default "flake_exists" r false) "show";
  print_endline "ok - toolchain service")

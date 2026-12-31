let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-dsh-profile-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let find_checkout () =
  let rec walk d n =
    if Sys.file_exists (Filename.concat d "dsh/cell-profile/package.json") then d
    else if n <= 0 then d
    else walk (Filename.dirname d) (n - 1)
  in
  walk (Sys.getcwd ()) 8

let () = Unix.putenv "AGENTCTL_CHECKOUT" (find_checkout ()); with_root (fun root ->
  let spec = Spec.parse Spec.default_toml in
  match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
  | Error _ -> failwith "create"
  | Ok cell ->
      let cid = Json_util.string_default "id" cell "" in
      let r = Dsh_profile_service.init ~root ~cell_id:cid ~cell () in
      check (Json_util.bool_default "ok" r false) "ok";
      check (String.length (Json_util.string_default "digest" r "") > 10) "digest";
      print_endline "ok - dsh profile service")

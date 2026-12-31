(** P2 tier-2 sudo nsenter capability probe. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let run_command argv =
  let out_r, out_w = Unix.pipe () in
  let err_r, err_w = Unix.pipe () in
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
  let pid = Unix.create_process argv.(0) argv devnull out_w err_w in
  List.iter (fun fd -> try Unix.close fd with _ -> ()) [ out_w; err_w; devnull ];
  let read fd = let b = Buffer.create 1024 in let chunk = Bytes.create 1024 in let rec loop () = match Unix.read fd chunk 0 1024 with 0 -> () | n -> Buffer.add_subbytes b chunk 0 n; loop () in loop (); Buffer.contents b in
  let _ = read out_r in let _ = read err_r in
  let deadline = Unix.gettimeofday () +. 5.0 in
  let rec wait () =
    match Unix.waitpid [ Unix.WNOHANG ] pid with
    | 0, _ when Unix.gettimeofday () < deadline -> Unix.sleepf 0.05; wait ()
    | 0, _ -> (try Unix.kill pid Sys.sigkill with _ -> ()); snd (Unix.waitpid [] pid)
    | _, status -> status
  in
  match wait () with Unix.WEXITED n -> n | Unix.WSIGNALED n -> 128 + n | Unix.WSTOPPED n -> 128 + n

let sudo_enter_ok ~cell_id =
  if Unix.geteuid () = 0 then true
  else match find_binary "sudo" with
    | None -> false
    | Some _ ->
        let nsenter = Option.value ~default:"/usr/bin/nsenter" (find_binary "nsenter") in
        let netns = "/run/netns/cell-" ^ cell_id in
        let rc = run_command (Array.of_list (Tier2_access_contract.sudo_enter_argv ~netns_path:netns |> fun xs -> (match xs with "sudo" :: rest -> "sudo" :: nsenter :: rest | _ -> xs))) in
        rc = 0

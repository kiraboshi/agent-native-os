(** P2 X11 window-id discovery for CUA manifests. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let parse_hex s =
  let s = String.trim s in
  try Some (int_of_string ("0x" ^ s)) with _ -> (try Some (int_of_string s) with _ -> None)

let parse_hex_tokens out =
  let re = Str.regexp "0x[0-9a-fA-F]+" in
  let rec loop pos acc =
    try ignore (Str.search_forward re out pos);
      let h = Str.matched_string out in
      let next = Str.match_end () in
      loop next (h :: acc)
    with Not_found -> List.rev acc
  in
  loop 0 []

let parse_pid out =
  let re = Str.regexp "_NET_WM_PID(CARDINAL)[ \t]*=[ \t]*\\([0-9]+\\)" in
  try ignore (Str.search_forward re out 0); Some (int_of_string (Str.matched_group 1 out)) with _ -> None

let run ~display ~pid ~timeout =
  let xprop = Option.value ~default:"xprop" (find_binary "xprop") in
  let deadline = Unix.gettimeofday () +. timeout in
  let probe () =
    let rc, out, _ = Cell_provision_service.run_command [| xprop; "-display"; Printf.sprintf ":%d" display; "-root"; "_NET_CLIENT_LIST" |] in
    if rc = 0 then (
      let hs = parse_hex_tokens out in
      let found =
        List.find_map (fun h ->
            let rc2, out2, _ = Cell_provision_service.run_command [| xprop; "-display"; Printf.sprintf ":%d" display; "-id"; h; "_NET_WM_PID" |] in
            if rc2 = 0 && parse_pid out2 = Some pid then parse_hex h else None)
          hs
      in
      match found with Some w -> Some w | None -> None)
    else None
  in
  let rec loop () =
    match probe () with
    | Some w -> Some w
    | None -> if Unix.gettimeofday () >= deadline then None else (Unix.sleepf 0.1; loop ())
  in
  loop ()

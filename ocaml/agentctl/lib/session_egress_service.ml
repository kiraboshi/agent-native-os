(** P2 session egress policy application via nftables in the session netns. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let nft_script ~mode ~allow =
  let lines =
    [ "type filter hook output priority 0; policy drop"; "oif \"lo\" accept"; "ip daddr 127.0.0.0/8 accept"; "ip6 daddr ::1/128 accept" ]
    @ (if mode = "egress" then List.map (fun a -> "ip daddr " ^ a ^ " accept") allow else [])
  in
  "table inet agentos_egress {\n  chain out {\n" ^ String.concat "\n" (List.map (fun r -> "    " ^ r) lines) ^ "\n  }\n}\n"

let apply ~data =
  let pol = match Json_util.member "sandbox_policy" data with Some p -> (match Json_util.member "network" p with Some n -> n | None -> `Assoc []) | None -> `Assoc [] in
  let mode = match Json_util.member "mode" pol with Some (`String m) -> m | _ -> Json_util.string_default "network_mode" data "host" in
  if mode = "host" then `Assoc [ ("applied", `Bool false); ("reason", `String "host network mode is unfiltered") ]
  else
    let netpid = match Json_util.member "pids" data with Some (`Assoc xs) -> (match List.assoc_opt "netns" xs with Some (`Int p) -> Some p | _ -> None) | _ -> None in
    match netpid with
    | None -> `Assoc [ ("applied", `Bool false); ("reason", `String "no session network namespace") ]
    | Some pid ->

        let nft = Option.value ~default:"nft" (find_binary "nft") in
        let nsenter = Option.value ~default:"nsenter" (find_binary "nsenter") in

        let rc, out, err = Cell_provision_service.run_command [| nsenter; Printf.sprintf "--net=/proc/%d/ns/net" pid; nft; "-f"; "-" |] in
        `Assoc [ ("applied", `Bool (rc = 0)); ("mode", `String mode); ("returncode", `Int rc); ("stderr", `String err); ("stdout", `String out) ]

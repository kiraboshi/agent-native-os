(** P2 shared-gateway egress allowlist management. *)

let parse_host_port url =
  let rest = match String.index_opt url ':' with Some i -> String.sub url (i+3) (String.length url - i - 3) | None -> url in
  let host_port = match String.index_opt rest '/' with Some i -> String.sub rest 0 i | None -> rest in
  match String.index_opt host_port ':' with
  | Some i -> (String.sub host_port 0 i, int_of_string_opt (String.sub host_port (i+1) (String.length host_port - i - 1)) |> Option.value ~default:80)
  | None -> (host_port, 80)

let entry ~url = let h, p = parse_host_port url in Printf.sprintf "%s tcp %d" h p

let ensure ~cell ~url =
  let e = entry ~url in
  let network = match Json_util.member "network" cell with Some (`Assoc f) -> f | _ -> [] in
  let egress = match List.assoc_opt "egress" network with Some (`List xs) -> List.filter_map (function `String s -> Some s | _ -> None) xs | _ -> [] in
  if List.mem e egress then (cell, false)
  else
    let network = ("egress", `List (List.map (fun s -> `String s) (egress @ [ e ]))) :: List.remove_assoc "egress" network in
    ((match cell with `Assoc f -> `Assoc (("network", `Assoc network) :: List.remove_assoc "network" f) | _ -> cell), true)

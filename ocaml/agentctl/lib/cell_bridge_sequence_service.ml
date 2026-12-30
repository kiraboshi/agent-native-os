(** P2 bridge sequence/dedup tracking. *)

let should_accept ~last_seq ~seq = seq > last_seq

let update ~state ~cell ~seq =
  let state = if should_accept ~last_seq:(Option.value ~default:0 (Hashtbl.find_opt state cell)) ~seq then (Hashtbl.replace state cell seq; true) else false in
  state

let to_json state =
  let cells = Hashtbl.fold (fun k v acc -> (k, `Int v) :: acc) state [] in
  `Assoc [ ("cells", `Assoc cells) ]

(** P2 bridge heartbeat and gap tracking. *)

let update ~path ~cell ~now ~gap_timeout =
  let existing = match State_store.read_json path with Ok (`Assoc f) -> f | _ -> [] in
  let cells = match List.assoc_opt "cells" existing with Some (`Assoc xs) -> xs | _ -> [] in
  let previous = match List.assoc_opt cell cells with Some (`Assoc xs) -> xs | _ -> [] in
  let last = match List.assoc_opt "last_hb" previous with Some (`Float f) -> f | Some (`Int i) -> float_of_int i | _ -> 0.0 in
  let gap = if last > 0.0 then now -. last else 0.0 in
  let flagged = gap_timeout > 0.0 && gap > gap_timeout in
  let rec_ = `Assoc [ ("last_hb", `Float now); ("gap_seconds", `Float gap); ("flagged", `Bool flagged); ("gap_timeout", `Float gap_timeout) ] in
  let cells = (cell, rec_) :: List.remove_assoc cell cells in
  let data = `Assoc [ ("cells", `Assoc cells) ] in
  State_store.atomic_write ~mode:0o600 path data;
  data

let status ~path =
  match State_store.read_json path with Ok j -> j | Error _ -> `Assoc [ ("cells", `Assoc []) ]

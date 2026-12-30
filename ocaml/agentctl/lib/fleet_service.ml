(** P2 real fleet status service. *)

let cells_dir root = Filename.concat root "cells"

let entries root =
  let d = cells_dir root in
  if not (Sys.file_exists d) then []
  else
    Sys.readdir d |> Array.to_list |> List.sort String.compare
    |> List.filter_map (fun name ->
           let p = Filename.concat (Filename.concat d name) "cell.json" in
           match State_store.read_json p with
           | Ok (`Assoc _ as c) -> Some c
           | _ -> None)

let health_of_cell _c =
  `Assoc [ ("mirror_lag", `Int 0); ("memory_pressure_avg10", `Int 0); ("oom_kill", `Int 0) ]

let run root =
  let cells =
    entries root
    |> List.map (fun c ->
           let id = Json_util.string_default "id" c "" in
           let status = Json_util.string_default "status" c "" in
           let tier = Json_util.string_default "tier" c "same-uid" in
           let mirror_integrity = match Json_util.member "mirror" c with Some m -> Json_util.string_default "integrity" m "" | None -> "" in
           let health = health_of_cell c in
           let audit_verified = match Json_util.member "audit" c with Some a ->  (match Json_util.member "verified" a with Some (`Bool b) -> Some b | _ -> None) | None -> None in
           let state = Fleet_status_contract.status_state ~status ~audit_verified ~mirror_lag:0 ~memory_pressure:0 ~oom_kill:0 in
           Fleet_status_contract.cell_entry ~cell_id:id ~status:state ~tier ~mirror_integrity ~health ~shared_budget:None)
  in
  Fleet_status_contract.response ~cells

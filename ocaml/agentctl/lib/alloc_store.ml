(** File-backed allocation registry, compatible with alloc.json. *)

type registry = {
  cells : (string * Yojson.Safe.t) list;
}

let empty = { cells = [] }

let read_registry path =
  match State_store.read_json path with
  | Ok (`Assoc f) -> (match List.assoc_opt "cells" f with Some (`Assoc cells) -> { cells } | _ -> empty)
  | Ok _ -> empty
  | Error _ -> empty

let registry_json r = `Assoc [ ("version", `Int 1); ("cells", `Assoc r.cells) ]

let with_locked_registry path f =
  State_store.rec_mkdir (Filename.dirname path);
  let lock_path = path ^ ".lock" in
  let lock_fd = Unix.openfile lock_path [ Unix.O_WRONLY; Unix.O_CREAT ] 0o600 in
  Unix.lockf lock_fd Unix.F_LOCK 0;
  let reg = read_registry path in
  let result, updated = f reg in
  State_store.atomic_write ~mode:0o600 path (registry_json updated);
  Unix.close lock_fd;
  result

let cell_indices r =
  List.filter_map (fun (_, c) -> Json_util.int_opt "index" c) r.cells

let allocate_index r =
  let used = cell_indices r in
  match Alloc.alloc_index used None with Ok i -> i | Error e -> failwith e

let allocate_plan r ~taken_uids =
  let idx = allocate_index r in
  Alloc.plan_for_index ~taken:taken_uids idx

let record_cell r ~cell_id ~index ~created_at : registry =
  { cells = (cell_id, `Assoc [ ("index", `Int index); ("created_at", `String created_at) ]) :: List.remove_assoc cell_id r.cells }

let remove_cell r ~cell_id = { cells = List.remove_assoc cell_id r.cells }

let registry_uids ~root r =
  List.filter_map
    (fun (cid, _) ->
      match State_store.read_cell root cid with
      | Ok c when Json_util.string_default "tier" c "" = "service-account" -> Json_util.int_opt "uid" c
      | _ -> None)
    r.cells

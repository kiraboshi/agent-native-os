(** JSON-lines API worker for the state-only cell command subset. *)

let request_root j =
  match Json_util.string_opt "root" j with Some r -> r | None -> Sys.getcwd ()

let request_id j = Json_util.member "id" j

let execute ~root (r : Api.request) : Yojson.Safe.t =
  match Api.validation_error r with
  | Error e -> e
  | Ok () -> (
      match r.action with
      | "list" -> Json_util.with_ok true (Cell_state.list_from_root root)
      | "show" -> (
          match r.cell_id with Some cid -> (match State_store.read_cell root cid with Ok j -> Json_util.with_ok true j | Error e -> Json_util.error "cell_error" e) | None -> Api.validation_error r |> function Error e -> e | Ok () -> Json_util.error "cell_error" "missing cell id")
      | "status" -> (
          match r.cell_id with Some cid -> (match Cell_status.status_view ~root ~cell_id:cid with Ok j -> Json_util.with_ok true j | Error e -> Json_util.error "cell_error" e) | None -> Json_util.error "cell_error" "missing cell id")
      | "create" -> (
          let spec = match r.action with _ -> Spec.parse Spec.default_toml in
          match Cell_create.create ~root ~euid:(Unix.geteuid ()) ~egid:(Unix.getegid ()) spec with
          | Ok j -> Json_util.with_ok true j
          | Error (`Spec_invalid errs) -> Json_util.error "spec_invalid" (String.concat "; " errs)
          | Error (`Alloc_exhausted e) -> Json_util.error "alloc_exhausted" e)
      | "destroy" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_error" "missing cell id"
          | Some cid -> (
              match Cell_create.destroy ~root ~cell_id:cid ~confirm:r.confirm ~yes:r.yes with
              | Ok j -> Json_util.with_ok true j
              | Error (`Confirm e) -> e
              | Error (`No_cell e) -> Json_util.error "cell_error" e))
      | _ -> Json_util.error "unknown_action" ("unknown cell action: " ^ r.action))

let handle_line ~root line =
  match Yojson.Safe.from_string line with
  | exception Yojson.Json_error e -> Api.response None (Json_util.error "api_worker_error" e)
  | j ->
      let r = Api.request_of_json j in
      Api.response (request_id j) (execute ~root r)

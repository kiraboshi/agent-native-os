(** P2 service-account credential lookup and privilege-drop argv. *)

let lookup ~name =
  let passwd = try State_store.read_file "/etc/passwd" with _ -> None in
  match passwd with
  | None -> Error ("service account not found: " ^ name)
  | Some text ->
      let found =
        String.split_on_char '\n' text
        |> List.find_map (fun line ->
               match String.split_on_char ':' line with
               | [ user; _; uid; gid; _; _; _ ] when user = name -> Some (int_of_string uid, int_of_string gid)
               | _ -> None)
      in
      (match found with Some x -> Ok x | None -> Error ("service account not found: " ^ name))

let setpriv_args uid gid =
  [ "setpriv"; Printf.sprintf "--reuid=%d" uid; Printf.sprintf "--regid=%d" gid; "--clear-groups"; "--no-new-privs"; "--inh-caps=-all"; "--ambient-caps=-all"; "--bounding-set=-all"; "--" ]

let wrap ~data ~cmd =
  match Json_util.member "service_account" data with
  | Some (`String name) when name <> "" -> (
      match lookup ~name with
      | Ok (uid, gid) -> setpriv_args uid gid @ cmd
      | Error _ -> cmd)
  | _ -> cmd

let record ~data =
  match Json_util.member "service_account" data with
  | Some (`String name) when name <> "" -> (
      match lookup ~name with
      | Ok (uid, gid) -> Json_util.with_ok true (`Assoc [ ("service_account", `String name); ("uid", `Int uid); ("gid", `Int gid) ])
      | Error e -> Json_util.error "service_account_error" e)
  | _ -> Json_util.with_ok true (`Assoc [ ("service_account", `Null) ])

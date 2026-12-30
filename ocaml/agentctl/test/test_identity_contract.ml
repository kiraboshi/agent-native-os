let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_identity () =
  let n = Identity_contract.no_session ~root:"/r" ~runtime:"/rt" ~uid:1 ~host_id:None ~service_account:(Some "a") in
  check (match Json_util.member "session" n with Some `Null -> true | _ -> false) "no session";
  let s = Identity_contract.with_session ~root:"/r" ~runtime:"/rt" ~uid:1 ~host_id:(Some "h") ~session:(`Assoc [ ("id", `String "s"); ("status", `String "running") ]) ~service_account:None in
  check (Json_util.string_default "session" s "" = "s") "session";
  check (match Identity_contract.uid_gid_fields ~uid_gid:(Some (1, 2)) with [ ("uid_gid", `List [ `Int 1; `Int 2 ]) ] -> true | _ -> false) "uidgid";
  check (Identity_contract.service_account_error ~message:"x" |> Yojson.Safe.to_string |> String.length > 0) "error"

let () = test_identity (); print_endline "ok - identity contract"

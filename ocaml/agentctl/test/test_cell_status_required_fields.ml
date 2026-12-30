let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let live = `Assoc [ ("dsh_pid", `Null); ("prosody_pid", `Null); ("msgboard_pid", `Null) ]

let expect_failure cell =
  try
    ignore (Cell_state.status_view ~cell_id:"c-1" ~cell ~live ~health:Cell_state.empty_health);
    false
  with Failure msg -> String.starts_with ~prefix:"missing required cell field:" msg

let test_required () =
  let base =
    [
      ("id", `String "c-1");
      ("status", `String "active");
      ("tier", `String "same-uid");
      ("mirror", `Assoc [ ("integrity", `String "best-effort") ]);
      ("ports", `Assoc []);
      ("xmpp", `Assoc [ ("domain", `String "c-1.cells.local") ]);
    ]
  in
  check (expect_failure (`Assoc (List.filter (fun (k, _) -> k <> "tier") base))) "missing tier";
  check (expect_failure (`Assoc (List.filter (fun (k, _) -> k <> "mirror") base))) "missing mirror";
  check (expect_failure (`Assoc (List.filter (fun (k, _) -> k <> "ports") base))) "missing ports";
  check (expect_failure (`Assoc (List.filter (fun (k, _) -> k <> "xmpp") base))) "missing xmpp";
  let good = `Assoc base in
  let j = Cell_state.status_view ~cell_id:"c-1" ~cell:good ~live ~health:Cell_state.empty_health in
  check (Json_util.string_default "tier" j "" = "same-uid") "tier"

let () = test_required (); print_endline "ok - cell status required fields"

(** P2 CUA capability manifest contracts and writer. *)

let browser_tools = [ "browser_prepare"; "get_browser_state"; "browser_cdp" ]
let desktop_tools = [ "list_windows"; "get_desktop_state"; "get_window_state"; "click"; "type_text"; "press_key"; "run_steps" ]

let browser_manifest ~origin ~pid ~window_id =
  `Assoc
    [
      ("version", `Int 3);
      ("expires_after", `String "4h");
      ("idle_timeout", `String "15m");
      ( "resources",
        `Assoc
          [
            ( "desktop",
              `Assoc [ ("applications", `List [ `Int pid ]); ("windows", `List [ `Assoc [ ("pid", `Int pid); ("window_id", `Int window_id) ] ]); ("display", `Bool false) ] );
            ("browser", `Assoc [ ("profiles", `List [ `Assoc [ ("kind", `String "existing_profile") ] ]); ("origins", `List [ `String origin ]) ]);
          ] );
      ("allow", `Assoc [ ("tools", `List (List.map (fun s -> `String s) browser_tools)) ]);
    ]

let desktop_manifest ~pid ~window_id =
  `Assoc
    [
      ("version", `Int 3);
      ("expires_after", `String "4h");
      ("idle_timeout", `String "15m");
      ( "resources",
        `Assoc
          [
            ( "desktop",
              `Assoc [ ("applications", `List [ `Int pid ]); ("windows", `List [ `Assoc [ ("pid", `Int pid); ("window_id", `Int window_id) ] ]); ("display", `Bool true) ] );
          ] );
      ("allow", `Assoc [ ("tools", `List (List.map (fun s -> `String s) desktop_tools)) ]);
    ]

let manifest_path ~session_dir name = Filename.concat session_dir name
let write path j =
  State_store.rec_mkdir (Filename.dirname path);
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o644 path in
  output_string oc (Yojson.Safe.to_string j);
  close_out oc

let write_for_session ~session_dir ~origin ~pid ~window_id =
  let browser = browser_manifest ~origin ~pid ~window_id in
  let desktop = desktop_manifest ~pid ~window_id in
  let bp = manifest_path ~session_dir "capability-manifest.json" in
  let dp = manifest_path ~session_dir "desktop-capability-manifest.json" in
  write bp browser;
  write dp desktop;
  (bp, dp)

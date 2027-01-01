(** P2 real session demo flow (Python agentctl cmd_demo parity). *)

let runtime root = Paths.runtime_of_root root

let now_iso () = Json_util.now_iso ()

let log msg = Printf.eprintf "[agentctl] %s\n%!" msg

let read_all fd =
  let buf = Buffer.create 1024 in
  let tmp = Bytes.create 4096 in
  let rec loop () = let n = Unix.read fd tmp 0 4096 in if n = 0 then Buffer.contents buf else (Buffer.add_subbytes buf tmp 0 n; loop ()) in
  loop ()

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let child_cmd ~root ~sid ~data cmd =
  Session_isolation_service.wrap ~session_dir:(State_store.session_dir (runtime root) sid) ~data ~cmd

let env_of ~root ~sid ~data = List.map (fun (k, v) -> (k, v)) (Session_start_service.base_env (runtime root) sid data)

let file_bytes p = if Sys.file_exists p && not (Sys.is_directory p) then (try (Unix.stat p).Unix.st_size with _ -> 0) else 0
let file_exists p = Sys.file_exists p

let run ~root ~session ~out =
  match State_store.read_session (runtime root) session with
  | Error e -> Error e
  | Ok (_, data) ->
      let data = ref data in
      let ok_start = ref true in
      (if Json_util.string_default "status" !data "" <> "running" then (
         log "demo: session not running; starting it";
         match Session_start_service.run ~root ~sid:session with
         | j when Json_util.bool_default "ok" j false -> ()
         | _ -> ok_start := false));
      (match State_store.read_session (runtime root) session with
       | Ok (_, fresh) -> data := fresh
       | Error _ -> ());
      if not !ok_start then Ok (`Assoc [ ("session", `String session); ("ok", `Bool false); ("error", `String "session start failed") ])
      else (
        let out_dir =
          match out with
          | Some d -> d
          | None ->
              let tm = Unix.localtime (Unix.gettimeofday ()) in
              let ts = Printf.sprintf "%04d%02d%02d-%02d%02d%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec in
              Filename.concat (Filename.concat root "evidence") (Printf.sprintf "demo-%s-%s" session ts)
        in
        let out_dir = try Unix.realpath out_dir with _ -> out_dir in
        let created_out = not (Sys.file_exists out_dir) in
        State_store.rec_mkdir out_dir;
        let root_abs = try Unix.realpath root with _ -> (if Filename.is_relative root then Filename.concat (Sys.getcwd ()) root else root) in
        let chown_ok =
          match Session_record_service.chown_evidence_dir ~data:!data
                  ~evidence_dir:(Filename.concat root_abs "evidence")
                  ~session_dir:(State_store.session_dir (Paths.runtime_of_root root_abs) session)
                  ~created_out out_dir with
          | Ok () -> true
          | Error e -> log e; false
        in
        let started_at = now_iso () in
        let steps = ref [] in
        let step name fields =
          let s = `Assoc ([ ("step", `String name); ("ts", `String (now_iso ())) ] @ fields) in
          steps := !steps @ [ s ];
          ignore (Audit_store.append_cell root session ~action:("demo_" ^ name) ~detail:(`Assoc fields));
          log ("demo: " ^ name)
        in
        let url = Printf.sprintf "http://127.0.0.1:%d/index.html" (Json_util.int_default "http_port" !data 0) in
        let session_label = "demo-" ^ session in
        let mp4 = Filename.concat out_dir "screen-recording.mp4" in
        let rec_handle : Session_record_service.recorder option ref = ref None in
        let rec_ffmpeg = ref "" in
        let rec_verify : Yojson.Safe.t option ref = ref None in
        (match
           Session_record_service.start_screen_recorder ~on_spawn:(fun _ -> ()) ~root ~sid:session ~data:!data
             ~mp4_path:mp4 ~log_path:(Filename.concat out_dir "ffmpeg.log")
             ~fps:10 ~size:"1280x800" ~preset:"ultrafast" ~crf:23 ~threads:2
             ~draw_mouse:true ~duration:None
         with
         | Ok (h, ffmpeg) ->
             rec_handle := Some h;
             rec_ffmpeg := ffmpeg;
             step "screen_recording_started" [ ("pid", `Int h.pid); ("file", `String mp4) ]
         | Error e ->
             step "screen_recording_error" [ ("error", `String e); ("file", `String mp4) ]);
        let report_ok = ref false in
        let error = ref None in
        (try
           (* 2. desktop screenshot before *)
           let desk_before = Filename.concat out_dir "desktop-before.png" in
           let r = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"get_desktop_state" ~args:(`Assoc [ ("session", `String session_label) ]) ~screenshot_out:desk_before () in
           step "desktop_state_before"
             [ ("status", match Json_util.member "status" r with Some v -> v | None -> `Null);
               ("exit", match Json_util.member "_exit" r with Some v -> v | None -> `Null);
               ("refused", `Bool (Json_util.bool_default "refused" r false));
               ("file", `String desk_before); ("exists", `Bool (file_exists desk_before)); ("bytes", `Int (file_bytes desk_before)) ];
           (* 3. browser_prepare *)
           let lw = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"list_windows" ~args:(`Assoc []) () in
           let wins = match Json_util.member "windows" lw with Some (`List l) -> l | _ -> [] in
           let chrome = List.filter (fun w -> String.starts_with ~prefix:"chrom" (String.lowercase_ascii (Json_util.string_default "app_name" w ""))) wins in
           (match chrome with
           | [] -> failwith ("no Chrome window visible to Cua Driver: " ^ Yojson.Safe.to_string lw)
           | cwin :: _ ->
               let pid = Json_util.int_default "pid" cwin 0 in
               let window_id = Json_util.int_default "window_id" cwin 0 in
               let prep = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"browser_prepare" ~args:(`Assoc [ ("pid", `Int pid); ("window_id", `Int window_id); ("strategy", `Assoc [ ("kind", `String "existing_profile") ]); ("session", `String session_label) ]) () in
               let pick keys = `Assoc (List.filter_map (fun k -> match Json_util.member k prep with Some v -> Some (k, v) | None -> None) keys) in
               step "browser_prepare" [ ("pid", `Int pid); ("window_id", `Int window_id); ("status", match Json_util.member "status" prep with Some v -> v | None -> `Null); ("exit", match Json_util.member "_exit" prep with Some v -> v | None -> `Null); ("refused", `Bool (Json_util.bool_default "refused" prep false)); ("result", pick [ "status"; "refusal"; "target_id"; "window_id"; "pid"; "tabs"; "lifecycle" ]) ];
               (match Demo_cua.refusal_message prep with Some m -> failwith ("browser_prepare refused: " ^ m) | None -> ());
               let target_id = ref (match Json_util.member "target_id" prep with Some v -> v | None -> `Null) in
               (* 4. get_browser_state *)
               let state = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"get_browser_state" ~args:(`Assoc [ ("pid", `Int pid); ("window_id", `Int window_id); ("session", `String session_label) ]) () in
               let pick2 keys = `Assoc (List.filter_map (fun k -> match Json_util.member k state with Some v -> Some (k, v) | None -> None) keys) in
               step "get_browser_state" [ ("status", match Json_util.member "status" state with Some v -> v | None -> `Null); ("exit", match Json_util.member "_exit" state with Some v -> v | None -> `Null); ("refused", `Bool (Json_util.bool_default "refused" state false)); ("result", pick2 [ "status"; "refusal"; "target_id"; "tabs" ]) ];
               (match Demo_cua.refusal_message state with Some m -> failwith ("get_browser_state refused: " ^ m) | None -> ());
               (match Json_util.member "target_id" state with Some (`String t) when t <> "" -> target_id := `String t | _ -> ());
               let tabs = match Json_util.member "tabs" state with Some (`List l) -> l | _ -> [] in
               let tab_id = match tabs with t :: _ -> (match Json_util.member "tab_id" t with Some v -> v | None -> `Null) | [] -> `Null in
               if !target_id = `Null || tab_id = `Null then failwith ("no target/tab from get_browser_state: " ^ Yojson.Safe.to_string state);
               (* 5. navigate *)
               let nav = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"browser_cdp" ~args:(`Assoc [ ("target_id", !target_id); ("tab_id", tab_id); ("method", `String "Page.navigate"); ("params", `Assoc [ ("url", `String url) ]); ("session", `String session_label) ]) () in
               step "navigate" [ ("url", `String url); ("status", match Json_util.member "status" nav with Some v -> v | None -> `Null); ("exit", match Json_util.member "_exit" nav with Some v -> v | None -> `Null); ("refused", `Bool (Json_util.bool_default "refused" nav false)); ("result", match Json_util.member "result" nav with Some v when v <> `Null -> v | _ -> (match Json_util.member "refusal" nav with Some v -> v | None -> `Null)) ];
               (* wait for page title *)
               let title_ok () =
                 let st = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"get_browser_state" ~args:(`Assoc [ ("pid", `Int pid); ("window_id", `Int window_id); ("session", `String session_label) ]) () in
                 let ts = match Json_util.member "tabs" st with Some (`List l) -> l | _ -> [] in
                 List.exists (fun t -> try ignore (Str.search_forward (Str.regexp_string "Agent Native OS Test") (Json_util.string_default "title" t "") 0); true with Not_found -> false) ts
               in
               let deadline = Unix.gettimeofday () +. 10.0 in
               while not (title_ok ()) && Unix.gettimeofday () < deadline do Unix.sleepf 0.25 done;
               (* 6. UI/input *)
               let shot = Filename.concat out_dir "window-before-input.png" in
               let ws = ref (`Assoc []) in
               let rec poll n =
                 if n <= 0 then ()
                 else (
                   ws := Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"get_window_state" ~args:(`Assoc [ ("pid", `Int pid); ("window_id", `Int window_id); ("session", `String session_label); ("include_accessibility_tree", `Bool true) ]) ~screenshot_out:shot ();
                   let tree = Json_util.string_default "tree_markdown" !ws "" in
                   let found =
                     (try ignore (Str.search_forward (Str.regexp_string "Your name") tree 0); true with Not_found -> false)
                     && (try ignore (Str.search_forward (Str.regexp_string "Submit") tree 0); true with Not_found -> false)
                   in
                   if not found then (Unix.sleepf 0.25; poll (n - 1)))
               in
               poll 20;
               let tree = Json_util.string_default "tree_markdown" !ws "" in
               let snapshot = Json_util.string_opt "snapshot_id" !ws in
               let name_tok = Demo_flow_contract.tree_token ~tree ~snapshot ~role:"entry" ~name:"Your name" in
               let go_tok = Demo_flow_contract.tree_token ~tree ~snapshot ~role:"button" ~name:"Submit" in
               if Json_util.string_default "cua_mode" !data "" = "bounded" && (name_tok = None || go_tok = None) then failwith "bounded demo requires AT-SPI tokens for page controls (page controls not found in the window tree)";
               step "accessibility_tree" [ ("elements", match Json_util.member "element_count" !ws with Some v -> v | None -> `Null); ("snapshot", match snapshot with Some s -> `String s | None -> `Null); ("name_token", `Bool (name_tok <> None)); ("submit_token", `Bool (go_tok <> None)); ("degraded", match Json_util.member "degraded" !ws with Some v -> v | None -> `Null); ("degraded_reason", match Json_util.member "degraded_reason" !ws with Some v -> v | None -> `Null) ];
               let g = ref (`Assoc []) in
               if Json_util.string_default "cua_mode" !data "" = "standard" then (
                 let geo = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"browser_cdp" ~args:(`Assoc [ ("target_id", !target_id); ("tab_id", tab_id); ("method", `String "Runtime.evaluate"); ("params", `Assoc [ ("expression", `String "(()=>{const a=document.getElementById('name').getBoundingClientRect();const b=document.getElementById('go').getBoundingClientRect();return JSON.stringify({name:{x:a.x+a.width/2,y:a.y+a.height/2},go:{x:b.x+b.width/2,y:b.y+b.height/2},offset:outerHeight-innerHeight,dpr:devicePixelRatio,inner:[innerWidth,innerHeight],outer:[outerWidth,outerHeight]})})()"); ("returnByValue", `Bool true) ]); ("session", `String session_label) ]) () in
                 (try
                    let v = match Json_util.member "result" geo with Some r -> (match Json_util.member "result" r with Some r2 -> Json_util.string_default "value" r2 "{}" | None -> "{}") | None -> "{}" in
                    g := Yojson.Safe.from_string v
                  with _ -> g := `Assoc []));
               let off = match Json_util.member "offset" !g with Some (`Float f) -> f | Some (`Int i) -> float_of_int i | _ -> 0.0 in
               let name_x, name_y, go_x, go_y =
                 if !g <> `Assoc [] then (let a, b = Demo_flow_contract.window_point ~g:!g "name" in let c, d = Demo_flow_contract.window_point ~g:!g "go" in (a, b, c, d))
                 else
                   let nb = match Demo_flow_contract.tree_bounds ~tree ~role:"entry" ~name:"Your name" with Some p -> p | None -> (0.0, 0.0) in
                   let gb = match Demo_flow_contract.tree_bounds ~tree ~role:"button" ~name:"Submit" with Some p -> p | None -> (0.0, 0.0) in
                   (fst nb, snd nb, fst gb, snd gb)
               in
               step "geometry" [ ("page", Demo_flow_contract.geometry_json !g); ("chrome_offset", `Float off); ("dpr", match Json_util.member "dpr" !g with Some v -> v | None -> `Null); ("atspi", `Assoc [ ("name", `List [ `Float name_x; `Float name_y ]); ("go", `List [ `Float go_x; `Float go_y ]) ]) ];
               let click_input = ref [ ("pid", `Int pid); ("window_id", `Int window_id); ("button", `String "left"); ("delivery_mode", `String "foreground"); ("session", `String session_label) ] in
               (match name_tok with Some t -> click_input := !click_input @ [ ("element_token", `String t) ] | None -> click_input := !click_input @ [ ("x", `Int (int_of_float (Float.round name_x))); ("y", `Int (int_of_float (Float.round name_y))) ]);
               let clicked_input = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"click" ~args:(`Assoc !click_input) () in
               step "click_input" [ ("point", `List [ `Float name_x; `Float name_y ]); ("method", `String (if name_tok <> None then "token" else "coords")); ("status", match Json_util.member "status" clicked_input with Some v -> v | None -> `Null); ("exit", match Json_util.member "_exit" clicked_input with Some v -> v | None -> `Null); ("refused", `Bool (Json_util.bool_default "refused" clicked_input false)); ("summary", match Json_util.member "summary" clicked_input with Some v when v <> `Null -> v | _ -> (match Json_util.member "refusal" clicked_input with Some v -> v | None -> `Null)) ];
               let type_args = ref [ ("pid", `Int pid); ("window_id", `Int window_id); ("text", `String "Kira"); ("session", `String session_label); ("delivery_mode", `String "foreground") ] in
               (match name_tok with Some t -> type_args := !type_args @ [ ("element_token", `String t) ] | None -> ());
               let typed = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"type_text" ~args:(`Assoc !type_args) () in
               step "type_text" [ ("method", `String (if name_tok <> None then "token" else "focus")); ("status", match Json_util.member "status" typed with Some v -> v | None -> `Null); ("exit", match Json_util.member "_exit" typed with Some v -> v | None -> `Null); ("refused", `Bool (Json_util.bool_default "refused" typed false)); ("summary", match Json_util.member "summary" typed with Some v when v <> `Null -> v | _ -> (match Json_util.member "refusal" typed with Some v -> v | None -> `Null)) ];
               let click_go = ref [ ("pid", `Int pid); ("window_id", `Int window_id); ("button", `String "left"); ("delivery_mode", `String "foreground"); ("session", `String session_label) ] in
               (match go_tok with Some t -> click_go := !click_go @ [ ("element_token", `String t) ] | None -> click_go := !click_go @ [ ("x", `Int (int_of_float (Float.round go_x))); ("y", `Int (int_of_float (Float.round go_y))) ]);
               let clicked_go = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"click" ~args:(`Assoc !click_go) () in
               step "click_submit" [ ("point", `List [ `Float go_x; `Float go_y ]); ("method", `String (if go_tok <> None then "token" else "coords")); ("status", match Json_util.member "status" clicked_go with Some v -> v | None -> `Null); ("exit", match Json_util.member "_exit" clicked_go with Some v -> v | None -> `Null); ("refused", `Bool (Json_util.bool_default "refused" clicked_go false)); ("summary", match Json_util.member "summary" clicked_go with Some v when v <> `Null -> v | _ -> (match Json_util.member "refusal" clicked_go with Some v -> v | None -> `Null)) ];
               (* 8. verify *)
               let ws_verify = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"get_window_state" ~args:(`Assoc [ ("pid", `Int pid); ("window_id", `Int window_id); ("session", `String session_label); ("include_accessibility_tree", `Bool true) ]) () in
               let tree_after = Json_util.string_default "tree_markdown" ws_verify "" in
               let ok =
                 if (try ignore (Str.search_forward (Str.regexp_string "Hello Kira — verified via CDP") tree_after 0); true with Not_found -> false) then (
                   step "verify" [ ("page", `Assoc [ ("value", `String "Kira"); ("result", `String "Hello Kira — verified via CDP") ]); ("ok", `Bool true); ("method", `String "atspi") ];
                   true)
                 else if Json_util.string_default "cua_mode" !data "" = "standard" then (
                   let verified = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"browser_cdp" ~args:(`Assoc [ ("target_id", !target_id); ("tab_id", tab_id); ("method", `String "Runtime.evaluate"); ("params", `Assoc [ ("expression", `String "JSON.stringify({value:document.getElementById('name').value, result:document.getElementById('result').textContent})"); ("returnByValue", `Bool true) ]); ("session", `String session_label) ]) () in
                   let val_ = try
                     let v = match Json_util.member "result" verified with Some r -> (match Json_util.member "result" r with Some r2 -> Json_util.string_default "value" r2 "{}" | None -> "{}") | None -> "{}" in
                     Yojson.Safe.from_string v
                   with _ -> `Assoc [] in
                   let v = Json_util.string_default "value" val_ "" in
                   let res = Json_util.string_default "result" val_ "" in
                   let ok = v = "Kira" && String.starts_with ~prefix:"Hello " res in
                   step "verify" [ ("page", val_); ("ok", `Bool ok); ("method", `String "cdp"); ("result", match Json_util.member "result" verified with Some v when v <> `Null -> v | _ -> (match Json_util.member "refusal" verified with Some v -> v | None -> `Null)) ];
                   ok)
                 else (
                   step "verify" [ ("page", `Assoc []); ("ok", `Bool false); ("method", `String "atspi"); ("result", `String "expected paragraph not found in accessibility tree") ];
                   false)
               in
               (* 9. screenshots *)
               let win_shot = Filename.concat out_dir "window-after.png" in
               let ws2 = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"get_window_state" ~args:(`Assoc [ ("pid", `Int pid); ("window_id", `Int window_id); ("session", `String session_label); ("include_accessibility_tree", `Bool false) ]) ~screenshot_out:win_shot () in
               step "window_screenshot" [ ("status", match Json_util.member "status" ws2 with Some v -> v | None -> `Null); ("exit", match Json_util.member "_exit" ws2 with Some v -> v | None -> `Null); ("file", `String win_shot); ("exists", `Bool (file_exists win_shot)); ("bytes", `Int (file_bytes win_shot)); ("refused", `Bool (Json_util.bool_default "refused" ws2 false)) ];
               let desk_after = Filename.concat out_dir "desktop-after.png" in
               let da = Demo_cua.cua_call ~root ~sid:session ~data:!data ~tool:"get_desktop_state" ~args:(`Assoc [ ("session", `String session_label) ]) ~screenshot_out:desk_after () in
               step "desktop_state_after" [ ("status", match Json_util.member "status" da with Some v -> v | None -> `Null); ("exit", match Json_util.member "_exit" da with Some v -> v | None -> `Null); ("file", `String desk_after); ("exists", `Bool (file_exists desk_after)); ("bytes", `Int (file_bytes desk_after)) ];
               let xcap = Filename.concat out_dir "x11grab-final.png" in
               (match find_binary "import" with
               | Some imp ->
                   let argv = child_cmd ~root ~sid:session ~data:!data [ imp; "-display"; Printf.sprintf ":%d" (Json_util.int_default "display" !data 98); "-window"; "root"; xcap ] in
                   let rc, _, _ = Demo_cua.run_cmd ~argv ~env:(env_of ~root ~sid:session ~data:!data) ~timeout:15.0 in
                   if rc = 0 && file_bytes xcap > 0 then step "x11_root_capture" [ ("file", `String xcap); ("bytes", `Int (file_bytes xcap)) ]
               | None -> ());
               report_ok := ok)
         with e ->
           error := Some (Printexc.to_string e);
           ignore (Audit_store.append_session_detail root session ~event:"demo_error"(`Assoc [ ("error", `String (Printexc.to_string e)) ]));
           log ("demo error: " ^ Printexc.to_string e));
        (match !rec_handle with
        | Some h ->
            Unix.sleepf 0.5;
            let code = Session_record_service.stop_screen_recorder ~grace:10.0 h in
            let v =
              match Session_record_service.copy_to_temp_nofollow ~src:mp4 ~dst_dir:(Filename.get_temp_dir_name ()) with
              | Error e -> `Assoc [ ("ok", `Bool false); ("error", `String e) ]
              | Ok snap ->
                  Fun.protect ~finally:(fun () -> (try Unix.unlink snap with _ -> ()))
                    (fun () -> Session_record_service.verify_mp4 ~ffmpeg:!rec_ffmpeg snap)
            in
            rec_verify := Some v;
            step "screen_recording_stopped"
              [ ("file", `String mp4); ("exists", `Bool (file_exists mp4));
                ("bytes", `Int (file_bytes mp4)); ("exit", `Int code);
                ("verified", `Bool (Json_util.bool_default "ok" v false));
                ("frames", (match Json_util.member "frames" v with Some x -> x | None -> `Null)) ]
        | None -> ());
        let missing = List.filter (fun name -> file_bytes (Filename.concat out_dir name) = 0) [ "screen-recording.mp4"; "desktop-before.png"; "desktop-after.png"; "window-after.png" ] in
        let invalid =
          if List.mem "screen-recording.mp4" missing then []
          else (match !rec_verify with Some v when Json_util.bool_default "ok" v false -> [] | _ -> [ "screen-recording.mp4" ])
        in
        let finished_at = now_iso () in
        let ok = !report_ok && chown_ok && missing = [] && invalid = [] in
        let report0 =
          `Assoc
            ([ ("session", `String session); ("started_at", `String started_at); ("steps", `List !steps); ("ok", `Bool ok) ]
            @ (match !error with Some e -> [ ("error", `String e) ] | None -> [])
            @ [ ("finished_at", `String finished_at); ("evidence_dir", `String out_dir);
                ("missing_evidence", `List (List.map (fun s -> `String s) missing));
                ("invalid_evidence", `List (List.map (fun s -> `String s) invalid));
                ("evidence_ownership_ok", `Bool chown_ok) ])
        in
        let report =
          match (try Session_record_service.atomic_write_json ~mode:0o600 (Filename.concat out_dir "report.json") report0; Ok () with e -> Error ("failed to write report.json: " ^ Printexc.to_string e)) with
          | Ok () -> report0
          | Error msg ->
              let f = Json_util.assoc report0 in
              let prev_err = match List.assoc_opt "error" f with Some (`String s) -> s ^ "; " | _ -> "" in
              `Assoc (("ok", `Bool false) :: ("error", `String (prev_err ^ msg)) :: List.filter (fun (k, _) -> k <> "ok" && k <> "error") f)
        in
        let final_ok = Json_util.bool_default "ok" report false in
        (try ignore (Audit_store.append_session_detail root session ~event:"demo_complete" (`Assoc [ ("ok", `Bool final_ok); ("evidence_dir", `String out_dir) ])) with _ -> ());
        Ok report)

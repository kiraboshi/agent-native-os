(* Hermetic tests for Session_record_service (`agentctl record`) and the
   shared recorder lifecycle/verification helpers. No root, Xvfb, or ffmpeg
   needed: fake ffmpeg/ffprobe scripts run in a temp toolchain bin directory. *)

let check b msg = if not b then failwith msg

let rec rm_tree p =
  if Sys.file_exists p || (try ignore (Unix.lstat p); true with _ -> false) then
    (try
       if (Unix.lstat p).Unix.st_kind = Unix.S_DIR then (
         Array.iter (fun n -> rm_tree (Filename.concat p n)) (Sys.readdir p);
         Unix.rmdir p)
       else Unix.unlink p
     with _ -> ())

let with_root f =
  let d = Filename.temp_file "agentctl-rec-test-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  Fun.protect ~finally:(fun () -> rm_tree d) (fun () -> f d)

let write_file path content =
  let oc = open_out_bin path in
  output_string oc content;
  close_out oc

let write_script path content =
  write_file path content;
  Unix.chmod path 0o755

let str_of_int_box kind payload =
  let n = 8 + String.length payload in
  let b = Bytes.make 8 '\000' in
  Bytes.set b 0 (Char.chr ((n lsr 24) land 0xff));
  Bytes.set b 1 (Char.chr ((n lsr 16) land 0xff));
  Bytes.set b 2 (Char.chr ((n lsr 8) land 0xff));
  Bytes.set b 3 (Char.chr (n land 0xff));
  Bytes.blit_string kind 0 b 4 4;
  Bytes.to_string b ^ payload

let synthetic_mp4 () =
  str_of_int_box "ftyp" "isom\000\000\002\000isomiso2mp41"
  ^ str_of_int_box "mdat" (String.make 4096 '\000')
  ^ str_of_int_box "moov" (String.make 128 '\000')

let fake_ffmpeg = {|#!/usr/bin/python3
import os, sys, time
from pathlib import Path

args = sys.argv[1:]
out = Path(args[-1])
mode = os.environ.get("FAKE_FFMPEG_MODE", "ok")
def box(kind, payload):
    return (8 + len(payload)).to_bytes(4, "big") + kind + payload

if mode == "fail":
    sys.stderr.write("fake ffmpeg encoder exploded\n")
    sys.exit(3)
if mode == "hang":
    import signal
    pf = os.environ.get("FAKE_HANG_PIDFILE")
    if pf:
        Path(pf).write_text(str(os.getpid()))
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    while True:
        time.sleep(1)
time.sleep(0.05)
if mode == "tiny":
    out.write_bytes((24).to_bytes(4, "big") + b"ftyp" + b"i" * 16 + (16).to_bytes(4, "big") + b"mdat")
    sys.exit(0)
out.write_bytes(
    box(b"ftyp", b"isom\x00\x00\x02\x00isomiso2mp41")
    + box(b"mdat", b"\x00" * 4096)
    + box(b"moov", b"\x00" * 128)
)
sys.exit(0)
|}

let fake_ffprobe = {|#!/usr/bin/python3
import json, sys
from pathlib import Path

p = Path(sys.argv[-1])
if not p.exists() or p.stat().st_size < 2000:
    sys.stderr.write("moov atom not found\n")
    sys.exit(1)
print(json.dumps({
    "streams": [{
        "codec_name": "h264", "width": 640, "height": 400,
        "r_frame_rate": "30/1", "nb_read_frames": "90",
    }],
    "format": {"duration": "3.000000"},
}))
|}

let free_port () =
  let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt s Unix.SO_REUSEADDR true;
  Unix.bind s (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let p = match Unix.getsockname s with Unix.ADDR_INET (_, p) -> p | _ -> 0 in
  Unix.close s; p

let find_index needle lst =
  let rec go i = function
    | [] -> -1
    | x :: xs -> if x = needle then i else go (i + 1) xs
  in
  go 0 lst

let () =
  (* 1. Pure argv and parameter validation *)
  let argv =
    match Session_record_service.build_x11grab_ffmpeg_argv
            ~ffmpeg:"/nix/store/x/bin/ffmpeg" ~out_path:"/tmp/a.mp4" ~display:":311"
            ~size:"640x400" ~fps:30 ~preset:"veryfast" ~crf:23 ~threads:2
            ~draw_mouse:false ~duration:(Some 3.0) () with
    | Ok a -> a
    | Error e -> failwith ("argv: " ^ e)
  in
  check (List.hd argv = "/nix/store/x/bin/ffmpeg") "ffmpeg first";
  check (find_index "x11grab" argv >= 0) "x11grab present";
  let t_idx = find_index "-t" argv in
  check (t_idx >= 0 && List.nth argv (t_idx + 1) = "3") "-t 3 format";
  check (List.nth argv (find_index "-draw_mouse" argv + 1) = "0") "draw_mouse 0";
  check (List.nth argv (find_index "-threads" argv + 1) = "2") "threads 2";
  (match List.rev argv with x :: y :: z :: _ -> check (x = "/tmp/a.mp4" && y = "mp4" && z = "-f") "mp4 tail" | _ -> check false "argv too short");
  check (find_index "-use_shm" argv < 0) "no -use_shm (removed in ffmpeg 9.1)";
  check (find_index "-nostdin" argv < 0) "no -nostdin (we use stdin q)";

  (match Session_record_service.build_x11grab_ffmpeg_argv
           ~ffmpeg:"ffmpeg" ~out_path:"/tmp/b.mp4" ~display:":1"
           ~size:"1280x800" ~fps:10 ~preset:"ultrafast" ~crf:23 ~threads:2
           ~draw_mouse:true ~duration:None () with
  | Ok a -> check (List.nth a (find_index "-t" a + 1) = "900") "demo safety -t cap 900"
  | Error e -> failwith ("demo argv: " ^ e));

  check (Session_record_service.parse_video_size ~default_screen:"1920x1080x24" "" = Ok "1920x1080") "default size";
  check (Session_record_service.parse_video_size ~default_screen:"1920x1080x24" "800x600" = Ok "800x600") "explicit size";
  List.iter (fun bad ->
    match Session_record_service.parse_video_size ~default_screen:"1280x800x24" bad with
    | Error _ -> () | Ok _ -> failwith ("expected bad size: " ^ bad)
  ) [ "0x800"; "800"; "800x-1"; "10x10"; "99999x99999" ];

  List.iter (fun (fps, crf, threads, preset, dur) ->
    match Session_record_service.build_x11grab_ffmpeg_argv
            ~ffmpeg:"f" ~out_path:"o" ~display:":1" ~size:"640x400" ~fps ~preset ~crf ~threads
            ~draw_mouse:true ~duration:(Some dur) () with
    | Error _ -> ()
    | Ok _ -> failwith "expected invalid encoder params to fail"
  ) [
    (0, 23, 2, "veryfast", 3.0); (500, 23, 2, "veryfast", 3.0);
    (30, 99, 2, "veryfast", 3.0); (30, 23, 0, "veryfast", 3.0);
    (30, 23, 2, "not-a-preset", 3.0); (30, 23, 2, "veryfast", 0.0);
    (30, 23, 2, "veryfast", 999999.0);
  ];

  (* 2. MP4 top-level box walker and 48-byte header-only rejection *)
  let good_bytes = synthetic_mp4 () in
  let read_at_mem off n =
    let len = min n (String.length good_bytes - off) in
    if len <= 0 then "" else String.sub good_bytes off len
  in
  check (Session_record_service.top_level_boxes ~total:(String.length good_bytes) ~read_at:read_at_mem = [ "ftyp"; "mdat"; "moov" ]) "top_level_boxes order";

  (* 64-bit largesize box: size32=1, type 'free', largesize=24, 8 bytes payload -> followed by ftyp *)
  let largesize_bytes =
    (let b = Bytes.make 16 '\000' in
     Bytes.set b 3 '\001';
     Bytes.blit_string "free" 0 b 4 4;
     Bytes.set b 15 '\024';
     Bytes.to_string b ^ "12345678")
    ^ str_of_int_box "ftyp" "isom"
  in
  let read_ls off n =
    let len = min n (String.length largesize_bytes - off) in
    if len <= 0 then "" else String.sub largesize_bytes off len
  in
  check (Session_record_service.top_level_boxes ~total:(String.length largesize_bytes) ~read_at:read_ls = [ "free"; "ftyp" ]) "largesize box header";

  with_root (fun tmp ->
    let tiny_p = Filename.concat tmp "tiny.mp4" in
    write_file tiny_p (str_of_int_box "ftyp" "isom\000\000\002\000isomiso2mp41" ^ String.sub (str_of_int_box "mdat" "") 0 8);
    let ok_tiny, _ = Session_record_service.mp4_boxes_ok tiny_p in
    check (not ok_tiny) "48-byte ftyp+mdat-only mp4 rejected";
    let good_p = Filename.concat tmp "good.mp4" in
    write_file good_p good_bytes;
    check (fst (Session_record_service.mp4_boxes_ok good_p)) "synthetic valid mp4 accepted";

    (* 3. Full run with fake toolchain *)
    let root = Filename.concat tmp "state" in
    let tc = Filename.concat tmp "tc" in
    let tc_bin = Filename.concat tc "bin" in
    State_store.rec_mkdir tc_bin;
    write_script (Filename.concat tc_bin "ffmpeg") fake_ffmpeg;
    write_script (Filename.concat tc_bin "ffprobe") fake_ffprobe;
    let runtime = Filename.concat root "runtime" in
    let base_data =
      match Session_store.create ~runtime ~display:311 ~cdp_port:(free_port ()) ~http_port:(free_port ()) ~network_mode:"host" with
      | Ok d -> d
      | Error e -> failwith ("session create: " ^ e)
    in
    let set_env env_kv data =
      match data with
      | `Assoc f -> `Assoc (("environment", `Assoc (List.map (fun (k, v) -> (k, `String v)) env_kv)) :: List.remove_assoc "environment" f)
      | _ -> data
    in
    let set_field key v data =
      match data with `Assoc f -> `Assoc ((key, v) :: List.remove_assoc key f) | _ -> data
    in
    let sdir = State_store.session_dir runtime "session-311" in
    let home = Filename.concat sdir "home" in
    let base_data =
      base_data
      |> set_field "status" (`String "running")
      |> set_field "screen" (`String "640x400x24")
      |> set_field "sandbox" (`Bool false)
      |> set_field "network_mode" (`String "host")
      |> set_field "toolchain" (`Assoc [ ("store_path", `String tc); ("bin", `String tc_bin) ])
    in
    State_store.write_session runtime "session-311" base_data;

    let out1 = Filename.concat tmp "out/nested/take.mp4" in
    let r1 = Session_record_service.run ~root ~session:"session-311" ~duration:3.0 ~fps:30 ~size:""
               ~preset:"veryfast" ~crf:23 ~threads:2 ~draw_mouse:false ~out:(Some out1) () in
    check (Json_util.bool_default "ok" r1 false) ("r1 ok: " ^ Yojson.Safe.to_string r1);
    check (Json_util.int_default "frames" r1 0 = 90) "r1 frames 90";
    check (Json_util.int_default "width" r1 0 = 640 && Json_util.int_default "height" r1 0 = 400) "r1 dims";
    check (Sys.file_exists out1) "out1 exists";
    check ((Unix.stat out1).Unix.st_perm land 0o777 = 0o644) "out1 mode 0644";
    let rec_root = Filename.concat home ".recordings" in
    check ((not (Sys.file_exists rec_root)) || Array.length (Sys.readdir rec_root) = 0) "no staging leftovers";

    (* Invalid preset/size/duration return ok:false, never raise *)
    let bad_r = Session_record_service.run ~root ~session:"session-311" ~duration:0.0 ~fps:30 ~size:""
                  ~preset:"veryfast" ~crf:23 ~threads:2 ~draw_mouse:true ~out:(Some (Filename.concat tmp "bad.mp4")) () in
    check (not (Json_util.bool_default "ok" bad_r true)) "duration 0 rejected";

    (* 4. 48-byte MP4 from ffmpeg with exit 0 must NOT be promoted or pass *)
    State_store.write_session runtime "session-311" (set_env [ ("FAKE_FFMPEG_MODE", "tiny") ] base_data);
    let out_tiny = Filename.concat tmp "tiny-out.mp4" in
    let r_tiny = Session_record_service.run ~root ~session:"session-311" ~duration:2.0 ~fps:30 ~size:""
                   ~preset:"veryfast" ~crf:23 ~threads:2 ~draw_mouse:true ~out:(Some out_tiny) () in
    check (not (Json_util.bool_default "ok" r_tiny true)) "tiny recording rejected";
    check (not (Sys.file_exists out_tiny)) "tiny recording not promoted to --out";

    (* ffmpeg failure exit 3 carries log tail *)
    State_store.write_session runtime "session-311" (set_env [ ("FAKE_FFMPEG_MODE", "fail") ] base_data);
    let out_fail = Filename.concat tmp "fail-out.mp4" in
    let r_fail = Session_record_service.run ~root ~session:"session-311" ~duration:2.0 ~fps:30 ~size:""
                   ~preset:"veryfast" ~crf:23 ~threads:2 ~draw_mouse:true ~out:(Some out_fail) () in
    check (not (Json_util.bool_default "ok" r_fail true)) "ffmpeg fail rejected";
    check (Json_util.int_default "exit" r_fail 0 = 3) "ffmpeg exit code 3";
    check (String.contains (Json_util.string_default "ffmpeg_log_tail" r_fail "") 'e') "log tail present";
    check (not (Sys.file_exists out_fail)) "failed recording not promoted";

    (* Not running and symlink refusal *)
    State_store.write_session runtime "session-311" (set_field "status" (`String "stopped") base_data);
    let r_stop = Session_record_service.run ~root ~session:"session-311" ~duration:2.0 ~fps:30 ~size:""
                   ~preset:"veryfast" ~crf:23 ~threads:2 ~draw_mouse:true ~out:(Some (Filename.concat tmp "s.mp4")) () in
    check (not (Json_util.bool_default "ok" r_stop true)) "stopped session rejected";
    State_store.write_session runtime "session-311" base_data;

    let victim = Filename.concat tmp "victim.mp4" in
    write_file victim "keep me";
    let link = Filename.concat tmp "link.mp4" in
    Unix.symlink victim link;
    let r_link = Session_record_service.run ~root ~session:"session-311" ~duration:2.0 ~fps:30 ~size:""
                   ~preset:"veryfast" ~crf:23 ~threads:2 ~draw_mouse:true ~out:(Some link) () in
    check (not (Json_util.bool_default "ok" r_link true)) "symlink out rejected";
    check (State_store.read_file victim = Some "keep me") "symlink target untouched";

    (* Default out under <root>/evidence and empty session picks newest *)
    let r_def = Session_record_service.run ~root ~session:"" ~duration:2.0 ~fps:30 ~size:""
                  ~preset:"veryfast" ~crf:23 ~threads:2 ~draw_mouse:true ~out:None () in
    check (Json_util.bool_default "ok" r_def false) ("default out: " ^ Yojson.Safe.to_string r_def);
    let def_path = Json_util.string_default "path" r_def "" in
    check (String.starts_with ~prefix:(Filename.concat root "evidence") def_path) "default path under evidence";
    check (Filename.basename def_path = "screen.mp4" && Sys.file_exists def_path) "default file exists";

    let my_pgid = (match Session_record_service.proc_stat_state_pgrp (Unix.getpid ()) with Some (_, g) -> g | None -> -1) in
    check (Session_record_service.group_has_live_members my_pgid) "own group has live members";
    check (not (Session_record_service.group_has_live_members 99999999)) "bogus group has no live members";
    (* Pure bwrap visibility and chown-evidence guard *)
    check (Session_record_service.is_bwrap_visible_path ~sdir:"/sdir" "/nix/store/x/bin/ffmpeg") "vis nix";
    check (Session_record_service.is_bwrap_visible_path ~sdir:"/sdir" "/tmp/tc/bin/ffmpeg") "vis tmp";
    check (Session_record_service.is_bwrap_visible_path ~sdir:"/sdir" "/sdir/.recordings/a.mp4") "vis sdir";
    check (not (Session_record_service.is_bwrap_visible_path ~sdir:"/sdir" "/home/kirakira/bin/ffmpeg")) "no vis home";
    check (not (Session_record_service.is_bwrap_visible_path ~sdir:"/sdir" "/sdir2/evil")) "no string-prefix confusion";

    let ev = "/root-evidence" and sdir_p = "/root-sessions/session-1" in
    List.iter (fun (target, created, expected) ->
      check (Session_record_service.should_chown_evidence_dir ~evidence_dir:ev ~session_dir:sdir_p ~created_out:created target = expected)
        ("should_chown_evidence_dir " ^ target)
    ) [
      ("/tmp", true, false); ("/", true, false); (ev, true, false); (sdir_p, true, false);
      (ev ^ "/demo-1", false, true); (sdir_p ^ "/demo", false, true);
      ("/home/user/existing", false, false); ("/home/user/new", true, true);
    ];

    (* O_NOFOLLOW tail reader refuses symlink to secret *)
    let secret = Filename.concat tmp "secret.txt" in
    write_file secret "ROOT-SECRET-BYTES";
    let slink = Filename.concat tmp "fake.log" in
    Unix.symlink secret slink;
    check (Session_record_service.read_tail slink 2000 = "") "read_tail refuses symlink";
    check (State_store.read_file secret = Some "ROOT-SECRET-BYTES") "secret untouched";

    (* atomic_write_json never writes through a report.json symlink *)
    let dest_json = Filename.concat tmp "report.json" in
    Unix.symlink secret dest_json;
    Session_record_service.atomic_write_json ~mode:0o600 dest_json (`Assoc [ ("ok", `Bool true) ]);
    check (State_store.read_file secret = Some "ROOT-SECRET-BYTES") "report.json symlink target untouched";
    check ((Unix.lstat dest_json).Unix.st_kind = Unix.S_REG) "report.json is regular file after rename";

    (* 5. Group kill kills true inner grandchild when shell stays alive *)
    let pidfile = Filename.concat tmp "inner.pid" in
    let py_body =
      Printf.sprintf "import os, time, pathlib, signal; signal.signal(signal.SIGINT, signal.SIG_IGN); pathlib.Path(%S).write_text(str(os.getpid())); [time.sleep(1) for _ in range(10000)]" pidfile
    in
    let script = Filename.concat tmp "wrapper.sh" in
    (* `&` + `wait` forces outer sh to remain a distinct parent process of python. *)
    write_script script (Printf.sprintf "#!/bin/sh\n/usr/bin/python3 -c %s &\nchild=$!\nwait $child\n" (Filename.quote py_body));
    let rec_handle =
      Session_record_service.spawn_group_process ~argv:[ script ] ~log_path:(Filename.concat tmp "stub.log") ~cwd:tmp ()
    in
    let deadline = Unix.gettimeofday () +. 3.0 in
    while not (Sys.file_exists pidfile) && Unix.gettimeofday () < deadline do Unix.sleepf 0.05 done;
    let inner_pid = int_of_string (String.trim (Option.value ~default:"0" (State_store.read_file pidfile))) in
    check (inner_pid > 0) "inner child started";
    check (inner_pid <> rec_handle.pid) (Printf.sprintf "test must have distinct inner (%d) and wrapper (%d) pids" inner_pid rec_handle.pid);
    let _code = Session_record_service.stop_screen_recorder ~grace:0.3 rec_handle in
    Unix.sleepf 0.2;
    check (not (Host_executor.pid_alive inner_pid)) (Printf.sprintf "inner child %d still alive after group kill" inner_pid);
    check (not (Host_executor.pid_alive rec_handle.pid)) "wrapper pid still alive after group kill";

    (* 6. Full run timeout via `hang` fake ffmpeg ignores q and gets group-killed, no staging left *)
    let hang_pidfile = Filename.concat tmp "hang.pid" in
    let data_hang =
      base_data
      |> set_field "environment" (`Assoc [ ("FAKE_FFMPEG_MODE", `String "hang"); ("FAKE_HANG_PIDFILE", `String hang_pidfile) ])
    in
    State_store.write_session runtime "session-311" data_hang;
    let out_hang = Filename.concat tmp "hang-out.mp4" in
    let t_h0 = Unix.gettimeofday () in
    let r_hang = Session_record_service.run ~wait_timeout:0.5 ~root ~session:"session-311" ~duration:5.0 ~fps:30 ~size:""
                   ~preset:"veryfast" ~crf:23 ~threads:2 ~draw_mouse:true ~out:(Some out_hang) () in
    let dt_hang = Unix.gettimeofday () -. t_h0 in
    State_store.write_session runtime "session-311" base_data;
    check (dt_hang < 8.0) (Printf.sprintf "hang timeout took too long: %.2fs" dt_hang);
    check (not (Json_util.bool_default "ok" r_hang true)) "hang recording not ok";
    let err_h = Json_util.string_default "error" r_hang "" in
    check (String.length err_h > 0) "hang error message non-empty";
    (try
       let sub = String.sub err_h 0 (min (String.length err_h) 9) in
       check (sub = "recording") ("hang error starts with recording timed out: " ^ err_h)
     with _ -> check false "hang error too short");
    check (not (Sys.file_exists out_hang)) "hang recording not promoted";
    let hang_pid = int_of_string (String.trim (Option.value ~default:"0" (State_store.read_file hang_pidfile))) in
    check (hang_pid > 0) "hang pidfile written";
    check (not (Host_executor.pid_alive hang_pid)) "hang fake ffmpeg process reaped/killed";
    check ((not (Sys.file_exists rec_root)) || Array.length (Sys.readdir rec_root) = 0) "no staging left after hang timeout";

  check (Cli_compat.normalize [ "--root"; "/r"; "record"; "--session"; "s"; "--duration"; "5" ]
         = [ "record"; "--session"; "s"; "--duration"; "5"; "--root"; "/r" ]) "cli_compat record passthrough";

  print_endline "ok - session record service"
  )

(** Bounded, verified X11 screen recording for session displays.

Parity with `src/agentctl.py` recording helpers and `run_record`.

- Cross-IPC-namespace capture: session children run in bwrap `--unshare-ipc` with
  private `/dev/shm`, so MIT-SHM cannot reach Xvfb's IPC namespace; ffmpeg
  `x11grab` falls back to non-SHM `xcb_get_image`.
- Root symlink-exfiltration defense: `record` stages in `<sdir>/.recordings/<id>`
  on a controller-owned session root (both mode 0755, never chowned to service
  UID), pre-creating only the `capture.mp4` inode owned by service UID.  Reads use
  `O_NOFOLLOW` + `fstat` regular checks, snapshot to a controller-owned temp file,
  verify THAT temp file with `ffprobe` (or ffmpeg decode), then atomically rename.
- No orphan ffmpeg: `-t` hard cap in encoder, `'q'` over stdin pipe (passed through
  bwrap/nsenter/setpriv) to stop inner ffmpeg, process-group SIGKILL on timeout,
  SIGINT/SIGTERM handled for graceful cleanup, staging removed only after reaping.
*)

external open_nofollow_fd : string -> Unix.file_descr = "agentctl_open_nofollow"

let x264_presets =
  [ "ultrafast"; "superfast"; "veryfast"; "faster"; "fast"; "medium"; "slow"; "slower"; "veryslow" ]

let min_duration = 0.5
let max_duration_limit = 3600.0
let demo_max_duration = 900.0
let record_wait_slack = 15.0
let record_stop_grace = 10.0
let record_verify_base_timeout = 60.0


let fmt_secs (v : float) : string = Printf.sprintf "%g" v

let default_size_from_screen (screen : string) : string =
  let s = if String.trim screen = "" then "1280x800x24" else screen in
  match String.split_on_char 'x' s with
  | a :: b :: _ -> a ^ "x" ^ b
  | _ -> "1280x800"

let parse_video_size ~(default_screen : string) (value : string) : (string, string) result =
  let shown = value in
  let v = if String.trim value = "" then default_size_from_screen default_screen else value in
  match String.split_on_char 'x' v with
  | [ w_s; h_s ] ->
      let is_digits s = String.length s > 0 && String.for_all (fun c -> c >= '0' && c <= '9') s in
      if not (is_digits w_s && is_digits h_s && String.length w_s <= 5 && String.length h_s <= 5) then
        Error (Printf.sprintf "invalid size %s: expected WxH, e.g. 1280x800" shown)
      else
        let w = int_of_string w_s and h = int_of_string h_s in
        if w >= 64 && w <= 7680 && h >= 64 && h <= 7680 then Ok (Printf.sprintf "%dx%d" w h)
        else Error (Printf.sprintf "invalid size %s: width and height must be in 64..7680" shown)
  | _ -> Error (Printf.sprintf "invalid size %s: expected WxH, e.g. 1280x800" shown)

let validate_params ~fps ~preset ~crf ~threads ~(duration : float option) : (unit, string) result =
  if fps < 1 || fps > 120 then Error (Printf.sprintf "fps must be in 1..120, got %d" fps)
  else if not (List.mem preset x264_presets) then
    Error (Printf.sprintf "preset must be one of %s" (String.concat ", " x264_presets))
  else if crf < 0 || crf > 51 then Error (Printf.sprintf "crf must be in 0..51, got %d" crf)
  else if threads < 1 || threads > 16 then Error (Printf.sprintf "threads must be in 1..16, got %d" threads)
  else (
    match duration with
    | None -> Ok ()
    | Some d ->
        if Float.is_finite d && d >= min_duration && d <= max_duration_limit then Ok ()
        else Error (Printf.sprintf "duration must be in 0.5..3600 seconds, got %s" (fmt_secs d)))

let build_x11grab_ffmpeg_argv ~ffmpeg ~out_path ~display ~size ~fps ~preset ~crf ~threads
    ~draw_mouse ~duration ?(max_duration = demo_max_duration) () : (string list, string) result =
  match validate_params ~fps ~preset ~crf ~threads ~duration with
  | Error e -> Error e
  | Ok () -> (
      match parse_video_size ~default_screen:"1280x800x24" size with
      | Error e -> Error e
      | Ok size_norm ->
          let dur = match duration with Some d -> d | None -> max_duration in
          if not (Float.is_finite dur && dur >= min_duration && dur <= max_duration_limit) then
            Error (Printf.sprintf "duration must be in 0.5..3600 seconds, got %s" (fmt_secs dur))
          else
            Ok
              [
                ffmpeg; "-y"; "-hide_banner"; "-loglevel"; "error";
                "-f"; "x11grab"; "-framerate"; string_of_int fps; "-video_size"; size_norm;
                "-draw_mouse"; (if draw_mouse then "1" else "0"); "-i"; display;
                "-c:v"; "libx264"; "-preset"; preset; "-tune"; "zerolatency";
                "-crf"; string_of_int crf; "-threads"; string_of_int threads;
                "-g"; string_of_int fps; "-bf"; "0"; "-pix_fmt"; "yuv420p";
                "-t"; fmt_secs dur;
                "-movflags"; "+faststart"; "-f"; "mp4"; out_path;
              ])

(* Component-wise path containment (not naive string prefix: "/sdir" never matches "/sdir2"). *)
let split_parts p = String.split_on_char '/' p |> List.filter (fun s -> s <> "")

let rec list_prefix ~prefix l =
  match (prefix, l) with
  | [], _ -> true
  | p :: ps, x :: xs -> p = x && list_prefix ~prefix:ps xs
  | _ -> false

let path_is_within ~(parent : string) ~(child : string) : bool =
  let pp = split_parts parent and cp = split_parts child in
  cp <> [] && List.length cp > List.length pp && list_prefix ~prefix:pp cp

let is_bwrap_visible_path ~(sdir : string) (real_path : string) : bool =
  let roots = [ "/nix"; "/usr"; "/bin"; "/sbin"; "/lib"; "/lib64";
                "/var/lib/agentctl-service"; "/opt/agent-native-os"; sdir; "/tmp" ] in
  List.exists (fun r -> real_path = r || path_is_within ~parent:r ~child:real_path) roots

let top_level_boxes ~(total : int) ~(read_at : int -> int -> string) : string list =
  let u32 s off =
    Int64.logor (Int64.shift_left (Int64.of_int (Char.code s.[off])) 24)
      (Int64.logor (Int64.shift_left (Int64.of_int (Char.code s.[off + 1])) 16)
         (Int64.logor (Int64.shift_left (Int64.of_int (Char.code s.[off + 2])) 8)
            (Int64.of_int (Char.code s.[off + 3]))))
  in
  let rec loop pos acc =
    if pos + 8 > total then List.rev acc
    else
      let want = if pos + 16 <= total then 16 else 8 in
      let hdr = try read_at pos want with _ -> "" in
      if String.length hdr < 8 then List.rev acc
      else
        let size32 = u32 hdr 0 in
        let kind = String.sub hdr 4 4 in
        let size, hdr_len =
          if Int64.equal size32 1L then
            if String.length hdr < 16 then (-1L, 16)
            else Int64.logor (Int64.shift_left (u32 hdr 8) 32) (u32 hdr 12), 16
          else if Int64.equal size32 0L then (Int64.of_int (total - pos), 8)
          else (size32, 8)
        in
        if Int64.compare size (Int64.of_int hdr_len) < 0
           || Int64.compare size (Int64.of_int (total - pos)) > 0 then List.rev acc
        else loop (pos + Int64.to_int size) (kind :: acc)
  in
  loop 0 []

let mp4_boxes_ok (path : string) : bool * string =
  let open Unix in
  match openfile path [ O_RDONLY; O_CLOEXEC ] 0o644 with
  | exception Unix_error (e, _, _) -> (false, "cannot open recording: " ^ error_message e)
  | fd ->
      Fun.protect ~finally:(fun () -> try close fd with _ -> ()) (fun () ->
          let total = (fstat fd).st_size in
          if total <= 0 then (false, "recording file is empty")
          else
            let buf = Bytes.create 16 in
            let read_at off n =
              ignore (lseek fd off SEEK_SET);
              let rec read_more got =
                if got >= n then got
                else
                  try
                    match read fd buf got (n - got) with
                    | 0 -> got
                    | k -> read_more (got + k)
                  with Unix_error (EINTR, _, _) -> read_more got
              in
              Bytes.sub_string buf 0 (read_more 0)
            in
            let boxes = top_level_boxes ~total ~read_at in
            let missing = List.filter (fun b -> not (List.mem b boxes)) [ "ftyp"; "moov"; "mdat" ] in
            match missing with
            | [] -> (true, "ok")
            | _ -> (false, "incomplete MP4 container (missing " ^ String.concat ", " missing ^ " top-level boxes)"))

let is_executable_file p =
  try
    if Sys.file_exists p && not (Sys.is_directory p) then (Unix.access p [ Unix.X_OK ]; true) else false
  with _ -> false

let realpath_or p = try Unix.realpath p with _ -> p

let find_on_path name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d ->
      if d = "" then None
      else
        let p = Filename.concat d name in
        if is_executable_file p then Some p else None)

let stage_dir () =
  Option.value ~default:"/var/lib/agentctl-service" (Sys.getenv_opt "AGENTCTL_STAGE_DIR")

let resolve_ffmpeg ~(data : Yojson.Safe.t) : (string, string) result =
  let tc_candidates =
    match Session_env_service.toolchain_of data with
    | Some (bin, _, _) -> [ Filename.concat bin "ffmpeg" ]
    | None -> []
  in
  let candidates =
    tc_candidates
    @ [ Filename.concat (stage_dir ()) "current/bin/ffmpeg";
        Filename.concat (stage_dir ()) "bin/ffmpeg" ]
  in
  match List.find_opt is_executable_file candidates with
  | Some p ->
      let real = realpath_or p in
      if is_executable_file real then Ok real
      else Error "ffmpeg binary not found or not executable"
  | None -> (
      match find_on_path "ffmpeg" with
      | Some p ->
          let real_p = realpath_or p in
          if is_executable_file real_p then Ok real_p
          else Error "ffmpeg binary not found or not executable"
      | None -> Error "ffmpeg binary not found or not executable")

let resolve_ffprobe ~(ffmpeg : string) : string option =
  let sibling = Filename.concat (Filename.dirname ffmpeg) "ffprobe" in
  if is_executable_file sibling then Some (realpath_or sibling)
  else find_on_path "ffprobe" |> Option.map realpath_or

let exit_of_status = function
  | Unix.WEXITED c -> c
  | Unix.WSIGNALED s -> -s
  | Unix.WSTOPPED s -> -(128 + s)

(* Concurrent stdout/stderr drain with a hard deadline that applies even after
   pipe EOF until the child has been reaped. *)
let run_capture ~timeout argv : int * string * string =
  let open Unix in
  let cap = 8 * 1024 * 1024 in
  let out_r, out_w = pipe ~cloexec:true () in
  let err_r, err_w =
    try pipe ~cloexec:true ()
    with e -> close out_r; close out_w; raise e
  in
  let pid =
    try fork ()
    with e ->
      List.iter (fun fd -> try close fd with _ -> ()) [ out_r; out_w; err_r; err_w ];
      raise e
  in
  if pid = 0 then (
    (try
       close out_r; close err_r;
       dup2 ~cloexec:false out_w stdout;
       dup2 ~cloexec:false err_w stderr;
       if out_w <> stdout && out_w <> stderr then close out_w;
       if err_w <> stdout && err_w <> stderr then close err_w;
       ignore (setsid ());
       (match argv with
        | prog :: _ -> execvp prog (Array.of_list argv)
        | [] -> ());
       Unix._exit 127
     with e ->
       (try
          let msg = Bytes.unsafe_of_string (Printexc.to_string e ^ "\n") in
          ignore (write Unix.stderr msg 0 (Bytes.length msg))
        with _ -> ());
       _exit 127));
  close out_w; close err_w;
  let out_b = Buffer.create 4096 and err_b = Buffer.create 1024 in
  let buf = Bytes.create 8192 in
  let active_out = ref true and active_err = ref true in
  let close_out () = if !active_out then (active_out := false; (try close out_r with _ -> ())) in
  let close_err () = if !active_err then (active_err := false; (try close err_r with _ -> ())) in
  let deadline = Unix.gettimeofday () +. timeout in
  let kill_sent = ref false and kill_deadline = ref 0.0 in
  let reaped : int option ref = ref None in
  let reap_step () =
    match !reaped with
    | Some _ -> ()
    | None -> (
        try
          let wp, st = waitpid [ WNOHANG ] pid in
          if wp = pid then reaped := Some (exit_of_status st)
        with
        | Unix_error (EINTR, _, _) -> ()
        | Unix_error (ECHILD, _, _) -> reaped := Some (-1))
  in
  let drain_ready ready =
    List.iter (fun fd ->
      let is_out = fd = out_r in
      let still_open = (is_out && !active_out) || ((not is_out) && !active_err) in
      if still_open then begin
        let n =
          try Some (read fd buf 0 (Bytes.length buf))
          with
          | Unix_error (EINTR, _, _) -> None
          | Unix_error _ -> Some 0
        in
        match n with
        | None -> ()
        | Some 0 -> (if is_out then close_out () else close_err ())
        | Some k when k > 0 ->
            let b = if is_out then out_b else err_b in
            if Buffer.length b < cap then Buffer.add_subbytes b buf 0 k
        | Some _ -> ()
      end
    ) ready
  in
  let rec loop () =
    reap_step ();
    let now = Unix.gettimeofday () in
    if (!reaped <> None && not !active_out && not !active_err)
       || (!kill_sent && now >= !kill_deadline) then ()
    else begin
      if (not !kill_sent) && now >= deadline then begin
        kill_sent := true;
        kill_deadline := now +. 2.0;
        (try kill (-pid) Sys.sigkill with _ -> ());
        (try kill pid Sys.sigkill with _ -> ())
      end;
      if !kill_sent && !reaped = None && now >= !kill_deadline then begin
        (try reaped := Some (exit_of_status (snd (waitpid [] pid))) with _ -> ());
        close_out (); close_err ()
      end
      else begin
        let base_dl = if !kill_sent then !kill_deadline else deadline in
        let sel_timeout = max 0.01 (min 0.1 (base_dl -. Unix.gettimeofday ())) in
        if !active_out || !active_err then begin
          let fds_r = (if !active_out then [ out_r ] else []) @ (if !active_err then [ err_r ] else []) in
          let ready, _, _ =
            try select fds_r [] [] sel_timeout
            with Unix_error (EINTR, _, _) -> ([], [], [])
          in
          drain_ready ready
        end;
        loop ()
      end
    end
  in
  loop ();
  close_out (); close_err ();
  let code =
    match !reaped with
    | Some c -> c
    | None -> (
        let rec wait_blocking () =
          try exit_of_status (snd (waitpid [] pid))
          with Unix_error (EINTR, _, _) -> wait_blocking ()
        in
        let c = wait_blocking () in
        reaped := Some c;
        c)
  in
  (code, Buffer.contents out_b, Buffer.contents err_b)

let to_int_any j =
  match j with
  | `Int i -> i
  | `Intlit s -> (try int_of_string s with _ -> 0)
  | `Float f -> int_of_float f
  | `String s -> (try int_of_string (String.trim s) with _ -> 0)
  | _ -> 0

let to_float_any j =
  match j with
  | `Float f -> f
  | `Int i -> float_of_int i
  | `Intlit s | `String s -> (try float_of_string s with _ -> 0.0)
  | _ -> 0.0

let opt_str_field k fields =
  match List.assoc_opt k fields with
  | Some (`String s) -> `String s
  | Some (`Int i) -> `String (string_of_int i)
  | _ -> `Null

let parse_ffprobe_output (out : string) : Yojson.Safe.t =
  match (try Some (Yojson.Safe.from_string out) with _ -> None) with
  | None -> `Assoc [ ("ok", `Bool false); ("error", `String "unparseable ffprobe output") ]
  | Some j ->
      let streams = match List.assoc_opt "streams" (Json_util.assoc j) with Some (`List xs) -> xs | _ -> [] in
      (match streams with
       | st :: _ ->
           let f = Json_util.assoc st in
           let member_or k l = match List.assoc_opt k l with Some v -> v | None -> `Null in
           let w = to_int_any (member_or "width" f) in
           let h = to_int_any (member_or "height" f) in
           let frames = to_int_any (member_or "nb_read_frames" f) in
           let dur = match List.assoc_opt "format" (Json_util.assoc j) with
             | Some fmt -> to_float_any (member_or "duration" (Json_util.assoc fmt))
             | None -> 0.0
           in
           if frames <= 0 || w <= 0 || h <= 0 then
             `Assoc [ ("ok", `Bool false); ("error", `String (Printf.sprintf "recording decoded 0 frames (%d frames, %dx%d)" frames w h)) ]
           else
             `Assoc
               [ ("ok", `Bool true); ("verified", `Bool true); ("frames", `Int frames);
                 ("width", `Int w); ("height", `Int h);
                 ("codec", opt_str_field "codec_name" f);
                 ("r_frame_rate", opt_str_field "r_frame_rate" f);
                 ("duration", `Float dur) ]
       | [] -> `Assoc [ ("ok", `Bool false); ("error", `String "ffprobe found no video stream") ])

let last_frame_count (text : string) : int =
  let re = Str.regexp "frame= *\\([0-9]+\\)" in
  let rec scan pos best =
    if pos >= String.length text then best
    else
      match (try Some (Str.search_forward re text pos) with _ -> None) with
      | None -> best
      | Some _ ->
          let n = (try int_of_string (Str.matched_group 1 text) with _ -> 0) in
          let next_pos = max (pos + 1) (Str.match_end ()) in
          scan next_pos (Some n)
  in
  Option.value ~default:0 (scan 0 None)

let verify_mp4 ~ffmpeg ?(timeout = record_verify_base_timeout) (path : string) : Yojson.Safe.t =
  if (not (Sys.file_exists path)) || (try (Unix.stat path).Unix.st_size <= 0 with _ -> true) then
    `Assoc [ ("ok", `Bool false); ("error", `String ("recording missing or empty: " ^ path)) ]
  else begin
    let boxes_ok, reason = mp4_boxes_ok path in
    if not boxes_ok then `Assoc [ ("ok", `Bool false); ("error", `String reason) ]
    else begin
      match resolve_ffprobe ~ffmpeg with
      | Some probe ->
          let rc, out, err = run_capture ~timeout
              [ probe; "-v"; "error"; "-select_streams"; "v:0"; "-count_frames";
                "-show_entries"; "stream=codec_name,width,height,r_frame_rate,nb_read_frames:format=duration";
                "-of"; "json"; path ] in
          if rc <> 0 then begin
            let tail = if String.length err > 500 then String.sub err (String.length err - 500) 500 else err in
            `Assoc [ ("ok", `Bool false); ("error", `String ("ffprobe rejected recording: " ^ String.trim tail)) ]
          end
          else parse_ffprobe_output out
      | None ->
          let rc, _out, err = run_capture ~timeout [ ffmpeg; "-v"; "info"; "-i"; path; "-f"; "null"; "-" ] in
          let frames = last_frame_count err in
          if rc = 0 && frames > 0 then
            `Assoc [ ("ok", `Bool true); ("verified", `Bool true); ("frames", `Int frames);
                     ("width", `Null); ("height", `Null); ("codec", `Null);
                     ("r_frame_rate", `Null); ("duration", `Null) ]
          else
            `Assoc [ ("ok", `Bool false); ("error", `String "ffmpeg decode check found no decodable frames") ]
    end
  end

type recorder = {
  pid : int;
  mutable stdin_fd : Unix.file_descr option;
  mutable reaped : int option;
}

let spawn_group_process ?env ~argv ~log_path ~cwd () : recorder =
  State_store.rec_mkdir (Filename.dirname log_path);
  let log_fd = Unix.openfile log_path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC; Unix.O_CLOEXEC ] 0o600 in
  let in_r, in_w =
    try Unix.pipe ~cloexec:true ()
    with e ->
      (try Unix.close log_fd with _ -> ());
      raise e
  in
  let pid =
    try Unix.fork ()
    with e ->
      List.iter (fun fd -> try Unix.close fd with _ -> ()) [ log_fd; in_r; in_w ];
      raise e
  in
  if pid = 0 then (
    (try
       Unix.close in_w;
       Unix.dup2 ~cloexec:false in_r Unix.stdin;
       if in_r <> Unix.stdin then Unix.close in_r;
       Unix.dup2 ~cloexec:false log_fd Unix.stdout;
       Unix.dup2 ~cloexec:false log_fd Unix.stderr;
       if log_fd <> Unix.stdout && log_fd <> Unix.stderr then Unix.close log_fd;
       (try Unix.chdir cwd with _ -> ());
       ignore (Unix.setsid ());
       let argv_arr = Array.of_list argv in
       (match argv with
        | prog :: _ -> (
            match env with
            | Some kv -> Unix.execvpe prog argv_arr (Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) kv))
            | None -> Unix.execvp prog argv_arr)
        | [] -> ());
       Unix._exit 127
     with e ->
       (try
          let msg = Bytes.unsafe_of_string (Printexc.to_string e ^ "\n") in
          ignore (Unix.write Unix.stderr msg 0 (Bytes.length msg))
        with _ -> ());
       Unix._exit 127));
  Unix.close in_r;
  Unix.close log_fd;
  { pid; stdin_fd = Some in_w; reaped = None }

let reap_noblock (r : recorder) =
  match r.reaped with
  | Some _ -> ()
  | None -> (
      try
        let wp, st = Unix.waitpid [ Unix.WNOHANG ] r.pid in
        if wp = r.pid then r.reaped <- Some (exit_of_status st)
      with
      | Unix.Unix_error (Unix.EINTR, _, _) -> ()
      | Unix.Unix_error (Unix.ECHILD, _, _) -> r.reaped <- Some (-1))

let rec wait_until (r : recorder) deadline =
  reap_noblock r;
  match r.reaped with
  | Some _ -> true
  | None ->
      if Unix.gettimeofday () >= deadline then false
      else (Unix.sleepf 0.05; wait_until r deadline)

let close_stdin (r : recorder) =
  match r.stdin_fd with
  | None -> ()
  | Some fd ->
      r.stdin_fd <- None;
      (try Unix.close fd with _ -> ())

let proc_stat_state_pgrp pid =
  match State_store.read_file (Printf.sprintf "/proc/%d/stat" pid) with
  | None -> None
  | Some txt -> (
      match String.rindex_opt txt ')' with
      | None -> None
      | Some i ->
          let rest = String.trim (String.sub txt (i + 1) (String.length txt - i - 1)) in
          (match String.split_on_char ' ' rest |> List.filter (fun x -> x <> "") with
           | state :: _ppid :: pgrp :: _ -> (match int_of_string_opt pgrp with Some g -> Some (state, g) | None -> None)
           | _ -> None))

let group_has_live_members (pgid : int) : bool =
  let self_pgid = match proc_stat_state_pgrp (Unix.getpid ()) with Some (_, g) -> g | None -> -1 in
  if pgid = self_pgid then true
  else
    try
      Sys.readdir "/proc" |> Array.to_list |> List.exists (fun name ->
          match int_of_string_opt name with
          | None -> false
          | Some pid -> (
              match proc_stat_state_pgrp pid with
              | Some (state, g) -> g = pgid && state <> "Z"
              | None -> false))
    with _ -> false

let wait_group_dead (pgid : int) (timeout : float) : unit =
  let deadline = Unix.gettimeofday () +. timeout in
  let rec loop () =
    if Unix.gettimeofday () < deadline then
      if group_has_live_members pgid then (Unix.sleepf 0.02; loop ())
  in
  loop ()

let stop_screen_recorder ~grace (r : recorder) : int =
  reap_noblock r;
  (match r.reaped with
  | Some _ -> close_stdin r
  | None ->
      (match r.stdin_fd with
      | None -> ()
      | Some fd -> (try ignore (Unix.write fd (Bytes.of_string "q") 0 1) with _ -> ()));
      close_stdin r;
      if not (wait_until r (Unix.gettimeofday () +. grace)) then (
        (try Unix.kill (-r.pid) Sys.sigkill with _ -> ());
        (try Unix.kill r.pid Sys.sigkill with _ -> ());
        let dl = Unix.gettimeofday () +. 10.0 in
        if not (wait_until r dl) then (
          try r.reaped <- Some (exit_of_status (snd (Unix.waitpid [] r.pid))) with _ -> r.reaped <- Some (-9));
        wait_group_dead r.pid 2.0));
  Option.value ~default:(-1) r.reaped

let rec rm_tree p =
  try
    match (Unix.lstat p).Unix.st_kind with
    | Unix.S_DIR ->
        Array.iter (fun n -> rm_tree (Filename.concat p n)) (Sys.readdir p);
        Unix.rmdir p
    | _ -> Unix.unlink p
  with _ -> ()

(* Unlink-and-recreate a regular file 0600, chowning ONLY the file to service uid.
   The parent directory is never chowned here. *)
let prepare_target_file ~creds (path : string) : unit =
  let parent = Filename.dirname path in
  State_store.rec_mkdir parent;
  (try Unix.unlink path with Unix.Unix_error _ -> ());
  let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] 0o600 in
  Unix.close fd;
  match creds with
  | Some (uid, gid) -> Unix.chown path uid gid
  | None -> ()

let open_regular_nofollow_ro (path : string) : Unix.file_descr * int =
  let fd = open_nofollow_fd path in
  let st = Unix.fstat fd in
  if st.Unix.st_kind <> Unix.S_REG then (
    (try Unix.close fd with _ -> ());
    failwith ("refusing to read non-regular file: " ^ path));
  (fd, st.Unix.st_size)

let read_tail path limit =
  try
    let fd, size = open_regular_nofollow_ro path in
    Fun.protect ~finally:(fun () -> try Unix.close fd with _ -> ()) (fun () ->
        let to_skip = max 0 (size - limit) in
        ignore (Unix.lseek fd to_skip Unix.SEEK_SET);
        let n_want = min size limit in
        let buf = Bytes.create n_want in
        let rec loop got =
          if got >= n_want then got
          else
            try
              let n = Unix.read fd buf got (n_want - got) in
              if n <= 0 then got else loop (got + n)
            with Unix.Unix_error (Unix.EINTR, _, _) -> loop got
        in
        Bytes.sub_string buf 0 (loop 0))
  with _ -> ""

(* Copy `src` (via O_NOFOLLOW regular fd) into a fresh controller-owned O_EXCL
   temp file inside `dst_dir` (mode 0600). Caller verifies, renames, or unlinks. *)
let copy_to_temp_nofollow ~src ~dst_dir : (string, string) result =
  try
    State_store.rec_mkdir dst_dir;
    let src_fd, _size = open_regular_nofollow_ro src in
    let tmp =
      Filename.concat dst_dir
        (Printf.sprintf ".verify-%d.%s.tmp" (Unix.getpid ())
           (Digest.to_hex (Digest.string (string_of_float (Unix.gettimeofday ())))) |> fun s -> String.sub s 0 20)
    in
    (try
       let out_fd = Unix.openfile tmp [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] 0o600 in
       (try
          let buf = Bytes.create 65536 in
          let rec loop () =
            let n = try Some (Unix.read src_fd buf 0 (Bytes.length buf)) with Unix.Unix_error (Unix.EINTR, _, _) -> None in
            match n with
            | None -> loop ()
            | Some n when n > 0 -> (
              let rec write_all off =
                if off < n then
                  let w = Unix.write out_fd buf off (n - off) in
                  write_all (off + w)
              in
              write_all 0;
              loop ())
            | Some _ -> ()
          in
          loop ();
          Unix.close out_fd;
          Unix.close src_fd
        with e ->
          (try Unix.close out_fd with _ -> ());
          raise e)
     with e ->
       (try Unix.close src_fd with _ -> ());
       raise e);
    Ok tmp
  with
  | Unix.Unix_error (e, _, _) -> Error (Unix.error_message e)
  | Failure msg -> Error msg

let is_link p = try (Unix.lstat p).Unix.st_kind = Unix.S_LNK with _ -> false

let random_suffix () =
  let d = Digest.to_hex (Digest.string (Printf.sprintf "%f-%d" (Unix.gettimeofday ()) (Unix.getpid ()))) in
  String.sub d 0 6

let atomic_write_json ~mode path (j : Yojson.Safe.t) : unit =
  let parent = Filename.dirname path in
  State_store.rec_mkdir parent;
  let tmp = Filename.concat parent (Printf.sprintf ".%s.%s.tmp" (Filename.basename path) (random_suffix ())) in
  (try
     let oc = open_out_gen [ Open_wronly; Open_creat; Open_excl; Open_binary ] mode tmp in
     (try
        output_string oc (Json_util.py_pretty_sorted j);
        close_out oc
      with e -> close_out_noerr oc; raise e);
     Unix.chmod tmp mode;
     Unix.rename tmp path
   with e ->
     (try Unix.unlink tmp with _ -> ());
     raise e)

let timestamp_compact () =
  let tm = Unix.localtime (Unix.gettimeofday ()) in
  Printf.sprintf "%04d%02d%02d-%02d%02d%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
    tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec

let rec chown_tree_no_symlink uid gid dir =
  Array.iter (fun name ->
    let p = Filename.concat dir name in
    match (Unix.lstat p).Unix.st_kind with
    | Unix.S_DIR -> Unix.chown p uid gid; chown_tree_no_symlink uid gid p
    | Unix.S_LNK -> ()
    | _ -> Unix.chown p uid gid) (Sys.readdir dir)

let should_chown_evidence_dir ~evidence_dir ~session_dir ~created_out dir : bool =
  if dir = "/" || dir = "/tmp" || dir = evidence_dir || dir = session_dir then false
  else created_out || path_is_within ~parent:evidence_dir ~child:dir || path_is_within ~parent:session_dir ~child:dir

let chown_evidence_dir ~data ~evidence_dir ~session_dir ~created_out (dir : string) : (unit, string) result =
  if not (should_chown_evidence_dir ~evidence_dir ~session_dir ~created_out dir) then
    Error ("refusing to chown pre-existing external directory outside evidence/session roots: " ^ dir)
  else
    match Session_isolation_service.creds_of data with
    | None -> Ok ()
    | Some (uid, gid) -> (
        try
          (* Top-level dir itself must belong to service account or ffmpeg gets EACCES. *)
          Unix.chown dir uid gid;
          chown_tree_no_symlink uid gid dir;
          Unix.chmod dir 0o755;
          Ok ()
        with
        | Unix.Unix_error (e, _, _) -> Error ("cannot hand evidence dir to service account: " ^ Unix.error_message e)
        | Sys_error e -> Error ("cannot hand evidence dir to service account: " ^ e))

let ppid_of_pid pid =
  try
    let s = Option.value ~default:"" (State_store.read_file (Printf.sprintf "/proc/%d/stat" pid)) in
    match String.rindex_opt s ')' with
    | Some i ->
        let rest = String.trim (String.sub s (i + 1) (String.length s - i - 1)) in
        (match String.split_on_char ' ' rest with _ :: ppid :: _ -> int_of_string_opt ppid | _ -> None)
    | None -> None
  with _ -> None

let is_descendant_of ~root_pid pid =
  let rec walk cur depth =
    if depth > 32 || cur <= 1 then false
    else if cur = root_pid then true
    else match ppid_of_pid cur with Some pp -> walk pp (depth + 1) | None -> false
  in
  pid <> root_pid && walk pid 0

let add_tree_to_cgroup ~data root_pid =
  Unix.sleepf 0.1;
  Session_cgroup_service.add_pid ~data root_pid |> ignore;
  (try
     Sys.readdir "/proc" |> Array.iter (fun name ->
         match int_of_string_opt name with
         | Some p when is_descendant_of ~root_pid p ->
             Session_cgroup_service.add_pid ~data p |> ignore
         | _ -> ())
   with _ -> ())

let ensure_tmp_dir ~sid ~data =
  let tmp = Session_paths.tmp_dir sid in
  let created = not (Sys.file_exists tmp) in
  if created then State_store.rec_mkdir tmp;
  (match Session_isolation_service.creds_of data with
   | Some (uid, gid) -> (try if created then (Unix.chown tmp uid gid; Unix.chmod tmp 0o700) with _ -> ())
   | None -> ())

let start_screen_recorder ~on_spawn ~root ~sid ~data ~mp4_path ~log_path ~fps ~size ~preset ~crf ~threads
    ~draw_mouse ~duration : (recorder * string, string) result =
  match resolve_ffmpeg ~data with
  | Error e -> Error e
  | Ok ffmpeg -> (
      let sdir = State_store.session_dir (Paths.runtime_of_root root) sid in
      if Json_util.bool_default "sandbox" data false && not (is_bwrap_visible_path ~sdir ffmpeg) then
        Error ("ffmpeg realpath is not visible inside session sandbox: " ^ ffmpeg)
      else
        match build_x11grab_ffmpeg_argv ~ffmpeg ~out_path:mp4_path
                ~display:(Printf.sprintf ":%d" (Json_util.int_default "display" data 98))
                ~size ~fps ~preset ~crf ~threads ~draw_mouse ~duration () with
        | Error e -> Error e
        | Ok argv -> (
            try
              let runtime = Paths.runtime_of_root root in
              let full = Session_isolation_service.wrap ~session_dir:sdir ~data ~cmd:argv in
              ensure_tmp_dir ~sid ~data;
              State_store.rec_mkdir (Filename.dirname mp4_path);
              prepare_target_file ~creds:(Session_isolation_service.creds_of data) mp4_path;
              State_store.rec_mkdir (Filename.dirname log_path);
              let env = Session_env_service.base_env ~runtime ~sid ~data in
              let r = spawn_group_process ~env ~argv:full ~log_path ~cwd:sdir () in
              on_spawn r;
              (try add_tree_to_cgroup ~data r.pid with e -> ignore (stop_screen_recorder ~grace:1.0 r); raise e);
              Ok (r, ffmpeg)
            with e -> Error ("failed to spawn recorder: " ^ Printexc.to_string e)))

let prepare_record_staging ~(sdir : string) : (string, string) result =
  let staging_root = Filename.concat sdir ".recordings" in
  try
    if is_link staging_root then Error ("staging root is a symlink: " ^ staging_root)
    else (
      if not (Sys.file_exists staging_root) then Unix.mkdir staging_root 0o755;
      (try Unix.chmod staging_root 0o755 with Unix.Unix_error _ -> ());
      let st = Unix.lstat staging_root in
      if st.Unix.st_uid <> Unix.geteuid () || st.Unix.st_perm land 0o022 <> 0 then
        Error ("staging root is not controller-owned/writable-only: " ^ staging_root)
      else
        let staging = Filename.concat staging_root (Printf.sprintf "rec-%d-%s" (Unix.getpid ()) (random_suffix ())) in
        Unix.mkdir staging 0o755;
        Unix.chmod staging 0o755;
        Ok staging)
  with Unix.Unix_error (e, _, _) -> Error ("cannot prepare staging dir: " ^ Unix.error_message e)

let error_json ~sid msg : Yojson.Safe.t =
  `Assoc [ ("ok", `Bool false); ("session", `String sid); ("error", `String msg) ]

let prepare_final_out ~root ~sid ~out : (string, string) result =
  try
    let raw0 =
      match out with
      | Some o when String.trim o <> "" -> Paths.expand_home o
      | _ ->
          Filename.concat
            (Filename.concat (Filename.concat root "evidence")
               (Printf.sprintf "record-%s-%s-%s" sid (timestamp_compact ()) (random_suffix ())))
            "screen.mp4"
    in
    if is_link raw0 then Error ("refusing to overwrite symlink: " ^ raw0)
    else
      let raw =
        let ends_slash = String.length raw0 > 0 && raw0.[String.length raw0 - 1] = '/' in
        if (Sys.file_exists raw0 && Sys.is_directory raw0) || ends_slash then
          Filename.concat raw0 "screen.mp4"
        else raw0
      in
      if is_link raw then Error ("refusing to overwrite symlink: " ^ raw)
      else
        let raw_abs = if Filename.is_relative raw then Filename.concat (Sys.getcwd ()) raw else raw in
        let parent0 = Filename.dirname raw_abs in
        State_store.rec_mkdir parent0;
        let real_parent = Unix.realpath parent0 in
        Ok (Filename.concat real_parent (Filename.basename raw_abs))
  with Unix.Unix_error (e, _, _) -> Error ("cannot prepare --out: " ^ Unix.error_message e)

let rec wait_recorder_flag (r : recorder) deadline stop_flag : bool * bool =
  reap_noblock r;
  match r.reaped with
  | Some _ -> (true, false)
  | None ->
      if stop_flag.contents then (false, true)
      else if Unix.gettimeofday () >= deadline then (false, false)
      else (
        (try Unix.sleepf 0.05 with Unix.Unix_error (Unix.EINTR, _, _) -> ());
        wait_recorder_flag r deadline stop_flag)

let run_session_record ~stop_flag ~root ~sid ~data ~final_out ~duration ~fps ~size
    ~preset ~crf ~threads ~draw_mouse ?(wait_timeout = -1.0) () : Yojson.Safe.t =
  let base_fields = [ ("session", `String sid) ] in
  let tout = if wait_timeout > 0.0 then wait_timeout else duration +. record_wait_slack in
  try
    let runtime = Paths.runtime_of_root root in
    let sdir = State_store.session_dir runtime sid in
    let staging_root = Filename.concat sdir ".recordings" in
    let staging =
      match prepare_record_staging ~sdir with
      | Ok s -> s
      | Error e -> failwith e
    in
    let rec_ref : recorder option ref = ref None in
    let run_inner () =
      (try
         ignore (Audit_store.append_session_detail root sid ~event:"record_start"
                   (`Assoc [ ("duration", `Float duration); ("fps", `Int fps);
                             ("size", `String size); ("preset", `String preset) ]))
       with _ -> ());
      match start_screen_recorder ~on_spawn:(fun r -> rec_ref := Some r) ~root ~sid ~data
              ~mp4_path:(Filename.concat staging "capture.mp4")
              ~log_path:(Filename.concat staging "ffmpeg.log")
              ~fps ~size ~preset ~crf ~threads ~draw_mouse ~duration:(Some duration) with
      | Error e -> error_json ~sid e
      | Ok (r, ffmpeg) ->
          rec_ref := Some r;
          let deadline = Unix.gettimeofday () +. tout in
          let exited, interrupted = wait_recorder_flag r deadline stop_flag in
          let grace = if interrupted then 1.0 else if exited then record_stop_grace else 2.0 in
          let code = stop_screen_recorder ~grace r in
          rec_ref := None;
          let stage_log = Filename.concat staging "ffmpeg.log" in
          let tail () = read_tail stage_log 2000 in
          if interrupted then
            `Assoc (base_fields
                    @ [ ("ok", `Bool false); ("exit", `Int code); ("error", `String "interrupted");
                        ("ffmpeg_log_tail", `String (tail ())) ])
          else if not exited then
            `Assoc (base_fields
                    @ [ ("ok", `Bool false); ("exit", `Int code);
                        ("error", `String (Printf.sprintf "recording timed out after %ss and was killed" (fmt_secs tout)));
                        ("ffmpeg_log_tail", `String (tail ())) ])
          else if code <> 0 then
            `Assoc (base_fields
                    @ [ ("ok", `Bool false); ("exit", `Int code);
                        ("error", `String (Printf.sprintf "ffmpeg exited with code %d" code));
                        ("ffmpeg_log_tail", `String (tail ())) ])
          else begin
            let stage_mp4 = Filename.concat staging "capture.mp4" in
            match copy_to_temp_nofollow ~src:stage_mp4 ~dst_dir:(Filename.dirname final_out) with
            | Error e -> error_json ~sid e
            | Ok tmp ->
                Fun.protect ~finally:(fun () -> (try Unix.unlink tmp with _ -> ())) (fun () ->
                    let verify_timeout = Float.max record_verify_base_timeout (duration +. 20.0) in
                    let v = verify_mp4 ~ffmpeg ~timeout:verify_timeout tmp in
                    if not (Json_util.bool_default "ok" v false) then
                      `Assoc (base_fields
                              @ [ ("ok", `Bool false); ("exit", `Int code);
                                  ("error", (match Json_util.member "error" v with Some x -> x | None -> `String "recording verification failed"));
                                  ("ffmpeg_log_tail", `String (tail ())) ])
                    else begin
                      if is_link final_out then error_json ~sid ("refusing to overwrite symlink: " ^ final_out)
                      else begin
                        Unix.chmod tmp 0o644;
                        Unix.rename tmp final_out;
                        let bytes = (Unix.stat final_out).Unix.st_size in
                        let pick k = match Json_util.member k v with Some x -> x | None -> `Null in
                        `Assoc
                          (base_fields
                           @ [ ("ok", `Bool true); ("path", `String final_out); ("bytes", `Int bytes);
                               ("frames", pick "frames"); ("width", pick "width"); ("height", pick "height");
                               ("codec", pick "codec"); ("r_frame_rate", pick "r_frame_rate");
                               ("duration", pick "duration"); ("requested_duration", `Float duration);
                               ("fps", `Int fps); ("preset", `String preset); ("crf", `Int crf);
                               ("threads", `Int threads); ("draw_mouse", `Bool draw_mouse);
                               ("sandbox", `Bool (Json_util.bool_default "sandbox" data false));
                               ("network_mode", (match Json_util.member "network_mode" data with Some (`String s) -> `String s | _ -> `Null));
                               ("verified", `Bool true) ])
                      end
                    end)
          end
    in
    let body =
      Fun.protect
        ~finally:(fun () ->
          (match !rec_ref with Some r -> ignore (stop_screen_recorder ~grace:2.0 r) | None -> ());
          (try rm_tree staging with _ -> ());
          (try Unix.rmdir staging_root with _ -> ()))
        (fun () ->
          try run_inner ()
          with
          | Failure m -> error_json ~sid m
          | e -> error_json ~sid (Printexc.to_string e))
    in
    (try
       ignore (Audit_store.append_session_detail root sid ~event:"record_complete"
                 (`Assoc [ ("ok", (match Json_util.member "ok" body with Some x -> x | None -> `Bool false));
                           ("path", (match Json_util.member "path" body with Some p -> p | None -> `Null));
                           ("bytes", (match Json_util.member "bytes" body with Some b -> b | None -> `Null));
                           ("frames", (match Json_util.member "frames" body with Some f -> f | None -> `Null));
                           ("duration", `Float duration) ]))
     with _ -> ());
    body
  with
  | Failure msg -> error_json ~sid msg
  | e -> error_json ~sid (Printexc.to_string e)

let with_record_signals (stop_flag : bool ref) (f : unit -> 'a) : 'a =
  stop_flag.contents <- false;
  let h _ = stop_flag.contents <- true in
  let prev_int = Sys.signal Sys.sigint (Sys.Signal_handle h) in
  let prev_term = Sys.signal Sys.sigterm (Sys.Signal_handle h) in
  Fun.protect ~finally:(fun () ->
      (try Sys.set_signal Sys.sigint prev_int with _ -> ());
      (try Sys.set_signal Sys.sigterm prev_term with _ -> ())) f

let run ?(wait_timeout = -1.0) ~root ~session ~duration ~fps ~size ~preset ~crf ~threads ~draw_mouse ~out () : Yojson.Safe.t =
  let stop_flag = ref false in
  let root_resolved =
    Paths.resolve_host_root ?root_arg:(if String.trim root = "" then None else Some root)
      ~checkout_root:(Paths.checkout_root ()) ()
  in
  let root0 = Paths.expand_home root_resolved in
  let root_abs = if Filename.is_relative root0 then Filename.concat (Sys.getcwd ()) root0 else root0 in
  let root = realpath_or root_abs in
  let runtime = Paths.runtime_of_root root in
  let sid_for_err = ref session in
  with_record_signals stop_flag (fun () ->
  (try
     let sid_opt =
       if String.trim session = "" then (try Session_store.newest_session_id runtime with _ -> None)
       else Some session
     in
     match sid_opt with
     | None ->
         error_json ~sid:session
           (if String.trim session = "" then "agentctl: no session exists; run `agentctl create` first"
            else "agentctl: no such session: " ^ session)
     | Some sid ->
         sid_for_err := sid;
         if not (Sys.file_exists (State_store.session_state_path runtime sid)) then
           error_json ~sid ("agentctl: no such session: " ^ sid)
         else begin
           match State_store.read_session runtime sid with
           | Error _ -> error_json ~sid ("agentctl: no such session: " ^ sid)
           | Ok (_, data) ->
               if Json_util.string_default "status" data "" <> "running" then
                 error_json ~sid
                   (Printf.sprintf "agentctl: session %s is %s, not running" sid (Json_util.string_default "status" data ""))
               else begin
                 match parse_video_size ~default_screen:(Json_util.string_default "screen" data "1280x800x24") size with
                 | Error e -> error_json ~sid e
                 | Ok eff_size -> begin
                   match validate_params ~fps ~preset ~crf ~threads ~duration:(Some duration) with
                   | Error e -> error_json ~sid e
                   | Ok () -> begin
                     match prepare_final_out ~root ~sid ~out with
                     | Error e -> error_json ~sid e
                     | Ok final_out ->
                         run_session_record ~stop_flag ~root ~sid ~data ~final_out ~duration ~fps ~size:eff_size
                           ~preset ~crf ~threads ~draw_mouse ~wait_timeout ()
                   end
                 end
               end
         end
   with
   | e -> error_json ~sid:(!sid_for_err) (match e with Failure m -> m | _ -> Printexc.to_string e)))

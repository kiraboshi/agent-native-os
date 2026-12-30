(** Small shared helpers for the rulings library. *)

let trim = String.trim

let contains s sub =
  let n = String.length s and m = String.length sub in
  if m = 0 then true
  else
    let rec go i = i + m <= n && (String.sub s i m = sub || go (i + 1)) in
    go 0

(** Collapse whitespace runs to one space and trim (the [norm] of the
    prototype). *)
let norm_ws (s : string) : string =
  let b = Buffer.create (String.length s) in
  let prev_space = ref false in
  String.iter
    (fun c ->
      if c = ' ' || c = '\t' || c = '\n' || c = '\r' then prev_space := true
      else (
        if !prev_space && Buffer.length b > 0 then Buffer.add_char b ' ';
        prev_space := false;
        Buffer.add_char b c))
    s;
  Buffer.contents b

let starts_with ~prefix s =
  let n = String.length prefix in
  String.length s >= n && String.sub s 0 n = prefix

let ends_with ~suffix s =
  let n = String.length suffix in
  let m = String.length s in
  m >= n && String.sub s (m - n) n = suffix

let split_lines (s : string) : string list =
  let out = ref [] in
  let start = ref 0 in
  String.iteri
    (fun i c ->
      if c = '\n' then (
        let line = String.sub s !start (i - !start) in
        out := (if ends_with ~suffix:"\r" line then String.sub line 0 (String.length line - 1) else line) :: !out;
        start := i + 1))
    s;
  let last = String.sub s !start (String.length s - !start) in
  out := (if ends_with ~suffix:"\r" last then String.sub last 0 (String.length last - 1) else last) :: !out;
  List.rev !out

let split_ws (s : string) : string list =
  String.split_on_char ' ' (norm_ws s) |> List.filter (fun x -> x <> "")

(** Split a string on a one-character separator (keeps empty fields). *)
let split_char (c : char) (s : string) : string list = String.split_on_char c s

let read_file (path : string) : string =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () ->
      let n = in_channel_length ic in
      really_input_string ic n)

let write_file (path : string) (s : string) : unit =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc s)

let file_exists = Sys.file_exists

let rec mkdir_p (dir : string) : unit =
  if dir = "" || dir = "/" || Sys.file_exists dir then ()
  else (
    mkdir_p (Filename.dirname dir);
    try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())

let list_dir_sorted (dir : string) : string list =
  if not (Sys.file_exists dir) then []
  else
    Sys.readdir dir |> Array.to_list |> List.sort String.compare

let readdir_kind (dir : string) : (string * bool) list =
  if not (Sys.file_exists dir) then []
  else
    Sys.readdir dir |> Array.to_list
    |> List.map (fun name -> (name, try Sys.is_directory (Filename.concat dir name) with Sys_error _ -> false))

(** Walk a directory recursively, collecting files whose path satisfies [pred]. *)
let rec walk_files ~(pred : string -> bool) (dir : string) : string list =
  if not (Sys.file_exists dir) then []
  else
    List.concat_map
      (fun (name, is_dir) ->
        if name = "node_modules" || name = ".git" then []
        else
          let p = Filename.concat dir name in
          if is_dir then walk_files ~pred p else if pred p then [ p ] else [])
      (readdir_kind dir)

let getenv_opt k = try Some (Sys.getenv k) with Not_found -> None

let now_date () =
  let t = Unix.gmtime (Unix.time ()) in
  Printf.sprintf "%04d-%02d-%02d" (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1) t.Unix.tm_mday

(** Run git in [root]; returns (exit code, stdout, stderr). Never raises on
    a non-zero exit. *)
let git_run ?(timeout_s = 30.) ~(root : string) (args : string list) : int * string * string =
  let argv = Array.of_list ("git" :: "-C" :: root :: args) in
  let out_r, out_w = Unix.pipe () in
  let err_r, err_w = Unix.pipe () in
  let pid = Unix.create_process "git" argv Unix.stdin out_w err_w in
  Unix.close out_w;
  Unix.close err_w;
  let read_all fd =
    let b = Buffer.create 4096 in
    let buf = Bytes.create 65536 in
    let rec loop () =
      match Unix.read fd buf 0 65536 with 0 -> () | n -> Buffer.add_subbytes b buf 0 n; loop ()
    in
    loop ();
    Buffer.contents b
  in
  let out = read_all out_r in
  let err = read_all err_r in
  Unix.close out_r;
  Unix.close err_r;
  ignore timeout_s;
  let _, status = Unix.waitpid [] pid in
  let code = match status with Unix.WEXITED c -> c | _ -> 1 in
  (code, out, err)

let git_out ?(timeout_s = 30.) ~root args =
  let code, out, err = git_run ~timeout_s ~root args in
  if code <> 0 then Error (String.trim err) else Ok out

let git root args =
  let code, out, err = git_run ~root args in
  if code <> 0 then failwith (Printf.sprintf "git %s: %s" (String.concat " " args) (String.trim err));
  out

(** Run a shell command in [root] with a timeout; returns pass | fail | unknown
    as ["pass"], ["fail"], ["unknown"]. A command not found (127) or a timeout
    is unknown, never pass. *)
let run_check ~(root : string) ~(timeout_s : float) (cmd : string) : string =
  let script = Printf.sprintf "cd %s && %s" (Filename.quote root) cmd in
  let argv = [| "/bin/sh"; "-c"; script |] in
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDWR ] 0 in
  let pid = Unix.create_process "/bin/sh" argv devnull devnull devnull in
  Unix.close devnull;
  let deadline = Unix.gettimeofday () +. timeout_s in
  let rec wait () =
    match Unix.waitpid [ Unix.WNOHANG ] pid with
    | 0, _ ->
      if Unix.gettimeofday () > deadline then (
        (try Unix.kill pid Sys.sigkill with _ -> ());
        ignore (Unix.waitpid [] pid);
        "unknown")
      else (
        Unix.sleepf 0.01;
        wait ())
    | _, Unix.WEXITED 0 -> "pass"
    | _, Unix.WEXITED 127 -> "unknown"
    | _, Unix.WEXITED _ -> "fail"
    | _ -> "unknown"
  in
  wait ()

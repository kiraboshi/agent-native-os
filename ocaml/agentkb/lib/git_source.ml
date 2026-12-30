(** Git source for a library base (SPEC §3.2, K6–K10). Reads the Markdown
    pages under a repository path at one resolved commit with a fixed number
    of Git invocations: [rev-parse --verify <ref>^{commit}], one
    [ls-tree -r -z --long], one [cat-file --batch]. The repository is never
    written: [git -c core.fsmonitor=false] with [GIT_OPTIONAL_LOCKS=0] and
    [GIT_TERMINAL_PROMPT=0].

    Git runs as a blocking subprocess ([Unix.create_process]) with a timeout
    (SIGKILL) and an output cap; stdout and stderr are drained concurrently
    with [Unix.select] so a large stream cannot deadlock. It needs no Eio
    context, so the indexer may call it from any domain. *)

type limits = {
  max_files : int;        (* pages *)
  max_file_bytes : int;   (* per page *)
  max_total_bytes : int;  (* per snapshot *)
  timeout_ms : int;       (* per Git call *)
  max_tree_bytes : int;   (* cap on the ls-tree listing output *)
}

let default_limits =
  {
    max_files = 5000;
    max_file_bytes = 2 * 1024 * 1024;
    max_total_bytes = 64 * 1024 * 1024;
    timeout_ms = 30_000;
    max_tree_bytes = 16 * 1024 * 1024;
  }

type file = {
  path : string;          (* relative to the base's path *)
  content : string;
  content_hash : string;  (* bare sha256 hex of the blob bytes *)
  size_bytes : int;
  git_object : string;    (* blob id *)
}

type skipped = { path : string; reason : string }

type snapshot = {
  revision : string;      (* the resolved commit id *)
  files : file list;
  skipped : skipped list;
  complete : bool;        (* false when a bound truncated the listing *)
}

type run_result = { code : int; stdout : string; stderr : string }

type runner =
  root:string -> args:string list -> input:string option -> timeout_ms:int -> max_bytes:int -> run_result

let git_err msg = Err.make Err.Internal ("knowledge[git]: " ^ msg)

(** Where the git executable is: [$AGENTKB_GIT], else "git" (searched on
    PATH; the systemd unit pins PATH). *)
let git_exe () =
  match (try Some (Sys.getenv "AGENTKB_GIT") with Not_found -> None) with
  | Some p when p <> "" -> p
  | _ -> "git"

(* 5.4: [Unix.environment]/[Unix.execvpe] take an environment array. *)

let env_without names =
  let drop = List.map (fun n -> n ^ "=") names in
  Array.of_list
    (List.filter
       (fun kv -> not (List.exists (fun p -> String.length kv >= String.length p && String.sub kv 0 (String.length p) = p) drop))
       (Array.to_list (Unix.environment ())))

let env_set names kvs =
  let kvs = List.map (fun (k, v) -> (k, v)) kvs in
  let base = Array.to_list (env_without (names @ List.map fst kvs)) in
  Array.of_list (base @ List.map (fun (k, v) -> k ^ "=" ^ v) kvs)

(** Blocking runner: spawn git, feed stdin, drain stdout/stderr, enforce the
    timeout and the stdout cap. *)
let run_git ~root ~args ~input ~timeout_ms ~max_bytes : run_result =
  let exe = git_exe () in
  (* the exe goes first; when it is a bare name it is resolved on PATH *)
  let argv = Array.of_list (exe :: "-c" :: "core.fsmonitor=false" :: "-C" :: root :: args) in
  let env =
    env_set [ "GIT_OPTIONAL_LOCKS"; "GIT_TERMINAL_PROMPT"; "GIT_DIR"; "GIT_WORK_TREE"; "GIT_INDEX_FILE" ]
      [ ("GIT_OPTIONAL_LOCKS", "0"); ("GIT_TERMINAL_PROMPT", "0") ]
  in
  let out_r, out_w = Unix.pipe () in
      let err_r, err_w = Unix.pipe () in
      let input_file =
    match input with
    | Some s when s <> "" ->
        let name = Filename.temp_file "agentkb-git-in" ".txt" in
        let oc = open_out_bin name in
        output_string oc s;
        close_out oc;
        Some name
    | _ -> None
      in
      let in_fd =
    match input_file with
    | Some name -> Unix.openfile name [ Unix.O_RDONLY ] 0
    | None -> Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0
      in
      let child =
    try Unix.create_process_env exe argv env in_fd out_w err_w
    with Unix.Unix_error (e, _, _) ->
      List.iter Unix.close [ out_r; out_w; err_r; err_w; in_fd ];
      raise (Unix.Unix_error (e, "create_process", "git"))
      in
      List.iter Unix.close [ out_w; err_w; in_fd ];
      (match input_file with Some name -> (try Sys.remove name with _ -> ()) | None -> ());
      let out = Buffer.create 4096 in
      let err = Buffer.create 256 in
      let out_eof = ref false in
      let err_eof = ref false in
      let overflow = ref false in
      let timed_out = ref false in
      let deadline = Unix.gettimeofday () +. (float_of_int timeout_ms /. 1000.) in
      let read_out () =
    let tmp = Bytes.create 65536 in
    match Unix.read out_r tmp 0 (Bytes.length tmp) with
    | 0 -> out_eof := true
    | n ->
        if Buffer.length out + n > max_bytes then overflow := true
        else Buffer.add_subbytes out tmp 0 n
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> ()
      in
      let read_err () =
    let tmp = Bytes.create 4096 in
    match Unix.read err_r tmp 0 (Bytes.length tmp) with
    | 0 -> err_eof := true
    | n -> if Buffer.length err < 4096 then Buffer.add_subbytes err tmp 0 n
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> ()
      in
      while (not !out_eof) || (not !err_eof) do
    if !overflow || !timed_out then (
      (try Unix.kill child Sys.sigkill with Unix.Unix_error _ -> ());
      out_eof := true;
      err_eof := true)
    else
      let now = Unix.gettimeofday () in
      if now >= deadline then timed_out := true
      else
        let timeout = min 0.05 (deadline -. now) in
        let rfds = (if !out_eof then [] else [ out_r ]) @ if !err_eof then [] else [ err_r ] in
        (* only wait for writability while bytes remain to send *)
        let wfds = [] in
        (try
           let ready_r, ready_w, _ = Unix.select rfds wfds [] timeout in
           if List.mem out_r ready_r then read_out ();
           if List.mem err_r ready_r then read_err ();
           ignore ready_w
         with Unix.Unix_error (Unix.EINTR, _, _) -> ())
      done;

      (try Unix.close out_r with Unix.Unix_error _ -> ());
      (try Unix.close err_r with Unix.Unix_error _ -> ());
      let _, status =
    try Unix.waitpid [] child
    with Unix.Unix_error (Unix.ECHILD, _, _) -> (child, Unix.WEXITED 1)
      in
      let stderr = Buffer.contents err in
      if !overflow then
        { code = 1; stdout = ""; stderr = Printf.sprintf "output exceeded %d bytes" max_bytes }
      else if !timed_out then
        {
          code = 124;
          stdout = "";
          stderr = Printf.sprintf "git %s timed out after %d ms" (List.hd args) timeout_ms;
        }
      else
        let code =
          match status with
          | Unix.WEXITED c -> c
          | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> 124
        in
        { code; stdout = Buffer.contents out; stderr }

let first_line s =
  match String.index_opt s '\n' with Some i -> String.sub s 0 i | None -> s

let is_hex_id s =
  let n = String.length s in
  (n = 40 || n = 64) && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) s

let ref_chars = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '.' | '_' | '/' | '@' | '{' | '}' | '^' | '~' | '-' -> true
  | _ -> false

let valid_ref (r : string) : bool =
  let n = String.length r in
  n >= 1 && n <= 200 && r.[0] <> '-' && String.for_all ref_chars r

(** Resolve [ref] to a commit id in [root]. *)
let resolve_revision ?(limits = default_limits) ?(run = run_git) ~root (ref_ : string) : (string, Err.t) result =
  if not (valid_ref ref_) then Error (git_err (Printf.sprintf "ref %S is not an acceptable Git ref" ref_))
  else
    let r = run ~root ~args:[ "rev-parse"; "--verify"; "--quiet"; ref_ ^ "^{commit}" ] ~input:None ~timeout_ms:limits.timeout_ms ~max_bytes:4096 in
    let rev = String.trim r.stdout in
    if r.code = 0 && is_hex_id rev then Ok rev
    else
      Error
        (git_err
           (Printf.sprintf "ref %S does not resolve to a commit in %s%s" ref_ root
              (if r.stderr = "" then "" else Printf.sprintf " (%s)" (String.trim (first_line r.stderr)))))

(** The default branch rule (K8): [origin/HEAD]'s branch when it exists
    locally, else [HEAD]. Returns a ref name ("origin/HEAD" or "HEAD"). *)
let default_ref ?(limits = default_limits) ?(run = run_git) ~root () : string =
  let r = run ~root ~args:[ "rev-parse"; "--verify"; "--quiet"; "refs/remotes/origin/HEAD" ] ~input:None ~timeout_ms:limits.timeout_ms ~max_bytes:4096 in
  let rev = String.trim r.stdout in
  if r.code = 0 && String.length rev > 0 && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) rev then
    "origin/HEAD"
  else "HEAD"

(** Resolve the library's ref: [ref] when given, else [default_ref]. *)
let resolve_ref ?(limits = default_limits) ?(run = run_git) ~root (ref_ : string option) : (string * string, Err.t) result =
  let r = match ref_ with Some r -> r | None -> default_ref ~limits ~run ~root () in
  match resolve_revision ~limits ~run ~root r with
  | Ok rev -> Ok (r, rev)
  | Error e -> Error e

(** The cheapest freshness check (K9): the commit id of [ref] (default rule
    when [None]), or [None] when it does not resolve. One Git call. *)
let current_revision ?(limits = default_limits) ?(run = run_git) ~root (ref_ : string option) : string option =
  let r = match ref_ with Some r -> r | None -> default_ref ~limits ~run ~root () in
  match resolve_revision ~limits ~run ~root r with Ok rev -> Some rev | Error _ -> None

let normalize_root (path : string) : string =
  let n = String.length path in
  let a = ref 0 and b = ref n in
  while !a < !b && path.[!a] = '/' do incr a done;
  while !b > !a && path.[!b - 1] = '/' do decr b done;
  String.sub path !a (!b - !a)

let is_markdown (p : string) : bool =
  let lower = String.lowercase_ascii p in
  Filename.check_suffix lower ".md" || Filename.check_suffix lower ".markdown"

type tree_entry = { mode : string; obj : string; size : int; path : string }

let parse_tree (out : string) : tree_entry list =
  let records = String.split_on_char '\000' out in
  List.filter_map
    (fun rec_ ->
      if rec_ = "" then None
      else
        match String.index_opt rec_ '\t' with
        | None -> None
        | Some tab ->
            let meta = String.sub rec_ 0 tab in
            let path = String.sub rec_ (tab + 1) (String.length rec_ - tab - 1) in
            let fields = List.filter (fun s -> s <> "") (String.split_on_char ' ' meta) in
            (match fields with
            | [ mode; typ; obj; size ] when typ = "blob" && mode <> "" && obj <> "" ->
                let size = match int_of_string_opt size with Some s -> s | None -> 0 in
                Some { mode; obj; size; path }
            | _ -> None))
    records

(** Read every Markdown page under [path] at [revision] (a commit id). *)
let read_snapshot ?(limits = default_limits) ?(run = run_git) ~root ~revision (path : string) : (snapshot, Err.t) result =
  if not (is_hex_id revision) then Error (git_err (Printf.sprintf "revision %S is not a commit id" revision))
  else
    let root_path = normalize_root path in
    let short = String.sub revision 0 (min 12 (String.length revision)) in
    let tree =
      run ~root
        ~args:[ "ls-tree"; "-r"; "-z"; "--long"; revision; "--"; (if root_path = "" then "." else root_path ^ "/") ]
        ~input:None ~timeout_ms:limits.timeout_ms ~max_bytes:limits.max_tree_bytes
    in
    if tree.code <> 0 then
      Error (git_err (Printf.sprintf "listing %s at %s failed: %s" (if root_path = "" then "." else root_path) short (String.trim (first_line tree.stderr))))
    else
      let skipped = ref [] in
      let complete = ref true in
      let wanted = ref [] in
      let total = ref 0 in
      List.iter
        (fun (e : tree_entry) ->
          if is_markdown e.path then (
            let prefix = root_path ^ "/" in
            let relative =
              if root_path <> "" && String.length e.path > String.length prefix && String.sub e.path 0 (String.length prefix) = prefix then
                String.sub e.path (String.length prefix) (String.length e.path - String.length prefix)
              else e.path
            in
            if e.mode = "120000" then skipped := { path = relative; reason = "symlink" } :: !skipped
            else if e.size > limits.max_file_bytes then
              skipped := { path = relative; reason = Printf.sprintf "larger than %d bytes" limits.max_file_bytes } :: !skipped
            else if List.length !wanted >= limits.max_files || !total + e.size > limits.max_total_bytes then (
              complete := false;
              skipped := { path = relative; reason = "snapshot bound reached" } :: !skipped)
            else (
              total := !total + e.size;
              wanted := { e with path = relative } :: !wanted)))
        (parse_tree tree.stdout);
      let wanted = List.rev !wanted in
      let skipped = List.rev !skipped in
      if wanted = [] then Ok { revision; files = []; skipped; complete = !complete }
      else
        let input = String.concat "\n" (List.map (fun (e : tree_entry) -> e.obj) wanted) ^ "\n" in
        let batch =
          run ~root ~args:[ "cat-file"; "--batch" ] ~input:(Some input) ~timeout_ms:limits.timeout_ms
            ~max_bytes:(!total + (List.length wanted * 128) + 1024)
        in
        if batch.code <> 0 then
          Error (git_err (Printf.sprintf "reading blobs at %s failed: %s" short (String.trim (first_line batch.stderr))))
        else
          let out = batch.stdout in
          let len = String.length out in
          let offset = ref 0 in
          let files = ref [] in
          let failure = ref None in
          List.iter
            (fun (e : tree_entry) ->
              if !failure = None then
                match String.index_from_opt out !offset '\n' with
                | None -> failure := Some (Printf.sprintf "blob stream ended early at %s" e.path)
                | Some nl ->
                    let header = String.split_on_char ' ' (String.sub out !offset (nl - !offset)) in
                    (match header with
                    | obj :: typ :: size :: _ when obj = e.obj && typ = "blob" -> (
                        match int_of_string_opt size with
                        | None -> failure := Some (Printf.sprintf "bad blob size for %s" e.path)
                        | Some size ->
                            if nl + 1 + size > len then failure := Some (Printf.sprintf "blob stream ended early at %s" e.path)
                            else (
                              let body = String.sub out (nl + 1) size in
                              files :=
                                {
                                  path = e.path;
                                  content = body;
                                  content_hash = Content_address.digest_bytes body;
                                  size_bytes = size;
                                  git_object = e.obj;
                                }
                                :: !files;
                              offset := nl + 1 + size + 1))
                    | _ -> failure := Some (Printf.sprintf "unexpected blob header for %s: %s" e.path (String.concat " " header))))
            wanted;
          match !failure with
          | Some m -> Error (git_err m)
          | None -> Ok { revision; files = List.rev !files; skipped; complete = !complete }

(** [snapshot ~root ~ref ~path]: resolve the ref (default branch rule when
    [ref] is [None]) and read the Markdown pages at that commit. Three Git
    calls in total. *)
let snapshot ?(limits = default_limits) ?(run = run_git) ~root ?ref_ ~path () : (snapshot, Err.t) result =
  match resolve_ref ~limits ~run ~root ref_ with
  | Error e -> Error e
  | Ok (_, revision) -> read_snapshot ~limits ~run ~root ~revision path

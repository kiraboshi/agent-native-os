(** Classic-BPF seccomp program for bwrap --seccomp (Python cell_seccomp parity). *)

let audit_arch_x86_64 = 0xC000003EL
let audit_arch_aarch64 = 0xC00000B7L
let seccomp_ret_allow = 0x7FFF0000L
let seccomp_ret_errno = 0x00050000L
let seccomp_ret_kill_process = 0x80000000L

let machine () =
  match Sys.getenv_opt "AGENTCTL_ARCH" with
  | Some m when m <> "" -> String.lowercase_ascii m
  | _ ->
      (try
         let ic = Unix.open_process_in "uname -m" in
         let line = input_line ic in
         ignore (Unix.close_process_in ic);
         String.lowercase_ascii (String.trim line)
       with _ -> "x86_64")

let arch () = match machine () with "aarch64" | "arm64" -> audit_arch_aarch64 | _ -> audit_arch_x86_64

let nr_table arch =
  if arch = audit_arch_aarch64 then
    [ ("unshare", 97L); ("mount", 40L); ("umount2", 39L); ("pivot_root", 41L); ("setns", 268L); ("chroot", 51L); ("clone3", 435L); ("clone", 220L) ]
  else
    [ ("unshare", 272L); ("mount", 165L); ("umount2", 166L); ("pivot_root", 155L); ("setns", 308L); ("chroot", 161L); ("clone3", 435L); ("clone", 56L) ]

let ld_w_abs = 0x20
let jeq_k = 0x15
let ret_k = 0x06

let insn code k jt jf =
  let b = Bytes.create 8 in
  Bytes.set_uint16_le b 0 code;
  Bytes.set_uint8 b 2 jt;
  Bytes.set_uint8 b 3 jf;
  Bytes.set_int32_le b 4 (Int32.of_int k);
  b

let build_program ?(blocked_errno = 1) ?arch_val () =
  let arch = match arch_val with Some a -> a | None -> arch () in
  let nr = nr_table arch in
  let get name = List.assoc name nr in
  let out = Buffer.create 256 in
  let add code k jt jf = Buffer.add_bytes out (insn code k jt jf) in
  add ld_w_abs 4 0 0;
  add jeq_k (Int64.to_int arch) 1 0;
  add ret_k (Int64.to_int seccomp_ret_kill_process) 0 0;
  add ld_w_abs 0 0 0;
  List.iter
    (fun name ->
      add jeq_k (Int64.to_int (get name)) 0 1;
      add ret_k (Int64.to_int (Int64.logor seccomp_ret_errno (Int64.of_int blocked_errno))) 0 0)
    [ "unshare"; "mount"; "umount2"; "pivot_root"; "setns"; "chroot" ];
  add jeq_k (Int64.to_int (get "clone3")) 0 1;
  add ret_k (Int64.to_int (Int64.logor seccomp_ret_errno 38L)) 0 0;
  add ret_k (Int64.to_int seccomp_ret_allow) 0 0;
  Buffer.contents out

let write_program path =
  let data = build_program () in
  let oc = open_out_bin path in
  output_string oc data;
  close_out oc;
  String.length data

let open_fd path =
  try
    ignore (write_program path);
    let fd = Unix.openfile path [ Unix.O_RDONLY ] 0 in
    Unix.clear_close_on_exec fd;
    Some fd
  with _ -> None

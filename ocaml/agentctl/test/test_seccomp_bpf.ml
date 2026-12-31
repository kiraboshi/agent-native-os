let check b msg = if not b then failwith msg
let hex s =
  let b = Buffer.create (String.length s * 2) in
  String.iter (fun c -> Buffer.add_string b (Printf.sprintf "%02x" (Char.code c))) s;
  Buffer.contents b

let () =
  let d = Seccomp_bpf.build_program ~arch_val:Seccomp_bpf.audit_arch_x86_64 () in
  check (String.length d = 152) "len";
  check (String.length d mod 8 = 0) "insn size";
  check (Seccomp_bpf.write_program (Filename.temp_file "bpf-" "") > 0) "write";
  print_endline ("ok - seccomp bpf " ^ String.sub (hex d) 0 16);
  print_endline "ok - seccomp bpf program"

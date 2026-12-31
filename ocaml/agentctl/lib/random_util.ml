(** Seeded random helpers (Python secrets.token_hex parity). *)

let seeded = ref false

let ensure_seeded () =
  if not !seeded then (
    seeded := true;
    try
      let ic = open_in_bin "/dev/urandom" in
      let b = Bytes.create 16 in
      really_input ic b 0 16;
      close_in ic;
      Random.full_init (Array.init 16 (fun i -> Char.code (Bytes.get b i)))
    with _ -> Random.self_init ())

let hex4 () =
  ensure_seeded ();
  let a = Random.bits () land 0xffff and b = Random.bits () land 0xffff in
  Printf.sprintf "%04x%04x" a b

let hex_bytes n =
  ensure_seeded ();
  let b = Buffer.create (n * 2) in
  let rec go i =
    if i <= 0 then ()
    else (
      let v = Random.bits () land 0xff in
      Buffer.add_string b (Printf.sprintf "%02x" v);
      go (i - 1))
  in
  go n;
  Buffer.contents b

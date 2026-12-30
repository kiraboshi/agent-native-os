let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_gc () =
  check (Cell_gc_contract.reason ~expires_at:(Some "2026-01-01") ~now:"2026-01-02" ~status:"active" = Some "ttl_expired") "ttl";
  check (Cell_gc_contract.reason ~expires_at:None ~now:"2026" ~status:"bootstrap_failed" = Some "bootstrap_failed") "bootstrap";
  let r = Cell_gc_contract.gc_response ~apply:false ~reaps:[] in
  check (Json_util.bool_default "dry_run" r false) "dry";
  let i = Cell_gc_contract.init_spec_response ~path:"/c" in
  check (Json_util.string_default "spec" i "" = "/c") "init";
  check (Cell_gc_contract.default_spec_name = "cell.toml") "default"

let () = test_gc (); print_endline "ok - cell gc contract"

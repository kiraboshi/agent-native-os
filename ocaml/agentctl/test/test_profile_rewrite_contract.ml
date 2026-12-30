let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_profile () =
  let r = Profile_rewrite_contract.rewrite ~text:"baseURL: old\napiKeyEnv: OLD\n" ~gateway:None ~provider:"p" ~port:9 in
  check (String.length r > 0) "rewrite";
  check (Profile_rewrite_contract.base_url ~gateway:(Some "http://g") ~provider:"p" ~port:9 = "http://g/p/p") "gateway";
  check (Profile_rewrite_contract.profile_patch_path ~cell_dir:"/c" ~profile:"x" = "/c/dsh-home/profiles/x/cordis.patch.yml") "path";
  check (Profile_rewrite_contract.quota_key_path ~cell_dir:"/c" = "/c/dsh-home/quota-key.txt") "key";
  check (Profile_rewrite_contract.api_key_env = "CELL_QUOTA_KEY") "env"

let () = test_profile (); print_endline "ok - profile rewrite contract"

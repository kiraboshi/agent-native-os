let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_surface () =
  check (Cli_surface.valid_cell_action "comms") "valid";
  check (not (Cli_surface.valid_cell_action "bogus")) "invalid";
  check (match Cli_surface.validate_sub ~action:"comms" ~sub:"start" with Ok () -> true | _ -> false) "comms";
  check (match Cli_surface.validate_sub ~action:"dsh" ~sub:"prompt" with Ok () -> true | _ -> false) "dsh";
  check (Cli_surface.validate_sub ~action:"quota" ~sub:"proxy" = Ok ()) "quota proxy";
  check (match Cli_surface.validate_sub ~action:"quota" ~sub:"bad" with Error _ -> true | Ok () -> false) "quota bad";
  check (Cli_surface.validate_sub ~action:"evidence" ~sub:"collect" = Ok ()) "evidence collect";
  check (match Cli_surface.validate_sub ~action:"evidence" ~sub:"bad" with Error _ -> true | Ok () -> false) "evidence bad";
  check (Cli_surface.validate_sub ~action:"mirror" ~sub:"listen" = Ok ()) "mirror listen";
  check (match Cli_surface.validate_sub ~action:"mirror" ~sub:"bad" with Error _ -> true | Ok () -> false) "mirror bad";
  check (Cli_surface.sub_action ~action:"dsh" ~sub2:"init" = Some "init") "sub2";
  check (String.length Cli_surface.help_text > 20) "help"

let () = test_surface (); print_endline "ok - cli surface"

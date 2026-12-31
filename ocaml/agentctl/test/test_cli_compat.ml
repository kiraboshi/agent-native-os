let check b msg = if not b then failwith msg

let () =
  check (Cli_compat.normalize [ "cell"; "audit"; "verify"; "c-12345678" ] = [ "cell"; "audit"; "c-12345678" ]) "audit verify positional";
  check (Cli_compat.normalize [ "cell"; "audit"; "--id"; "c-12345678" ] = [ "cell"; "audit"; "c-12345678" ]) "audit --id";
  check (Cli_compat.normalize [ "--root"; "/r"; "cell"; "show"; "c-12345678" ] = [ "cell"; "show"; "c-12345678"; "--root"; "/r" ]) "global root";
  check (Cli_compat.normalize [ "cell"; "comms"; "start"; "c-12345678" ] = [ "cell"; "comms"; "start"; "c-12345678" ]) "comms start";
  check (Cli_compat.normalize [ "cell"; "comms"; "register"; "c-12345678"; "--name"; "u1" ] = [ "cell"; "comms"; "register"; "c-12345678"; "--name"; "u1" ]) "register name";
  check (Cli_compat.normalize [ "cell"; "quota"; "proxy"; "stop"; "c-12345678" ] = [ "cell"; "quota"; "proxy"; "stop"; "c-12345678" ]) "quota proxy stop";
  check (Cli_compat.normalize [ "cell"; "quota"; "show"; "c-12345678" ] = [ "cell"; "quota"; "show"; "c-12345678" ]) "quota show";
  check (Cli_compat.normalize [ "cell"; "dsh"; "prompt"; "c-12345678"; "--text"; "hi" ] = [ "cell"; "dsh"; "prompt"; "c-12345678"; "--text"; "hi" ]) "dsh prompt";
  check (Cli_compat.normalize [ "cell"; "evidence"; "collect"; "c-12345678" ] = [ "cell"; "evidence"; "c-12345678" ]) "evidence collect";
  check (Cli_compat.normalize [ "cell"; "bridge"; "listen"; "--once" ] = [ "cell"; "bridge"; "listen"; "--once" ]) "bridge listen";
  check (Cli_compat.normalize [ "--json"; "cell"; "list" ] = [ "cell"; "list" ]) "json dropped";
  check (Cli_compat.normalize [ "cell"; "create"; "--spec"; "/tmp/s.toml" ] = [ "cell"; "create"; "--spec"; "/tmp/s.toml" ]) "create spec";
  check (Cli_compat.normalize [ "cell"; "bootstrap"; "c-12345678"; "--only"; "seed,register"; "--skip-online-wait" ] = [ "cell"; "bootstrap"; "c-12345678"; "--only"; "seed,register"; "--skip-online-wait" ]) "bootstrap";
  check (Cli_compat.normalize [ "start"; "--session"; "session-97" ] = [ "session"; "start"; "session-97" ]) "top start";
  check (Cli_compat.normalize [ "status" ] = [ "session"; "status" ]) "top status";
  check (Cli_compat.normalize [ "list" ] = [ "session"; "list" ]) "top list";
  check (Cli_compat.normalize [ "evidence"; "collect"; "--session"; "session-97" ] = [ "evidence"; "session-97" ]) "evidence collect";
  check (Cli_compat.normalize [ "exec"; "--session"; "session-97"; "--timeout"; "5"; "--"; "echo"; "hi" ] = [ "exec"; "session-97"; "echo"; "hi"; "--timeout"; "5" ]) "exec";
  check (Cli_compat.normalize [ "task"; "--session"; "session-97" ] = [ "task"; "session-97" ]) "task";
  check (Cli_compat.normalize [ "host"; "create"; "--id"; "h1"; "--network-policy"; "host" ] = [ "host"; "create"; "h1"; "--network-policy"; "host" ]) "host id";
  check (Cli_compat.normalize [ "host"; "show"; "--id"; "h1" ] = [ "host"; "show"; "h1" ]) "host show";
  check (Cli_compat.normalize [ "approve"; "request"; "--action"; "exec"; "--detail"; "{}"; "--ttl"; "60" ] = [ "approve"; "request"; "exec"; "{}"; "--ttl"; "60" ]) "approve request";
  let n = Cli_compat.normalize [ "--root"; "/tmp/r"; "--host"; "h1"; "list" ] in
  check (List.mem "--root" n && List.mem "/tmp/r/hosts/h1" n) "host root rewrite";
  check (not (List.mem "--host" n)) "host removed";
  print_endline "ok - cli compat"

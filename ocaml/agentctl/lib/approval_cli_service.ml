(** P2 approval CLI request/list/answer helpers. *)

let request ~root ~action ~detail ~ttl ~agent ~session =
  Approval_client_service.request ~root ~action ~detail ~ttl ~agent ~session

let list ~root =
  let sock = Approval_client_service.socket_path root in
  if not (Sys.file_exists sock) then `Assoc [ ("ok", `Bool false); ("error", `String "agentctl: approval controller is not running; start `agentctl approve ui` in the human session") ]
  else
    let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    (try
       Unix.connect fd (Unix.ADDR_UNIX sock);
       let data = "{\"op\":\"list\"}\n" in
       ignore (Unix.write_substring fd data 0 (String.length data));
       let buf = Buffer.create 256 in
       let tmp = Bytes.create 4096 in
       let rec read () = let n = Unix.read fd tmp 0 4096 in if n = 0 then () else (Buffer.add_subbytes buf tmp 0 n; if Buffer.length buf = 0 || Buffer.nth buf (Buffer.length buf - 1) <> '\n' then read ()) in
       read (); Unix.close fd;
       (try Yojson.Safe.from_string (String.trim (Buffer.contents buf)) with _ -> `Assoc [ ("ok", `Bool false); ("error", `String "invalid approval response") ])
     with exn -> (try Unix.close fd with _ -> ()); `Assoc [ ("ok", `Bool false); ("error", `String (Printexc.to_string exn)) ])

let answer ~root ~nonce ~yes =
  let sock = Approval_client_service.socket_path root in
  if not (Sys.file_exists sock) then `Assoc [ ("ok", `Bool false); ("error", `String "agentctl: approval controller is not running; start `agentctl approve ui` in the human session") ]
  else
    let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    (try
       Unix.connect fd (Unix.ADDR_UNIX sock);
       let msg = `Assoc [ ("op", `String "answer"); ("nonce", `String nonce); ("yes", `Bool yes) ] in
       let data = Yojson.Safe.to_string msg ^ "\n" in
       ignore (Unix.write_substring fd data 0 (String.length data));
       let buf = Buffer.create 256 in
       let tmp = Bytes.create 4096 in
       let rec read () = let n = Unix.read fd tmp 0 4096 in if n = 0 then () else (Buffer.add_subbytes buf tmp 0 n; if Buffer.length buf = 0 || Buffer.nth buf (Buffer.length buf - 1) <> '\n' then read ()) in
       read (); Unix.close fd;
       (try Yojson.Safe.from_string (String.trim (Buffer.contents buf)) with _ -> `Assoc [ ("ok", `Bool false); ("error", `String "invalid approval response") ])
     with exn -> (try Unix.close fd with _ -> ()); `Assoc [ ("ok", `Bool false); ("error", `String (Printexc.to_string exn)) ])

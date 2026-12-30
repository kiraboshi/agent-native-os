(** P2 approval broker socket client and CLI request/list/answer helpers. *)

let runtime_dir root = Filename.concat root "runtime"
let socket_path root =
  let digest = Digest.to_hex (Digest.string (runtime_dir root)) in
  Filename.concat "/tmp" ("agentctl-approval-" ^ String.sub digest 0 16 ^ ".sock")

let request ~root ~action ~detail ~ttl ~agent ~session =
  if action = "" || detail = "" then `Assoc [ ("ok", `Bool false); ("error", `String "action and detail are required") ]
  else
    let sock = socket_path root in
    if not (Sys.file_exists sock) then `Assoc [ ("ok", `Bool false); ("error", `String "agentctl: approval controller is not running; start `agentctl approve ui` in the human session") ]
    else
      let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
      (try
         Unix.connect fd (Unix.ADDR_UNIX sock);
         let ttl = max 1 (min ttl 3600) in
         let msg = `Assoc [ ("op", `String "request"); ("action", `String action); ("detail", `String detail); ("ttl", `Int ttl); ("agent", `String (if agent = "" then "agent" else agent)); ("session", match session with Some s -> `String s | None -> `Null) ] in
         let data = Yojson.Safe.to_string msg ^ "\n" in
         ignore (Unix.write_substring fd data 0 (String.length data));
         let buf = Buffer.create 256 in
         let tmp = Bytes.create 4096 in
         let rec read () =
           let n = Unix.read fd tmp 0 4096 in
           if n = 0 then () else (Buffer.add_subbytes buf tmp 0 n; if Buffer.length buf = 0 || Buffer.nth buf (Buffer.length buf - 1) <> '\n' then read ())
         in
         read ();
         Unix.close fd;
         (try Yojson.Safe.from_string (String.trim (Buffer.contents buf)) with _ -> `Assoc [ ("ok", `Bool false); ("error", `String "invalid approval response") ])
       with exn -> (try Unix.close fd with _ -> ()); `Assoc [ ("ok", `Bool false); ("error", `String (Printexc.to_string exn)) ])

let list ~root = request ~root ~action:"" ~detail:"" ~ttl:0 ~agent:"" ~session:None

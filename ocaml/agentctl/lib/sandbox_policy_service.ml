(** Sandbox policy document (sandbox/config.py parity) for display sessions. *)

let kinds = [ "display"; "qemu"; "unkernel" ]
let tiers = [ "same-uid"; "service-account"; "wasm"; "vm" ]
let network_modes = [ "none"; "isolated"; "host"; "egress" ]
let mount_modes = [ "ro"; "rw" ]

let system_host_roots =
  [
    "/bin"; "/sbin"; "/usr"; "/lib"; "/lib32"; "/lib64"; "/libx32"; "/etc"; "/boot";
    "/dev"; "/proc"; "/sys"; "/run"; "/var"; "/opt"; "/nix";
  ]

let user_private_suffixes =
  [
    "/.config"; "/.local"; "/.ssh"; "/.gnupg"; "/.aws"; "/.kube"; "/.dsh"; "/.cache";
    "/.npm"; "/.pnpm-store"; "/.cargo"; "/.rustup"; "/.mozilla"; "/.thunderbird"; "/.pki";
  ]

let norm_abs path =
  let parts = String.split_on_char '/' path in
  let rec go acc = function
    | [] -> List.rev acc
    | "" :: rest | "." :: rest -> go acc rest
    | ".." :: rest -> go (match acc with _ :: tl -> tl | [] -> []) rest
    | seg :: rest -> go (seg :: acc) rest
  in
  let p = "/" ^ String.concat "/" (go [] parts) in
  if p = "/" then "/" else p

let starts_with ~prefix s = String.length s >= String.length prefix && String.sub s 0 (String.length prefix) = prefix

let is_system_host_path host =
  let norm = norm_abs (if String.length host > 0 && host.[0] = '/' then host else Filename.concat (Sys.getcwd ()) host) in
  let under root = norm = root || starts_with ~prefix:(root ^ "/") norm in
  List.exists under system_host_roots
  ||
  let contains_marker suffix =
    let marker = suffix ^ "/" in
    let n = String.length norm and m = String.length marker in
    let rec scan i =
      if i + m > n then false
      else if String.sub norm i m = marker then true
      else scan (i + 1)
    in
    scan 0
  in
  List.exists (fun suffix -> norm = suffix || starts_with ~prefix:(suffix ^ "/") norm || contains_marker suffix) user_private_suffixes

let default_resources = [ ("memory_mb", `Int 4096); ("cpus", `Int 2); ("pids", `Int 1024); ("disk_mb", `Null) ]

let default_display ~network_mode =
  `Assoc
    [
      ("kind", `String "display");
      ("tier", `String "same-uid");
      ("image", `Null);
      ("cpus", `Int 2);
      ("memory_mb", `Int 4096);
      ("resources", `Assoc default_resources);
      ("mounts", `List []);
      ("network", `Assoc [ ("mode", `String network_mode); ("allow", `List []) ]);
      ("ports", `List []);
      ("env", `Assoc []);
      ("name", `String "sandbox");
    ]

let network_mode_for ~host_policy ~resolved_network =
  if host_policy = "egress" && resolved_network = "isolated" then "egress" else resolved_network

let mounts_of_fs_grants fs_grants =
  List.map (fun (mode, path) -> `Assoc [ ("host", `String path); ("guest", `String path); ("mode", `String mode) ]) fs_grants

let validate (j : Yojson.Safe.t) : (Yojson.Safe.t, string) result =
  match j with
  | `Assoc fields ->
      let get k = List.assoc_opt k fields in
      let kind = match get "kind" with Some (`String s) -> s | _ -> "" in
      let tier = match get "tier" with Some (`String s) -> s | _ -> "" in
      if not (List.mem kind kinds) then Error (Printf.sprintf "kind must be one of %s" (String.concat ", " kinds))
      else if not (List.mem tier tiers) then Error (Printf.sprintf "tier must be one of %s" (String.concat ", " tiers))
      else
        let network = match get "network" with Some (`Assoc n) -> n | _ -> [] in
        let mode = match List.assoc_opt "mode" network with Some (`String s) -> (if s = "loopback" then "isolated" else s) | _ -> "none" in
        if not (List.mem mode network_modes) then Error (Printf.sprintf "network.mode must be one of %s" (String.concat ", " network_modes))
        else
          let resources =
            match get "resources" with
            | Some (`Assoc r) -> r
            | _ ->
                let mb = match get "memory_mb" with Some (`Int i) -> i | _ -> 512 in
                let cpus = match get "cpus" with Some (`Int i) -> i | _ -> 1 in
                [ ("memory_mb", `Int mb); ("cpus", `Int cpus); ("pids", `Int 1024); ("disk_mb", `Null) ]
          in
          let rint k d = match List.assoc_opt k resources with Some (`Int i) -> i | _ -> d in
          let rmem = rint "memory_mb" 512 and rcpus = rint "cpus" 1 and rpids = rint "pids" 1024 in
          let rdisk = match List.assoc_opt "disk_mb" resources with Some (`Int i) -> Some i | _ -> None in
          if rmem < 64 then Error "resources.memory_mb must be >= 64"
          else if rcpus < 1 || rcpus > 16 then Error "resources.cpus must be 1..16"
          else if rpids < 1 then Error "resources.pids must be >= 1"
          else if (match rdisk with Some d -> d < 1 | None -> false) then Error "resources.disk_mb must be >= 1"
          else
            let mounts = match get "mounts" with Some (`List xs) -> xs | _ -> [] in
            let rec check_mounts = function
              | [] -> Ok ()
              | `Assoc m :: rest ->
                  let mm = match List.assoc_opt "mode" m with Some (`String s) -> s | _ -> "rw" in
                  let host = match List.assoc_opt "host" m with Some (`String s) -> s | _ -> "" in
                  if not (List.mem mm mount_modes) then Error (Printf.sprintf "mount mode must be one of %s" (String.concat ", " mount_modes))
                  else if mm = "rw" && is_system_host_path host then
                    Error (Printf.sprintf "refusing read-write mount of host system tree %S: the guest has its own system; mount a data workspace or a fresh Nix-built install instead (ro is allowed for reading)" host)
                  else check_mounts rest
              | _ :: rest -> check_mounts rest
            in
            (match check_mounts mounts with
            | Error e -> Error e
            | Ok () ->
                let ports = match get "ports" with Some (`List xs) -> xs | _ -> [] in
                let bad_port p =
                  match p with
                  | `Assoc pf ->
                      let pi k = match List.assoc_opt k pf with Some (`Int i) -> i | _ -> 0 in
                      let ph = pi "host" and pg = pi "guest" in
                      not (ph >= 1 && ph <= 65535 && pg >= 1 && pg <= 65535)
                  | _ -> true
                in
                if List.exists bad_port ports then Error (Printf.sprintf "port out of range: %s" (Yojson.Safe.to_string j))
                else
                  (* normalise: alias + resources propagation *)
                  let resources = List.map (fun (k, v) -> (k, v)) resources in
                  let resources = List.remove_assoc "memory_mb" resources in
                  let resources = ("memory_mb", `Int rmem) :: List.remove_assoc "memory_mb" resources in
                  let resources = ("cpus", `Int rcpus) :: List.remove_assoc "cpus" resources in
                  let resources = ("pids", `Int rpids) :: List.remove_assoc "pids" resources in
                  let resources = ("disk_mb", match rdisk with Some d -> `Int d | None -> `Null) :: List.remove_assoc "disk_mb" resources in
                  let network = ("mode", `String mode) :: List.remove_assoc "mode" network in
                  let out =
                    ("resources", `Assoc resources) :: ("network", `Assoc network) :: ("memory_mb", `Int rmem) :: ("cpus", `Int rcpus)
                    :: List.remove_assoc "resources" (List.remove_assoc "network" (List.remove_assoc "memory_mb" (List.remove_assoc "cpus" fields)))
                  in
                  Ok (`Assoc out))
  | _ -> Error "policy must be an object"

let parse_file path =
  match State_store.read_file path with
  | None -> Error (Printf.sprintf "agentctl: invalid sandbox policy: cannot read %s" path)
  | Some text -> (
      match Yojson.Safe.from_string text with
      | exception _ -> Error (Printf.sprintf "agentctl: invalid sandbox policy: invalid JSON in %s" path)
      | j -> (match validate j with Error e -> Error ("agentctl: invalid sandbox policy: " ^ e) | Ok j -> Ok j))

(** Build the policy recorded on a session create (Python _load_sandbox_policy). *)
let load ~host_policy ~resolved_network ~fs_grants ~sandbox_config =
  match sandbox_config with
  | Some path -> parse_file path
  | None ->
      let mode = network_mode_for ~host_policy ~resolved_network in
      let base = default_display ~network_mode:mode in
      let mounts = mounts_of_fs_grants fs_grants in
      let j =
        match base with
        | `Assoc f -> `Assoc (("mounts", `List mounts) :: List.remove_assoc "mounts" f)
        | _ -> base
      in
      Ok j

(** Fold policy mounts into fs_grants (dedup by mode+guest, absolute guests). *)
let fold_mounts ~fs_grants policy =
  let have = Hashtbl.create 8 in
  let pairs =
    List.filter_map
      (fun g ->
        match g with
        | `Assoc f ->
            let mode = match List.assoc_opt "mode" f with Some (`String s) -> s | _ -> "rw" in
            let path = match List.assoc_opt "path" f with Some (`String s) -> s | _ -> "" in
            Hashtbl.replace have (mode, path) ();
            Some (mode, path)
        | _ -> None)
      fs_grants
  in
  let acc = ref (List.rev pairs) in
  (match Json_util.member "mounts" policy with
  | Some (`List xs) ->
      List.iter
        (fun m ->
          match m with
          | `Assoc mf ->
              let mode = match List.assoc_opt "mode" mf with Some (`String s) -> s | _ -> "rw" in
              let guest = match List.assoc_opt "guest" mf with Some (`String s) -> s | _ -> "" in
              if String.length guest > 0 && guest.[0] = '/' && not (Hashtbl.mem have (mode, guest)) then (
                Hashtbl.replace have (mode, guest) ();
                acc := (mode, guest) :: !acc)
          | _ -> ())
        xs
  | _ -> ());
  List.map (fun (mode, path) -> `Assoc [ ("mode", `String mode); ("path", `String path) ]) (List.rev !acc)

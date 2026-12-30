(** Pure sandbox grant normalization and validation. *)

type fs_grant = { mode : string; path : string }

let normalize_path path =
  let parts = String.split_on_char '/' path |> List.filter (fun p -> p <> "" && p <> ".") in
  let rec reduce acc = function
    | [] -> List.rev acc
    | ".." :: rest -> (match acc with _ :: tl -> reduce tl rest | [] -> reduce [] rest)
    | p :: rest -> reduce (p :: acc) rest
  in
  "/" ^ String.concat "/" (reduce [] parts)

let parse_fs_grant item =
  match String.index_opt item ':' with
  | None -> Error (Printf.sprintf "agentctl: --fs-grant expects ro:/abs or rw:/abs, got %S" item)
  | Some i ->
      let mode = String.sub item 0 i in
      let path = String.sub item (i + 1) (String.length item - i - 1) in
      if (mode = "ro" || mode = "rw") && String.length path > 0 && path.[0] = '/' then
        Ok { mode; path = normalize_path path }
      else Error (Printf.sprintf "agentctl: --fs-grant expects ro:/abs or rw:/abs, got %S" item)

let parse_device_grant path =
  if String.length path > 0 && path.[0] = '/' then Ok (normalize_path path)
  else Error "agentctl: --device-grant expects an absolute path"

let parse_fs_grants items =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | x :: xs -> (match parse_fs_grant x with Ok g -> go (g :: acc) xs | Error e -> Error e)
  in
  go [] items

let parse_device_grants items =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | x :: xs -> (match parse_device_grant x with Ok p -> go (p :: acc) xs | Error e -> Error e)
  in
  go [] items

let fs_grant_json g = `Assoc [ ("mode", `String g.mode); ("path", `String g.path) ]

let fs_grants_json grants = `List (List.map fs_grant_json grants)

let add_policy_mounts grants ~(mounts : (string * string) list) =
  let have = List.map (fun g -> (g.mode, g.path)) grants in
  List.fold_left
    (fun acc (mode, guest) ->
      if List.mem (mode, guest) have || (String.length guest = 0 || guest.[0] <> '/') then acc
      else { mode; path = guest } :: acc)
    grants mounts
  |> List.rev

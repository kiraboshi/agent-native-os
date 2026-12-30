(** Pure session/host audit command views. *)

let verify_all results =
  `Assoc [ ("results", `List results); ("ok", `Bool (List.for_all (fun r -> Json_util.bool_default "ok" r false) results)) ]

let tail_filter ~agent lines =
  match agent with
  | None -> lines
  | Some wanted ->
      List.filter
        (fun line ->
          match Yojson.Safe.from_string line with
          | `Assoc f ->
              let id = match List.assoc_opt "agent_id" f with Some (`String s) -> s | _ -> "" in
              let actor = match List.assoc_opt "actor" f with Some (`String s) -> s | _ -> "" in
              id = wanted || actor = wanted
          | _ -> false
          | exception Yojson.Json_error _ -> false)
        lines

let tail_lines ~path ~n ~agent =
  let lines = Audit.read_lines path in
  let lines = tail_filter ~agent lines in
  let len = List.length lines in
  List.filteri (fun i _ -> i >= max 0 (len - n)) lines

let tail_output ~path ~n ~agent = tail_lines ~path ~n ~agent |> List.map print_endline

let verify_response ~path = Audit.verify_chain path

(** Pure helpers for the session demo flow (Python agentctl demo parity). *)

let window_point ~(g : Yojson.Safe.t) key =
  let dpr = match Json_util.member "dpr" g with Some (`Float f) -> f | Some (`Int i) -> float_of_int i | _ -> 1.0 in
  let off = match Json_util.member "offset" g with Some (`Float f) -> f | Some (`Int i) -> float_of_int i | _ -> 0.0 in
  let pt = match Json_util.member key g with Some v -> v | None -> `Assoc [] in
  let x = match Json_util.member "x" pt with Some (`Float f) -> f | Some (`Int i) -> float_of_int i | _ -> 0.0 in
  let y = match Json_util.member "y" pt with Some (`Float f) -> f | Some (`Int i) -> float_of_int i | _ -> 0.0 in
  (x *. dpr, (y +. off) *. dpr)

let re_escape s =
  let b = Buffer.create (String.length s * 2) in
  String.iter (fun c -> if String.contains "\\^$.*+?()[]{}|" c then Buffer.add_char b '\\'; Buffer.add_char b c) s;
  Buffer.contents b

let tree_token ~tree ~snapshot ~role ~name =
  match snapshot with
  | None | Some "" -> None
  | Some snap ->
      let pat = Str.regexp ("\\[\\([0-9]+\\)\\].*?" ^ re_escape role ^ " \"" ^ re_escape name ^ "\"") in
      let rec scan lines =
        match lines with
        | [] -> None
        | line :: rest ->
            (try
               ignore (Str.search_forward pat line 0);
               Some (snap ^ ":" ^ Str.matched_group 1 line)
             with Not_found -> scan rest)
      in
      scan (String.split_on_char '\n' tree)

let tree_bounds ~tree ~role ~name =
  let pat = Str.regexp ("\\[\\([0-9]+\\)\\].*?" ^ re_escape role ^ " \"" ^ re_escape name ^ "\".*?@(\\([0-9]+\\),\\([0-9]+\\))") in
  let rec scan lines =
    match lines with
    | [] -> None
    | line :: rest ->
        (try
           ignore (Str.search_forward pat line 0);
           Some (float_of_string (Str.matched_group 2 line), float_of_string (Str.matched_group 3 line))
         with Not_found -> scan rest)
  in
  scan (String.split_on_char '\n' tree)

let geometry_json (g : Yojson.Safe.t) =
  if g = `Assoc [] then `Null else g

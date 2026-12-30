(** YAML loading for Agent System DSL manifests (port of src/load.js).
    Parses with the OCaml [yaml] library (libyaml), keeps YAML-resolved
    scalars, and reports duplicate mapping keys as [E_DUPLICATE_KEY]. *)

let make_error code path message = `Assoc [ ("code", `String code); ("path", `String path); ("message", `String message) ]

let clean msg =
  let buf = Buffer.create (String.length msg) in
  let prev_space = ref false in
  String.iter
    (fun c ->
      if c = ' ' || c = '\t' || c = '\n' || c = '\r' then (
        if not !prev_space then Buffer.add_char buf ' ';
        prev_space := true)
      else (
        Buffer.add_char buf c;
        prev_space := false))
    msg;
  String.trim (Buffer.contents buf)

let sort_errors errs =
  let s k j = match j with `Assoc f -> (match List.assoc_opt k f with Some (`String x) -> x | _ -> "") | _ -> "" in
  List.sort
    (fun a b ->
      let c = String.compare (s "path" a) (s "path" b) in
      if c <> 0 then c
      else
        let c = String.compare (s "code" a) (s "code" b) in
        if c <> 0 then c else String.compare (s "message" a) (s "message" b))
    errs

let resolve_plain_scalar v =
  match v with
  | "" | "~" | "null" | "Null" | "NULL" -> `Null
  | "true" | "True" | "TRUE" -> `Bool true
  | "false" | "False" | "FALSE" -> `Bool false
  | _ ->
      let is_num =
        String.length v > 0
        && (let ok = ref true in
            String.iteri
              (fun i c ->
                if not ((c >= '0' && c <= '9') || c = '-' || c = '+' || c = '.' || c = 'e' || c = 'E') then ok := false;
                if (c = '-' || c = '+') && i > 0 then ok := false)
              v;
            !ok)
      in
      if is_num then
        match int_of_string_opt v with
        | Some i -> `Int i
        | None -> (match float_of_string_opt v with Some f -> `Float f | None -> `String v)
      else `String v

let yaml_to_json (y : Yaml.yaml) errors =
  let rec conv path = function
    | `Scalar s -> if s.Yaml.style = `Plain then resolve_plain_scalar s.Yaml.value else `String s.Yaml.value
    | `Alias name ->
        errors := make_error "E_MANIFEST_PARSE" "" (Printf.sprintf "YAML alias %s is not supported" name) :: !errors;
        `Null
    | `A seq -> `List (List.map (conv path) seq.Yaml.s_members)
    | `O map ->
        let seen = Hashtbl.create 8 in
        let out = ref [] in
        List.iter
          (fun (k, v) ->
            let key =
              match conv path k with
              | `String s -> s
              | `Int i -> string_of_int i
              | `Bool b -> string_of_bool b
              | `Null -> ""
              | _ -> ""
            in
            let kpath = if path = "" then key else path ^ "." ^ key in
            if Hashtbl.mem seen key then
              errors := make_error "E_DUPLICATE_KEY" kpath (Printf.sprintf "duplicate key \"%s\"" key) :: !errors
            else Hashtbl.add seen key ();
            out := (key, conv kpath v) :: !out)
          map.Yaml.m_members;
        `Assoc (List.rev !out)
  in
  conv "" y

let load (text : string) : (Yojson.Safe.t, Yojson.Safe.t list) result =
  match Yaml.yaml_of_string text with
  | Error (`Msg msg) -> Error [ make_error "E_MANIFEST_PARSE" "" ("YAML parse error: " ^ clean msg) ]
  | Ok doc ->
      let errors = ref [] in
      let value = yaml_to_json doc errors in
      if !errors <> [] then Error (sort_errors !errors) else Ok value

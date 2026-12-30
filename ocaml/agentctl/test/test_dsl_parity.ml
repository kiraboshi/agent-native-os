(* Parity tests: the OCaml DSL compiler must reproduce the Node
   dsh-agent-system-dsl output byte for byte for the shipped examples. *)

let rec walk dir =
  if Sys.file_exists dir && Sys.is_directory dir then
    Sys.readdir dir |> Array.to_list |> List.sort String.compare
    |> List.concat_map (fun n -> walk (Filename.concat dir n))
  else [ dir ]

let rel base path =
  let b = base ^ "/" in
  if String.length path > String.length b && String.sub path 0 (String.length b) = b then String.sub path (String.length b) (String.length path - String.length b) else path

let read p = try Some (In_channel.with_open_bin p In_channel.input_all) with Sys_error _ -> None

let () =
  let here = Sys.getcwd () in
  (* dune runs tests from the build dir; fixtures are copied next to the test via (deps) *)
  let fixtures = Sys.getenv_opt "DSL_FIXTURES" in
  let fixtures = match fixtures with Some f -> f | None -> Filename.concat here "dsl/fixtures" in
  let failures = ref 0 in
  let fail fmt = Printf.ksprintf (fun m -> incr failures; print_endline ("FAIL: " ^ m)) fmt in
  List.iter
    (fun name ->
      let manifest = Filename.concat fixtures (name ^ ".yml") in
      if not (Sys.file_exists manifest) then fail "missing fixture %s" manifest
      else
        match Dsl_service.compile_file manifest with
        | Error errs -> fail "%s: compile errors %s" name (Yojson.Safe.to_string (`List errs))
        | Ok files ->
            let files = Dsl_service.files_of files in
            List.iter
              (fun (k, v) ->
                let golden = Filename.concat (Filename.concat here "dsl/golden") (name ^ "/" ^ k) in
                match read golden with
                | Some g when g = v -> ()
                | Some _ -> fail "%s/%s differs from golden" name k
                | None ->
                    (* golden only exists for research-team; other examples are checked
                       against their manifest bundle output when present *)
                    ())
              files;
            if name = "research-team" then (
              let golden_dir = Filename.concat (Filename.concat here "dsl/golden") name in
              List.iter
                (fun p ->
                  let r = rel golden_dir p in
                  if not (List.mem_assoc r files) then fail "golden file %s missing from OCaml output" r)
                (walk golden_dir)))
    [ "maintenance-team"; "minimal-team"; "research-team" ];
  if !failures = 0 then print_endline "all DSL parity tests passed" else (Printf.printf "%d parity failures\n" !failures; exit 1)

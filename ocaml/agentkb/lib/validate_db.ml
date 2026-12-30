(** Startup validation of the PostgreSQL environment (SPEC §2.6): the
    server version, pg_textsearch availability and preload, the bm25
    access method, schema ownership and schema version. [run] checks
    everything it can and then runs the migrations; it returns the list of
    checks that passed plus the schema version after migration. *)

type check = { name : string; ok : bool; detail : string }

type report = { checks : check list; schema_version : int }

let q_ident s = "\"" ^ String.concat "\"\"" (String.split_on_char '"' s) ^ "\""

let literal s = "'" ^ String.concat "''" (String.split_on_char '\'' s) ^ "'"

let one_value (rows : Pgx.row list) ~(decode : Pgx.result -> string option) (default : string) : string =
  match rows with
  | [ v ] :: _ -> Option.value ~default (decode v)
  | _ -> default

let check_version conn =
  let rows = Pgx_eio.execute ~params:[] conn "SELECT current_setting('server_version_num')" in
  let num = int_of_string (one_value rows ~decode:Pgx.Value.to_string "0") in
  if num >= 170000 then Ok num
  else
    Error
      (Err.make Err.Pg_version
         (Printf.sprintf "PostgreSQL 17 or newer is required (server_version_num=%d)" num))

let check_bm25 conn =
  let rows =
    Pgx_eio.execute ~params:[] conn
      "SELECT count(*) FROM pg_available_extensions WHERE name = 'pg_textsearch'"
  in
  let available = one_value rows ~decode:Pgx.Value.to_string "0" in
  if available = "0" then
    Error (Err.make Err.Bm25_missing "the pg_textsearch extension is not available on this server")
  else
    let rows = Pgx_eio.execute ~params:[] conn "SELECT current_setting('shared_preload_libraries')" in
    let preload = one_value rows ~decode:Pgx.Value.to_string "" in
    let loaded =
      List.exists
        (fun s -> String.trim s = "pg_textsearch")
        (String.split_on_char ',' preload)
    in
    if not loaded then
      Error
        (Err.make Err.Bm25_preload
           (Printf.sprintf "pg_textsearch must be listed in shared_preload_libraries (is: %S)" preload))
    else
      let rows =
        Pgx_eio.execute ~params:[] conn
          "SELECT count(*) FROM pg_extension WHERE extname = 'pg_textsearch'"
      in
      if one_value rows ~decode:Pgx.Value.to_string "0" = "0" then
        Error
          (Err.make Err.Bm25_not_created
             "the pg_textsearch extension is not created in this database (CREATE EXTENSION pg_textsearch)")
      else
        let rows =
          Pgx_eio.execute ~params:[] conn
            "SELECT count(*) FROM pg_am WHERE amname = 'bm25' AND amtype = 'i'"
        in
        if one_value rows ~decode:Pgx.Value.to_string "0" = "0" then
          Error (Err.make Err.Bm25_access_method "the bm25 index access method is not registered")
        else Ok ()

let check_schema_owner conn ~schema =
  let rows =
    Pgx_eio.execute ~params:[] conn
      (Printf.sprintf
         "SELECT current_user, (SELECT pg_get_userbyid(nspowner) FROM pg_namespace WHERE nspname = %s)"
         (literal schema))
  in
  match rows with
  | [ cur; owner ] :: _ ->
      let cur = Option.value ~default:"" (Pgx.Value.to_string cur) in
      let owner = Option.value ~default:"" (Pgx.Value.to_string owner) in
      if owner = "" then Ok ()
      else if owner = cur then Ok ()
      else
        Error
          (Err.make Err.Schema_owner
             (Printf.sprintf "schema %S is owned by %S, not by %S" schema owner cur))
  | _ -> Ok ()

let check_schema_version conn ~schema =
  let rows =
    Pgx_eio.execute ~params:[] conn
      (Printf.sprintf
         "SELECT count(*) FROM information_schema.tables WHERE table_schema = %s AND table_name = 'schema_meta'"
         (literal schema))
  in
  if one_value rows ~decode:Pgx.Value.to_string "0" = "0" then Ok 0
  else
    let rows =
      Pgx_eio.execute ~params:[] conn
        (Printf.sprintf "SELECT max(version) FROM %s.schema_meta" (q_ident schema))
    in
    let v = int_of_string (one_value rows ~decode:Pgx.Value.to_string "0") in
    if v > Migrate.supported_version then
      Error
        (Err.make
           (Err.Schema_version
              (Printf.sprintf "schema %S is at version %d, newer than supported version %d" schema v
                 Migrate.supported_version))
           "schema is newer than this binary")
    else Ok v

let validate ~net ~sw ~database_url ~schema : (report, Err.t) result =
  let pool = Pool.create ~net ~sw ~database_url ~size:1 ~statement_timeout:"5s" in
  Fun.protect
    ~finally:(fun () -> Pool.close pool)
    (fun () ->
      Pool.with_conn pool (fun conn ->
          let conn = Pool.conn conn in
          match check_version conn with
          | Error e -> Error e
          | Ok _ -> (
              match check_bm25 conn with
              | Error e -> Error e
              | Ok () -> (
                  match check_schema_owner conn ~schema with
                  | Error e -> Error e
                  | Ok () -> (
                      match check_schema_version conn ~schema with
                      | Error e -> Error e
                      | Ok v -> (
                          let store = Store_pg.connect ~net ~sw ~database_url ~schema ~pool_size:1 in
                          Fun.protect
                            ~finally:(fun () -> Store_pg.close store)
                            (fun () ->
                              match Store_pg.migrate store with
                              | Error e -> Error e
                              | Ok _ ->
                                  let checks =
                                    [
                                      { name = "server_version"; ok = true; detail = "PostgreSQL 17+" };
                                      { name = "pg_textsearch"; ok = true; detail = "extension loaded and bm25 access method registered" };
                                      { name = "schema_owner"; ok = true; detail = "schema owner is current_user" };
                                      { name = "schema_version"; ok = true; detail = Printf.sprintf "upgraded from %d" v };
                                    ]
                                  in
                                  Ok { checks; schema_version = Version.schema_version })))))))

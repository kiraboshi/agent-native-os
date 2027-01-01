(** In-memory [Store_sig.S] for tests and for running without PostgreSQL.

    Everything lives in hash tables behind one mutex; [with_tx] runs the
    body directly and, when the body returns [Error], restores a snapshot
    taken at the start of the outermost transaction (so a failed
    transaction leaves no trace). Time is the real clock; leases use it.

    [search_bm25] in the fake is a simple token-overlap score (the fake has
    no pg_textsearch); [search_lexical] is the same contiguous-substring
    rule as the PostgreSQL store. [bm25_index_ready] is true once
    [ensure_bm25_index] was called with at least one document. *)

open Store_sig

type tx_state = {
  projects : (string, project) Hashtbl.t;
  bases : (string, base) Hashtbl.t;
  generations : (string * int, generation) Hashtbl.t;
  docs : (string * int * string * string, search_doc) Hashtbl.t;
  concepts : (string * int, concept list) Hashtbl.t;
  edges : (string * int, edge list) Hashtbl.t;
  hdocs : (string * int, hypertext_doc list) Hashtbl.t;
  links : (string * int, link list) Hashtbl.t;
  phrases : (string * int * string, phrase_candidate list) Hashtbl.t;
  snapshots : (string * int, snapshot) Hashtbl.t;
  ledger : (string, ledger_row) Hashtbl.t; (* key address|kb|path|anchor *)
  jobs : (int64, job) Hashtbl.t;
  next_job_id : int64 ref;
  memory_files : (string, memory_file) Hashtbl.t;
  principals : (string, principal) Hashtbl.t;
  tokens : (string, token) Hashtbl.t;
  grants : (string * string, string) Hashtbl.t; (* (principal, project) -> granted_by *)
  indexes : (string, unit) Hashtbl.t; (* ensured bm25 index names *)
}

type state = { mutable data : tx_state; mutable in_tx : bool; mu : Mutex.t; owner : int option ref }

type t = state

let copy_tbl (h : ('k, 'v) Hashtbl.t) : ('k, 'v) Hashtbl.t = Hashtbl.copy h

let snapshot (d : tx_state) : tx_state =
  {
    projects = copy_tbl d.projects;
    bases = copy_tbl d.bases;
    generations = copy_tbl d.generations;
    docs = copy_tbl d.docs;
    concepts = copy_tbl d.concepts;
    edges = copy_tbl d.edges;
    hdocs = copy_tbl d.hdocs;
    links = copy_tbl d.links;
    phrases = copy_tbl d.phrases;
    snapshots = copy_tbl d.snapshots;
    ledger = copy_tbl d.ledger;
    jobs = copy_tbl d.jobs;
    next_job_id = ref !(d.next_job_id);
    memory_files = copy_tbl d.memory_files;
    principals = copy_tbl d.principals;
    tokens = copy_tbl d.tokens;
    grants = copy_tbl d.grants;
    indexes = copy_tbl d.indexes;
  }

let empty_data () : tx_state =
  {
    projects = Hashtbl.create 16;
    bases = Hashtbl.create 16;
    generations = Hashtbl.create 16;
    docs = Hashtbl.create 64;
    concepts = Hashtbl.create 16;
    edges = Hashtbl.create 16;
    hdocs = Hashtbl.create 16;
    links = Hashtbl.create 16;
    phrases = Hashtbl.create 16;
    snapshots = Hashtbl.create 16;
    ledger = Hashtbl.create 64;
    jobs = Hashtbl.create 32;
    next_job_id = ref 1L;
    memory_files = Hashtbl.create 16;
    principals = Hashtbl.create 16;
    tokens = Hashtbl.create 16;
    grants = Hashtbl.create 16;
    indexes = Hashtbl.create 8;
  }

let create () : t = { data = empty_data (); in_tx = false; mu = Mutex.create (); owner = ref None }

let now () : float = Unix.gettimeofday ()

let close (_ : t) : unit = ()

(* The mutex is re-entrant for its owner thread: nested calls from inside a
   transaction (e.g. [with_tx] calling [get_base]) do not deadlock. *)
let locked (st : t) (f : unit -> 'a) : 'a =
  let id = Thread.id (Thread.self ()) in
  if !(st.owner) = Some id then f ()
  else (
    Mutex.lock st.mu;
    st.owner := Some id;
    Fun.protect
      ~finally:(fun () ->
        st.owner := None;
        Mutex.unlock st.mu)
      f)

let with_tx (st : t) (f : t -> ('a, Err.t) result) : ('a, Err.t) result =
  locked st (fun () ->
      (* Nested transactions restore to their own start too (like a
         savepoint), so an inner Error leaves the outer body's state as it
         was when the inner [with_tx] began. *)
      let saved = Some (snapshot st.data) in
      let was = st.in_tx in
      st.in_tx <- true;
      let finish r =
        (match (r, saved) with Error _, Some s -> st.data <- s | _ -> ());
        if not was then st.in_tx <- false;
        r
      in
      let rollback () = match saved with Some s -> st.data <- s | None -> () in
      match f st with
      | Ok v -> finish (Ok v)
      | Error e ->
          rollback ();
          if not was then st.in_tx <- false;
          Error e
      | exception e ->
          (match saved with Some s -> st.data <- s | None -> ());
          if not was then st.in_tx <- false;
          raise e)

(* The fake is always at the current schema version. *)
let schema_version (_ : t) : (int, Err.t) result = Ok Version.schema_version

let migrate (_ : t) : (int, Err.t) result = Ok Version.schema_version

(* ---- projects ---- *)

let add_project (st : t) (p : project) : (project, Err.t) result =
  locked st (fun () ->
      if Hashtbl.fold (fun _ (q : project) acc -> acc || q.slug = p.slug || q.id = p.id) st.data.projects false then
        Error (Err.make Err.Conflict ("project already exists: " ^ p.slug))
      else (
        Hashtbl.replace st.data.projects p.id p;
        Ok p))

let get_project (st : t) (id_or_slug : string) : (project, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.projects id_or_slug with
      | Some p -> Ok p
      | None -> (
          match Hashtbl.fold (fun _ q acc -> if q.slug = id_or_slug then Some q else acc) st.data.projects None with
          | Some p -> Ok p
          | None -> Error (Err.make Err.Unknown_project "project not found")))

let list_projects (st : t) : (project list, Err.t) result =
  locked st (fun () ->
      Ok (List.sort (fun a b -> String.compare a.slug b.slug) (Hashtbl.fold (fun _ (p : project) acc -> p :: acc) st.data.projects [])))

let remove_project (st : t) (id_or_slug : string) : (project, Err.t) result =
  match get_project st id_or_slug with
  | Error e -> Error e
  | Ok p ->
      locked st (fun () ->
          let p' = { p with removed_at = Some (now ()) } in
          Hashtbl.replace st.data.projects p.id p';
          Ok p')

(* ---- bases ---- *)

let ensure_base (st : t) (b : base) : (base, Err.t) result =
  locked st (fun () ->
      let by_name = Hashtbl.fold (fun _ x acc -> if x.name = b.name then Some x else acc) st.data.bases None in
      match by_name with
      | Some existing ->
          (* ON CONFLICT (name): keep the stored row *)
          Ok existing
      | None ->
          if Hashtbl.mem st.data.bases b.id then
            Error (Err.make Err.Conflict ("base id already exists: " ^ b.id))
          else (
            let b = { b with created_at = now () } in
            Hashtbl.replace st.data.bases b.id b;
            Ok b))

let get_base (st : t) (name : string) : (base, Err.t) result =
  locked st (fun () ->
      match Hashtbl.fold (fun _ x acc -> if x.name = name then Some x else acc) st.data.bases None with
      | Some b -> Ok b
      | None -> Error (Err.make Err.Unknown_base "base not found"))

let get_base_by_id (st : t) (id : string) : (base, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.bases id with
      | Some b -> Ok b
      | None -> Error (Err.make Err.Unknown_base "base not found"))

let list_bases (st : t) : (base list, Err.t) result =
  locked st (fun () -> Ok (List.sort (fun a b -> String.compare a.name b.name) (Hashtbl.fold (fun _ (b : base) acc -> b :: acc) st.data.bases [])))

let set_active_generation (st : t) ~(base_id : string) (g : int) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.bases base_id with
      | Some b ->
          Hashtbl.replace st.data.bases base_id { b with active_generation = Some g };
          Ok ()
      | None -> Error (Err.make Err.Unknown_base ("base not found: " ^ base_id)))

let set_source_revision (st : t) ~(base_id : string) (rev : string) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.bases base_id with
      | Some b ->
          Hashtbl.replace st.data.bases base_id
            { b with source_last_revision = Some rev; source_status = "synced" };
          Ok ()
      | None -> Error (Err.make Err.Unknown_base ("base not found: " ^ base_id)))

let mark_source_synced (st : t) ~(base_id : string) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.bases base_id with
      | Some b ->
          Hashtbl.replace st.data.bases base_id { b with source_status = "synced" };
          Ok ()
      | None -> Error (Err.make Err.Unknown_base ("base not found: " ^ base_id)))

let remove_base (st : t) (id_or_name : string) : (base, Err.t) result =
  locked st (fun () ->
      let by_name = Hashtbl.fold (fun _ x acc -> if x.name = id_or_name then Some x else acc) st.data.bases None in
      match by_name with
      | Some b ->
          let b' = { b with removed_at = (match b.removed_at with Some _ -> b.removed_at | None -> Some (now ())); source_status = "removed" } in
          Hashtbl.replace st.data.bases b.id b';
          Ok b'
      | None -> (
          match Hashtbl.find_opt st.data.bases id_or_name with
          | Some b ->
              let b' = { b with removed_at = (match b.removed_at with Some _ -> b.removed_at | None -> Some (now ())); source_status = "removed" } in
              Hashtbl.replace st.data.bases b.id b';
              Ok b'
          | None -> Error (Err.make Err.Unknown_base ("base not found: " ^ id_or_name))))

(* ---- generations ---- *)

let create_generation (st : t) (g : generation) : (generation, Err.t) result =
  locked st (fun () ->
      let key = (g.base_id, g.generation) in
      if Hashtbl.mem st.data.generations key then
        Error (Err.make Err.Conflict "generation already exists")
      else (
        (* Creating a generation is a plain insert. Status transitions are the
           caller's responsibility (rebuild builds beside the active one and
           marks stale builds failed itself). Like the schema's partial unique
           indexes, the fake allows at most one building and one validating
           generation per base. *)
        let clash =
          (g.status = Building || g.status = Validating)
          && Hashtbl.fold
               (fun (b, _) (x : generation) acc ->
                 acc || (b = g.base_id && x.status = g.status))
               st.data.generations false
        in
        if clash then
          Error (Err.make Err.Conflict "generation already exists or a build is in progress")
        else (
        let g = { g with started_at = (match g.started_at with Some _ -> g.started_at | None -> Some (now ())) } in
        Hashtbl.replace st.data.generations key g;
        Ok g)))

let get_generation (st : t) ~(base_id : string) (g : int) : (generation, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.generations (base_id, g) with
      | Some x -> Ok x
      | None -> Error (Err.make Err.Not_found (Printf.sprintf "generation %d not found" g)))

let list_generations (st : t) ~(base_id : string) : (generation list, Err.t) result =
  locked st (fun () ->
      Ok
        (List.sort (fun (a : generation) (b : generation) -> compare a.generation b.generation)
           (Hashtbl.fold (fun (b, _) x acc -> if b = base_id then x :: acc else acc) st.data.generations [])))

let update_generation (st : t) ~(base_id : string) (g : int) ~(status : generation_status)
    ~(counts : Yojson.Safe.t option) ~(validation : Yojson.Safe.t option) ~(content_root : string option)
    ~(source_revision : string option) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.generations (base_id, g) with
      | None -> Error (Err.make Err.Not_found (Printf.sprintf "generation %d not found" g))
      | Some (x : generation) ->
          let t = now () in
          let x : generation =
            {
              x with
              status;
              counts = Option.value ~default:x.counts counts;
              validation = (match validation with Some v -> Some v | None -> x.validation);
              content_root = (match content_root with Some c -> Some c | None -> x.content_root);
              source_revision = (match source_revision with Some r -> Some r | None -> x.source_revision);
              completed_at = (match status with Building -> x.completed_at | _ -> Some t);
              activated_at = (match status with Active -> (match x.activated_at with Some _ -> x.activated_at | None -> Some t) | _ -> x.activated_at);
              retired_at = (match status with Retired -> (match x.retired_at with Some _ -> x.retired_at | None -> Some t) | _ -> x.retired_at);
            }
          in
          Hashtbl.replace st.data.generations (base_id, g) x;
          Ok ())

let swap_generation (st : t) ~(base_id : string) ~(new_generation : int)
    ~(expected_active : int option) ~(expected_revision : string option) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.bases base_id with
      | None -> Error (Err.make Err.Unknown_base ("base not found: " ^ base_id))
      | Some b ->
          if b.active_generation <> expected_active then
            Error
              (Err.make Err.Conflict
                 (Printf.sprintf "stale: active generation moved (expected %s, found %s)"
                    (Option.value ~default:"none" (Option.map string_of_int expected_active))
                    (Option.value ~default:"none" (Option.map string_of_int b.active_generation))))
          else if b.source_last_revision <> expected_revision then
            Error (Err.make Err.Conflict "stale: source revision advanced during the build")
          else (
            match Hashtbl.find_opt st.data.generations (base_id, new_generation) with
            | None -> Error (Err.make Err.Not_found (Printf.sprintf "generation %d not found" new_generation))
            | Some (ng : generation) when ng.status <> Validating ->
                Error (Err.make Err.Conflict (Printf.sprintf "generation %d is not validating" new_generation))
            | Some (ng : generation) ->
                let t = now () in
                (match expected_active with
                | Some prev -> (
                    match Hashtbl.find_opt st.data.generations (base_id, prev) with
                    | Some pg -> Hashtbl.replace st.data.generations (base_id, prev) { pg with status = Retired; retired_at = Some t }
                    | None -> ())
                | None -> ());
                Hashtbl.replace st.data.generations (base_id, new_generation)
                  { ng with status = Active; activated_at = Some t; completed_at = (match ng.completed_at with Some _ -> ng.completed_at | None -> Some t) };
                Hashtbl.replace st.data.bases base_id { b with active_generation = Some new_generation };
                Ok ()))

let derived_tables =
  [ "knowledge_search_documents"; "knowledge_index_states"; "knowledge_concepts"; "knowledge_edges";
    "knowledge_source_files"; "knowledge_source_sync_runs"; "knowledge_phrase_candidates";
    "knowledge_discovery_snapshots"; "knowledge_hypertext_documents"; "knowledge_hypertext_links" ]

let drop_generation_rows (st : t) ~(base_id : string) (g : int) ~(limit : int) : (int, Err.t) result =
  locked st (fun () ->
      let active = match Hashtbl.find_opt st.data.bases base_id with Some b -> b.active_generation | None -> None in
      if active = Some g then Error (Err.make Err.Conflict (Printf.sprintf "refusing to drop the active generation %d" g))
      else
        let budget = ref (max 0 limit) in
        let dropped = ref 0 in
        let take n = let k = min n !budget in budget := !budget - k; dropped := !dropped + k; k in
        let drop_docs () =
          let keys = Hashtbl.fold (fun (b, gen, _, _) _ acc -> if b = base_id && gen = g then (b, gen, "") :: acc else acc) st.data.docs [] in
          ignore keys;
          let victims = Hashtbl.fold (fun (b, gen, a, p) d acc -> if b = base_id && gen = g then (b, gen, a, p, d) :: acc else acc) st.data.docs [] in
          let victims = List.sort (fun (_, _, a1, p1, _) (_, _, a2, p2, _) -> String.compare (a1 ^ p1) (a2 ^ p2)) victims in
          List.iter (fun (b, gen, a, p, _) -> if take 1 = 1 then Hashtbl.remove st.data.docs (b, gen, a, p)) victims
        in
        drop_docs ();
        let drop_list key tbl =
          match Hashtbl.find_opt tbl key with
          | None -> ()
          | Some l ->
              let l = List.filter (fun _ -> take 1 = 1) l in
              if l = [] then Hashtbl.remove tbl key else Hashtbl.replace tbl key l
        in
        drop_list (base_id, g) st.data.concepts;
        drop_list (base_id, g) st.data.edges;
        drop_list (base_id, g) st.data.hdocs;
        drop_list (base_id, g) st.data.links;
        let pkeys = Hashtbl.fold (fun (b, gen, _) _ acc -> if b = base_id && gen = g then (b, gen, "") :: acc else acc) st.data.phrases [] in
        List.iter (fun (b, gen, _) -> drop_list (b, gen, "") st.data.phrases) pkeys;
        if Hashtbl.mem st.data.snapshots (base_id, g) && take 1 = 1 then Hashtbl.remove st.data.snapshots (base_id, g);
        ignore derived_tables;
        Ok !dropped)

let delete_generation (st : t) ~(base_id : string) (g : int) : (unit, Err.t) result =
  locked st (fun () ->
      let active = match Hashtbl.find_opt st.data.bases base_id with Some b -> b.active_generation | None -> None in
      if active = Some g then Error (Err.make Err.Conflict (Printf.sprintf "refusing to delete the active generation %d" g))
      else if not (Hashtbl.mem st.data.generations (base_id, g)) then
        Error (Err.make Err.Not_found (Printf.sprintf "generation %d not found" g))
      else (
        Hashtbl.remove st.data.generations (base_id, g);
        Hashtbl.remove st.data.concepts (base_id, g);
        Hashtbl.remove st.data.edges (base_id, g);
        Hashtbl.remove st.data.hdocs (base_id, g);
        Hashtbl.remove st.data.links (base_id, g);
        Hashtbl.remove st.data.snapshots (base_id, g);
        let keys = Hashtbl.fold (fun k _ acc -> if let (b, gen, _) = k in b = base_id && gen = g then k :: acc else acc) st.data.phrases [] in
        List.iter (Hashtbl.remove st.data.phrases) keys;
        let keys = Hashtbl.fold (fun k _ acc -> if let (b, gen, _, _) = k in b = base_id && gen = g then k :: acc else acc) st.data.docs [] in
        List.iter (Hashtbl.remove st.data.docs) keys;
        Ok ()))

(* ---- derived rows ---- *)

let upsert_page (st : t) ~(base_id : string) ~(generation : int) (p : page) : (unit, Err.t) result =
  locked st (fun () ->
      Hashtbl.replace st.data.docs (base_id, generation, "pages", p.path)
        { area = "pages"; path = p.path; title = p.title; content = p.content; content_hash = p.content_hash; metadata = p.metadata };
      Ok ())

let upsert_turn (st : t) ~(base_id : string) ~(generation : int) (t : turn_doc) : (unit, Err.t) result =
  locked st (fun () ->
      Hashtbl.replace st.data.docs (base_id, generation, "turns", t.path)
        { area = "turns"; path = t.path; title = t.title; content = t.content; content_hash = t.content_hash; metadata = t.metadata };
      Ok ())

let delete_path (st : t) ~(base_id : string) ~(generation : int) ~(path : string) : (unit, Err.t) result =
  locked st (fun () ->
      Hashtbl.remove st.data.docs (base_id, generation, "pages", path);
      Hashtbl.remove st.data.docs (base_id, generation, "turns", path);
      (match Hashtbl.find_opt st.data.concepts (base_id, generation) with
      | Some l -> Hashtbl.replace st.data.concepts (base_id, generation) (List.filter (fun (c : concept) -> c.path <> path) l)
      | None -> ());
      (match Hashtbl.find_opt st.data.edges (base_id, generation) with
      | Some l -> Hashtbl.replace st.data.edges (base_id, generation) (List.filter (fun (e : edge) -> e.source_path <> path && e.target_path <> Some path) l)
      | None -> ());
      (match Hashtbl.find_opt st.data.hdocs (base_id, generation) with
      | Some l -> Hashtbl.replace st.data.hdocs (base_id, generation) (List.filter (fun (d : hypertext_doc) -> d.path <> path) l)
      | None -> ());
      (match Hashtbl.find_opt st.data.links (base_id, generation) with
      | Some l -> Hashtbl.replace st.data.links (base_id, generation) (List.filter (fun (x : link) -> x.source_path <> path) l)
      | None -> ());
      let keys = Hashtbl.fold (fun k _ acc -> if let (b, gen, _) = k in b = base_id && gen = generation then k :: acc else acc) st.data.phrases [] in
      List.iter
        (fun k ->
          match Hashtbl.find_opt st.data.phrases k with
          | Some l -> Hashtbl.replace st.data.phrases k (List.filter (fun (p : phrase_candidate) -> p.path <> path) l)
          | None -> ())
        keys;
      Ok ())

let list_paths (st : t) ~(base_id : string) ~(generation : int) : (string list, Err.t) result =
  locked st (fun () ->
      Ok
        (List.sort String.compare
           (Hashtbl.fold
              (fun (b, gen, _, p) _ acc -> if b = base_id && gen = generation then p :: acc else acc)
              st.data.docs [])))

let area_ok (area : string) : (string, Err.t) result =
  match area with
  | "pages" | "turns" -> Ok area
  | _ -> Error (Err.make Err.Unknown_kind ("unknown area: " ^ area))

let get_doc (st : t) ~(base_id : string) ~(generation : int) ~(area : string) ~(path : string) :
    (search_doc, Err.t) result =
  match area_ok area with
  | Error e -> Error e
  | Ok area -> (
      locked st (fun () ->
          match Hashtbl.find_opt st.data.docs (base_id, generation, area, path) with
          | Some d -> Ok d
          | None -> Error (Err.make Err.Not_found ("document not found: " ^ area ^ ":" ^ path))))

let list_docs_under (st : t) ~(base_id : string) ~(generation : int) ~(area : string) ~(prefix : string) :
    (search_doc list, Err.t) result =
  match area_ok area with
  | Error e -> Error e
  | Ok area ->
      let prefix = normalize_prefix prefix in
      let under p =
        prefix = "" || p = prefix || String.starts_with ~prefix:(prefix ^ "/") p
      in
      locked st (fun () ->
          Ok
            (List.sort (fun (a : search_doc) (b : search_doc) -> String.compare a.path b.path)
               (Hashtbl.fold
                  (fun (b, gen, a, p) (d : search_doc) acc ->
                    if b = base_id && gen = generation && a = area && under p then d :: acc else acc)
                  st.data.docs [])))

let page_count (st : t) ~(base_id : string) ~(generation : int) : (int, Err.t) result =
  locked st (fun () ->
      Ok
        (Hashtbl.fold
           (fun (b, gen, a, _) _ acc -> if b = base_id && gen = generation && a = "pages" then acc + 1 else acc)
           st.data.docs 0))

let replace_concepts (st : t) ~(base_id : string) ~(generation : int) ~(concepts : concept list)
    ~(edges : edge list) : (unit, Err.t) result =
  locked st (fun () ->
      Hashtbl.replace st.data.concepts (base_id, generation) concepts;
      Hashtbl.replace st.data.edges (base_id, generation) edges;
      Ok ())

let list_concepts (st : t) ~(base_id : string) ~(generation : int) : (concept list, Err.t) result =
  locked st (fun () ->
      let l = Option.value ~default:[] (Hashtbl.find_opt st.data.concepts (base_id, generation)) in
      Ok (List.sort (fun (a : concept) (b : concept) -> compare (a.concept_id, a.path) (b.concept_id, b.path)) l))

let list_edges (st : t) ~(base_id : string) ~(generation : int) : (edge list, Err.t) result =
  locked st (fun () -> Ok (Option.value ~default:[] (Hashtbl.find_opt st.data.edges (base_id, generation))))

let replace_hypertext (st : t) ~(base_id : string) ~(generation : int) ~(docs : hypertext_doc list)
    ~(links : link list) : (unit, Err.t) result =
  locked st (fun () ->
      Hashtbl.replace st.data.hdocs (base_id, generation) docs;
      Hashtbl.replace st.data.links (base_id, generation) links;
      Ok ())

let list_hypertext_docs (st : t) ~(base_id : string) ~(generation : int) : (hypertext_doc list, Err.t) result =
  locked st (fun () ->
      let l = Option.value ~default:[] (Hashtbl.find_opt st.data.hdocs (base_id, generation)) in
      Ok (List.sort (fun (a : hypertext_doc) (b : hypertext_doc) -> compare (a.path, a.processor_version) (b.path, b.processor_version)) l))

let links_of st ~base_id ~generation =
  let l = Option.value ~default:[] (Hashtbl.find_opt st.data.links (base_id, generation)) in
  List.sort (fun (a : link) (b : link) -> compare (a.source_path, a.ordinal) (b.source_path, b.ordinal)) l

let list_links_from (st : t) ~(base_id : string) ~(generation : int) ~(path : string) : (link list, Err.t) result =
  locked st (fun () -> Ok (List.filter (fun (l : link) -> l.source_path = path) (links_of st ~base_id ~generation)))

let list_links_to (st : t) ~(base_id : string) ~(generation : int) ~(target_path : string) :
    (link list, Err.t) result =
  locked st (fun () -> Ok (List.filter (fun (l : link) -> l.target_path = Some target_path) (links_of st ~base_id ~generation)))

let list_unresolved_links (st : t) ~(base_id : string) ~(generation : int) : (link list, Err.t) result =
  locked st (fun () ->
      Ok
        (List.filter
           (fun (l : link) -> (not l.resolved_exists) || not l.resolved_anchor_exists)
           (links_of st ~base_id ~generation)))

let replace_phrases (st : t) ~(base_id : string) ~(generation : int) ~(extractor_version : string)
    ~(path : string) (phrases : phrase_candidate list) : (unit, Err.t) result =
  locked st (fun () ->
      let key = (base_id, generation, extractor_version) in
      let cur = Option.value ~default:[] (Hashtbl.find_opt st.data.phrases key) in
      Hashtbl.replace st.data.phrases key (List.filter (fun (p : phrase_candidate) -> p.path <> path) cur @ phrases);
      Ok ())

let list_phrases (st : t) ~(base_id : string) ~(generation : int) ~(extractor_version : string) :
    (phrase_candidate list, Err.t) result =
  locked st (fun () ->
      let l = Option.value ~default:[] (Hashtbl.find_opt st.data.phrases (base_id, generation, extractor_version)) in
      Ok (List.sort (fun (a : phrase_candidate) (b : phrase_candidate) -> compare (a.path, a.normalized_phrase) (b.path, b.normalized_phrase)) l))

let get_snapshot (st : t) ~(base_id : string) ~(generation : int) : (snapshot option, Err.t) result =
  locked st (fun () -> Ok (Hashtbl.find_opt st.data.snapshots (base_id, generation)))

let put_snapshot (st : t) ~(base_id : string) ~(generation : int) (s : snapshot) : (unit, Err.t) result =
  locked st (fun () ->
      Hashtbl.replace st.data.snapshots (base_id, generation) s;
      Ok ())

(* ---- content ledger ---- *)

let ledger_key r = r.address ^ "\000" ^ r.knowledge_base ^ "\000" ^ r.path ^ "\000" ^ Option.value ~default:"" r.anchor

let record_ledger (st : t) (r : ledger_row) : (unit, Err.t) result =
  locked st (fun () ->
      let k = ledger_key r in
      let r =
        match Hashtbl.find_opt st.data.ledger k with
        | None -> r
        | Some old ->
            {
              old with
              last_revision = (match r.last_revision with Some _ -> r.last_revision | None -> old.last_revision);
              git_object = (match r.git_object with Some _ -> r.git_object | None -> old.git_object);
              last_seen_at = max old.last_seen_at r.last_seen_at;
            }
      in
      Hashtbl.replace st.data.ledger k r;
      Ok ())

let lookup_ledger (st : t) ~(address : string) : (ledger_row list, Err.t) result =
  locked st (fun () ->
      Ok
        (List.sort (fun (a : ledger_row) (b : ledger_row) -> compare (a.knowledge_base, a.path, a.anchor) (b.knowledge_base, b.path, b.anchor))
           (Hashtbl.fold (fun _ (r : ledger_row) acc -> if r.address = address then r :: acc else acc) st.data.ledger [])))

(* ---- search ---- *)

let ensure_bm25_index (st : t) ~(base_id : string) ~(generation : int) ~(index_name : string) :
    (unit, Err.t) result =
  locked st (fun () ->
      let n =
        Hashtbl.fold (fun (b, gen, _, _) _ acc -> if b = base_id && gen = generation then acc + 1 else acc) st.data.docs 0
      in
      if n > 0 then Hashtbl.replace st.data.indexes index_name () else Hashtbl.remove st.data.indexes index_name;
      Ok ())

let bm25_index_ready (st : t) ~(base_id : string) ~(generation : int) ~(index_name : string) :
    (bool, Err.t) result =
  ignore (base_id, generation);
  locked st (fun () -> Ok (Hashtbl.mem st.data.indexes index_name))

(** Token-overlap scoring (fake only): each distinct query token found in
    the title or content adds 1; more hits rank first. *)
let search_bm25 (st : t) ~(base_id : string) ~(generation : int) ~(index_name : string) ~(query : string)
    ~(area : string) ~(limit : int) : (hit list, Err.t) result =
  match area_ok area with
  | Error e -> Error e
  | Ok area ->
      let tokens s =
        String.lowercase_ascii s |> String.to_seq
        |> Seq.map (fun c -> if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '_' then c else ' ')
        |> String.of_seq |> String.split_on_char ' ' |> List.filter (fun t -> t <> "")
      in
      let qt = List.sort_uniq String.compare (tokens query) in
      locked st (fun () ->
          if not (Hashtbl.mem st.data.indexes index_name) then
            Error (Err.make Err.Bm25_not_created "bm25 index not ready")
          else
            let hits =
              Hashtbl.fold
                (fun (b, gen, a, _) (d : search_doc) acc ->
                  if b = base_id && gen = generation && a = area then
                    let dt = tokens (d.title ^ " " ^ d.content) in
                    let score = float_of_int (List.fold_left (fun n t -> if List.mem t dt then n + 1 else n) 0 qt) in
                    if score > 0. then { doc = d; score = -.score } :: acc else acc
                  else acc)
                st.data.docs []
            in
            let hits = List.sort (fun (a : hit) (b : hit) -> compare (a.score, a.doc.path) (b.score, b.doc.path)) hits in
            let rec take n l = if n <= 0 then [] else match l with [] -> [] | x :: r -> x :: take (n - 1) r in
            Ok (take (max 0 limit) hits))

let search_lexical (st : t) ~(base_id : string) ~(generation : int) ~(query : string) ~(area : string)
    ~(limit : int) : (hit list, Err.t) result =
  match area_ok area with
  | Error e -> Error e
  | Ok area ->
      let contains hay needle =
        let nh = String.length hay and nn = String.length needle in
        let rec go i = i + nn <= nh && (String.sub hay i nn = needle || go (i + 1)) in
        nn = 0 || go 0
      in
      let q = String.lowercase_ascii query in
      locked st (fun () ->
          let hits =
            Hashtbl.fold
              (fun (b, gen, a, _) (d : search_doc) acc ->
                if b = base_id && gen = generation && a = area then
                  let title = String.lowercase_ascii d.title and content = String.lowercase_ascii d.content in
                  let score =
                    if title = q then Some 0.
                    else if String.starts_with ~prefix:q title then Some 10.
                    else if contains title q || contains content q then Some 100.
                    else None
                  in
                  match score with Some s -> { doc = d; score = s } :: acc | None -> acc
                else acc)
              st.data.docs []
          in
          let hits = List.sort (fun (a : hit) (b : hit) -> compare (a.score, (a.doc.title, a.doc.path)) (b.score, (b.doc.title, b.doc.path))) hits in
          let rec take n l = if n <= 0 then [] else match l with [] -> [] | x :: r -> x :: take (n - 1) r in
          Ok (take (max 0 limit) hits))

(* ---- jobs ---- *)

let job_sort (a : job) (b : job) =
  let c = compare b.priority a.priority in
  if c <> 0 then c else compare a.id b.id

let enqueue_job (st : t) ~(kind : job_kind) ~(base_id : string) ~(dedupe_key : string)
    ~(payload : Yojson.Safe.t) ~(priority : int) ~(max_attempts : int) : (job, Err.t) result =
  locked st (fun () ->
      let key = if String.length dedupe_key > 500 then String.sub dedupe_key 0 500 else dedupe_key in
      let open_job =
        Hashtbl.fold
          (fun _ (j : job) acc -> if j.dedupe_key = key && (j.status = Queued || j.status = Running) then Some j else acc)
          st.data.jobs None
      in
      match open_job with
      | Some j -> Ok j
      | None ->
          let id = !(st.data.next_job_id) in
          st.data.next_job_id := Int64.add id 1L;
          let j =
            {
              id;
              kind;
              base_id;
              status = Queued;
              priority;
              dedupe_key = key;
              payload;
              progress = None;
              result = None;
              attempts = 0;
              max_attempts = max 1 max_attempts;
              lease_owner = None;
              lease_expires_at = None;
              available_at = now ();
              created_at = now ();
            }
          in
          Hashtbl.replace st.data.jobs id j;
          Ok j)

let claim_job (st : t) ~(owner : string) ~(lease_seconds : int) : (job option, Err.t) result =
  locked st (fun () ->
      let t = now () in
      let runnable =
        Hashtbl.fold
          (fun _ (j : job) acc ->
            if
              j.attempts < j.max_attempts
              && ((j.status = Queued && j.available_at <= t)
                 || (j.status = Running && (match j.lease_expires_at with Some e -> e < t | None -> false)))
            then j :: acc
            else acc)
          st.data.jobs []
      in
      match List.sort job_sort runnable with
      | [] -> Ok None
      | j :: _ ->
          let j' =
            {
              j with
              status = Running;
              lease_owner = Some owner;
              lease_expires_at = Some (t +. float_of_int lease_seconds);
              attempts = j.attempts + 1;
            }
          in
          Hashtbl.replace st.data.jobs j.id j';
          Ok (Some j'))

let heartbeat_job (st : t) ~(id : int64) ~(owner : string) ~(lease_seconds : int)
    ~(progress : Yojson.Safe.t option) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.jobs id with
      | Some j when j.lease_owner = Some owner && j.status = Running ->
          Hashtbl.replace st.data.jobs id
            { j with lease_expires_at = Some (now () +. float_of_int lease_seconds); progress = (match progress with Some p -> Some p | None -> j.progress) };
          Ok ()
      | _ -> Error (Err.make Err.Lease_lost (Printf.sprintf "lease on job %Ld was lost" id)))

let complete_job (st : t) ~(id : int64) ~(owner : string) ~(result : Yojson.Safe.t) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.jobs id with
      | Some j when j.lease_owner = Some owner && j.status = Running ->
          Hashtbl.replace st.data.jobs id
            { j with status = Succeeded; result = Some result; lease_owner = None; lease_expires_at = None };
          Ok ()
      | _ -> Error (Err.make Err.Lease_lost (Printf.sprintf "lease on job %Ld was lost" id)))

let fail_job (st : t) ~(id : int64) ~(owner : string) ~(error : string) ~(backoff_seconds : int) :
    (unit, Err.t) result =
  ignore error;
  locked st (fun () ->
      match Hashtbl.find_opt st.data.jobs id with
      | Some j when j.lease_owner = Some owner && j.status = Running ->
          let requeue = j.attempts < j.max_attempts in
          Hashtbl.replace st.data.jobs id
            {
              j with
              status = (if requeue then Queued else Failed);
              available_at = (if requeue then now () +. float_of_int (max 0 backoff_seconds) else j.available_at);
              lease_owner = None;
              lease_expires_at = None;
            };
          Ok ()
      | _ -> Error (Err.make Err.Lease_lost (Printf.sprintf "lease on job %Ld was lost" id)))

let refund_job (st : t) ~(id : int64) ~(owner : string) ~(available_at : float) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.jobs id with
      | Some j when j.lease_owner = Some owner && j.status = Running ->
          Hashtbl.replace st.data.jobs id
            { j with attempts = max 0 (j.attempts - 1); status = Queued; available_at; lease_owner = None; lease_expires_at = None };
          Ok ()
      | _ -> Error (Err.make Err.Lease_lost (Printf.sprintf "lease on job %Ld was lost" id)))

let sweep_jobs (st : t) : (unit, Err.t) result =
  locked st (fun () ->
      let t = now () in
      Hashtbl.iter
        (fun id (j : job) ->
          match j.lease_expires_at with
          | Some e when j.status = Running && e < t && j.attempts >= j.max_attempts ->
              Hashtbl.replace st.data.jobs id { j with status = Failed; lease_owner = None; lease_expires_at = None }
          | _ -> ())
        st.data.jobs;
      Ok ())

let list_jobs (st : t) ~(limit : int) : (job list, Err.t) result =
  locked st (fun () ->
      let l = Hashtbl.fold (fun _ j acc -> j :: acc) st.data.jobs [] in
      let l = List.sort (fun a b -> compare b.id a.id) l in
      let rec take n l = if n <= 0 then [] else match l with [] -> [] | x :: r -> x :: take (n - 1) r in
      Ok (take (max 1 limit) l))

let job_counts (st : t) : ((string * int) list, Err.t) result =
  locked st (fun () ->
      let count f = Hashtbl.fold (fun _ (j : job) acc -> if f j.status then acc + 1 else acc) st.data.jobs 0 in
      let all =
        [ ("queued", count (fun s -> s = Queued)); ("running", count (fun s -> s = Running));
          ("succeeded", count (fun s -> s = Succeeded)); ("failed", count (fun s -> s = Failed)) ]
      in
      Ok (List.filter (fun (_, n) -> n > 0) all))

(* ---- memory file state ---- *)

let get_memory_file (st : t) ~(path : string) : (memory_file option, Err.t) result =
  locked st (fun () -> Ok (Hashtbl.find_opt st.data.memory_files path))

let put_memory_file (st : t) (m : memory_file) : (unit, Err.t) result =
  locked st (fun () ->
      Hashtbl.replace st.data.memory_files m.path m;
      Ok ())

let list_memory_files (st : t) ~(engine : string) : (memory_file list, Err.t) result =
  locked st (fun () ->
      Ok
        (List.sort (fun (a : memory_file) (b : memory_file) -> String.compare a.path b.path)
           (Hashtbl.fold (fun _ (m : memory_file) acc -> if m.engine = engine then m :: acc else acc) st.data.memory_files [])))

(* ---- principals and tokens ---- *)

let upsert_principal (st : t) (p : principal) : (unit, Err.t) result =
  locked st (fun () ->
      Hashtbl.replace st.data.principals p.principal_id p;
      Ok ())

let get_principal (st : t) (id : string) : (principal option, Err.t) result =
  locked st (fun () -> Ok (Hashtbl.find_opt st.data.principals id))

let insert_token (st : t) (tk : token) : (unit, Err.t) result =
  locked st (fun () ->
      let dup = Hashtbl.fold (fun _ (x : token) acc -> acc || x.token_hash = tk.token_hash || x.token_id = tk.token_id) st.data.tokens false in
      if dup then Error (Err.make Err.Conflict "token already exists")
      else (
        Hashtbl.replace st.data.tokens tk.token_id tk;
        Ok ()))

let find_token (st : t) ~(token_hash : string) : (token option, Err.t) result =
  locked st (fun () ->
      Ok (Hashtbl.fold (fun _ (x : token) acc -> if x.token_hash = token_hash then Some x else acc) st.data.tokens None))

let revoke_token (st : t) ~(token_id : string) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.tokens token_id with
      | Some tk ->
          Hashtbl.replace st.data.tokens token_id { tk with revoked_at = (match tk.revoked_at with Some _ -> tk.revoked_at | None -> Some (now ())) };
          Ok ()
      | None -> Error (Err.make Err.Unknown_key ("token not found: " ^ token_id)))

let touch_token (st : t) ~(token_id : string) : (unit, Err.t) result =
  locked st (fun () ->
      match Hashtbl.find_opt st.data.tokens token_id with
      | Some _ -> Ok ()
      | None -> Error (Err.make Err.Unknown_key ("token not found: " ^ token_id)))

let grant_memory (st : t) ~(principal_id : string) ~(project_id : string) ~(granted_by : string) :
    (unit, Err.t) result =
  locked st (fun () ->
      if not (Hashtbl.mem st.data.grants (principal_id, project_id)) then
        Hashtbl.replace st.data.grants (principal_id, project_id) granted_by;
      Ok ())

let revoke_memory_grant (st : t) ~(principal_id : string) ~(project_id : string) : (unit, Err.t) result =
  locked st (fun () ->
      Hashtbl.remove st.data.grants (principal_id, project_id);
      Ok ())

let has_memory_grant (st : t) ~(principal_id : string) ~(project_id : string) : (bool, Err.t) result =
  locked st (fun () -> Ok (Hashtbl.mem st.data.grants (principal_id, project_id)))

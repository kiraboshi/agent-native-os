(* Model enumeration: GET the provider's /models endpoint and normalise the
   list. Understands the OpenAI shape ({"data":[{id,...}]}) and trymorse's
   extra fields, including tiers[].price (micros per million tokens == USD
   per million tokens). *)

type model = {
  id : string;
  raw : Yojson.Basic.t;
  prices : (string * float * float * float) list;  (* tier, input, output, cached, USD/mtok *)
}

let parse_listing (j : Yojson.Basic.t) : model list =
  let open Util in
  let entries =
    match j with
    | `Assoc _ -> (match member "data" j with Some (`List l) -> l | _ -> [])
    | `List l -> l
    | _ -> []
  in
  List.filter_map
    (fun e ->
      match member_s "id" e with
      | None -> None
      | Some id ->
        let prices =
          match member "tiers" e with
          | Some (`List ts) ->
            List.filter_map
              (fun t ->
                match member "price" t with
                | Some pr ->
                  (match member_f "prompt_micros_per_mtok" pr, member_f "completion_micros_per_mtok" pr with
                   | Some i, Some o ->
                     let c = match member_f "cached_prompt_micros_per_mtok" pr with Some c -> c | None -> 0. in
                     Some ((match member_s "tier" t with Some s -> s | None -> "default"),
                           i /. 1e6, o /. 1e6, c /. 1e6)
                   | _ -> None)
                | None -> None)
              ts
          | _ -> []
        in
        Some { id; raw = e; prices })
    entries

let prices_from_models (models : model list) : (string * Pricing.price) list =
  List.filter_map
    (fun m ->
      match m.prices with
      | (_, i, o, c) :: _ ->
        Some (m.id, { Pricing.input = i /. 1_000_000.; output = o /. 1_000_000.;
                      cached_input = c /. 1_000_000.; source = "discovery" })
      | [] -> None)
    models

(* Blocking fetch of the model listing. Uses the curl binary when present
   (TLS + CA handled by the system), else fails with a clear message. *)
let fetch_listing ~base_url ~api_key ~models_url : Yojson.Basic.t =
  let url = match models_url with Some u -> u | None -> base_url ^ "/models" in
  let tmp = Filename.temp_file "llmproxy-models-" ".json" in
  let args =
    [ "curl"; "-sS"; "-m"; "30"; "-H"; "Authorization: Bearer " ^ api_key;
      "-H"; "Accept: application/json"; "-o"; tmp; url ]
  in
  let pid = Unix.create_process "curl" (Array.of_list args) Unix.stdin Unix.stderr Unix.stderr in
  let _, status = Unix.waitpid [] pid in
  let body = if Sys.file_exists tmp then Util.read_file tmp else "" in
  (try Sys.remove tmp with _ -> ());
  match status with
  | Unix.WEXITED 0 when body <> "" -> Yojson.Basic.from_string body
  | _ -> failwith ("model discovery failed for " ^ url)

let discover ~base_url ~api_key ?models_url () : model list =
  parse_listing (fetch_listing ~base_url ~api_key ~models_url)

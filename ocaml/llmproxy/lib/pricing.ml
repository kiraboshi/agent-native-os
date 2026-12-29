(* Cost model. Prices are stored as USD per token. *)

type price = {
  input : float;          (* USD per token, uncached input *)
  output : float;         (* USD per token, completion *)
  cached_input : float;   (* USD per token, cached input *)
  source : string;        (* "discovery" | "manual" | "import" *)
}

let to_json p : Yojson.Basic.t =
  `Assoc
    [ ("input", `Float p.input);
      ("output", `Float p.output);
      ("cached_input", `Float p.cached_input);
      ("source", `String p.source) ]

let of_json j : price option =
  let open Util in
  match (member_f "input" j, member_f "output" j) with
  | Some i, Some o ->
    Some { input = i; output = o;
           cached_input = (match member_f "cached_input" j with Some c -> c | None -> i);
           source = (match member_s "source" j with Some s -> s | None -> "unknown") }
  | _ -> None

let per_token ~unit ~currency price =
  if unit <> "mtok" && unit <> "token" then failwith ("bad price unit: " ^ unit);
  let rate = if String.uppercase_ascii currency = "USD" then 1.0
    else match String.uppercase_ascii currency with
      | "EUR" -> 1.08 | "GBP" -> 1.27 | _ -> 1.0
  in
  let per_mtok = if unit = "mtok" then price else price *. 1_000_000. in
  per_mtok *. rate /. 1_000_000.

(* Cost of one response from an OpenAI-style usage object. Cached input
   tokens are billed at cached-input price; the rest at input price. *)
let usage_cost_usd (usage : Yojson.Basic.t) (p : price) : float =
  let prompt = match Util.member_i "prompt_tokens" usage with Some i -> i | None -> 0 in
  let cached =
    match Util.member "prompt_tokens_details" usage with
    | Some d ->
      (match Util.member_i "cached_tokens" d with
       | Some c -> c
       | None -> (match Util.member_i "prompt_cache_hit_tokens" usage with
                  | Some c -> c
                  | None -> (match Util.member_i "cached_tokens" usage with Some c -> c | None -> 0)))
    | None ->
      (match Util.member_i "prompt_cache_hit_tokens" usage with
       | Some c -> c
       | None -> (match Util.member_i "cached_tokens" usage with Some c -> c | None -> 0))
  in
  let completion = match Util.member_i "completion_tokens" usage with Some i -> i | None -> 0 in
  let uncached = max 0 (prompt - cached) in
  float_of_int uncached *. p.input
  +. float_of_int cached *. p.cached_input
  +. float_of_int completion *. p.output

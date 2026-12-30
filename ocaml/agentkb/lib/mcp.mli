(** MCP projection of the knowledge service (spec §2.4.4, §5.1).

    JSON-RPC 2.0 over two transports: streamable-http ([POST /kb/mcp], a single
    JSON response per request) and newline-delimited stdio ([agentkb mcp
    --stdio]). The tools are a projection of the same [Http.Api.t]: the same
    strict validator, the same result objects. Tool failures are returned as
    a tool result with [isError: true] carrying the [kb_error] JSON text,
    never as a JSON-RPC transport error. *)

type tool = {
  name : string;
  description : string;
  input_schema : Yojson.Safe.t;
  read_only : bool;
  capability : Store_sig.capability option;   (** Some Admin for agentkb_* write tools; None = read *)
}

(** The 17 [knowledge_*] tools and the 7 [agentkb_*] admin tools, in a stable
    order. *)
val tools : tool list

(** JSON-RPC dispatch of one message object. [auth] decides capability checks
    (an admin tool without the admin capability returns [isError: true] with
    [capability_required]; [Anonymous] is rejected with [missing_key]).
    Notifications (no [id]) produce [None]. *)
val handle_message :
  api:Http.Api.t -> version:string -> auth:Http.auth ->
  Yojson.Safe.t -> Yojson.Safe.t option

(** Streamable-http body handler: a single JSON-RPC request object, or a batch
    array; returns one JSON response (array for a batch, omitting
    notifications). A malformed body is a JSON-RPC [-32700] parse error. *)
val handle_http :
  api:Http.Api.t -> version:string -> auth:Http.auth -> body:string ->
  Yojson.Safe.t

(** One stdio line -> response line option (None for notifications). *)
val handle_line :
  api:Http.Api.t -> version:string -> auth:Http.auth -> line:string ->
  string option

(** Run the stdio loop on [stdin]/[stdout] (blocking reads, flushed writes)
    until EOF. [auth] is the caller identity for every tool call (the CLI
    resolves [AGENTKB_TOKEN] once and calls [Http.Api.authenticate]). *)
val stdio :
  api:Http.Api.t -> version:string -> auth:Http.auth ->
  stdin:in_channel -> stdout:out_channel -> unit

val server_name : string
val server_version : string
val default_protocol_version : string

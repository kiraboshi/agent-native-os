---
type: research
title: "Research: an ocaml-typesystem agent skill for OCaml 5.x + Eio ecosystem"
description: Design notes and evidence for a portable ocaml-typesystem skill.
tags: [ocaml, typesystem, eio, skill, research]
links:
  env: [doc:docs/reference/research/nix-ocaml-env-guidance]
  api: [doc:docs/reference/research/ocaml-api-archaeology-tools]
status: current
last_verified: 2026-12-30
---

# Research: an `ocaml-typesystem` agent skill for OCaml 5.x + Eio ecosystem

Goal: a portable skill (Claude Code / Codex / DeepSeek Harness all read `SKILL.md`
with YAML front matter `name` + `description`) that makes coding agents write
idiomatic OCaml 5.x and stop wasting turns on API guessing, switch lifetimes,
warnings-as-errors and JSON/URI type mismatches.

Prior art (cited in §3): [avsm/ocaml-claude-marketplace](https://github.com/avsm/ocaml-claude-marketplace)
(and its fork [smorimoto/ocaml-claude-marketplace](https://github.com/smorimoto/ocaml-claude-marketplace))
ship an `ocaml-dev` plugin with ~30 skills, including one literally named `ocaml`
("OCaml development guidance for building robust, type-safe applications ... eio, fmt,
logs, cmdliner, yojson, cohttp-eio"), grown out of Anil Madhavapeddy's
[2025 Advent of Agentic Humps](https://anil.recoil.org/notes/aoah-2025.md) and
[Claude OCaml Marketplace](https://anil.recoil.org/notes/aoah-2025-25). Dune itself ships an
[AGENTS.md](https://browse.dgit.debian.org/ocaml-dune.git/tree/AGENTS.md) telling agents to
run `dune fmt`/`dune build`. MCP tooling exists to give agents real type information instead of
grep: [Kakadu/ocaml-mcp](https://github.com/Kakadu/ocaml-mcp) (dune+merlin),
[tmattio/ocaml-mcp](https://github.com/tmattio/ocaml-mcp), [lyrm/atchoum](https://github.com/lyrm/atchoum)
(Merlin-powered Claude Code plugin), [tarides/topup](https://opam.ocaml.org/packages/topup/)
(OCaml toplevel as MCP, typed working memory). A porting agent's `CLAUDE.md` example notes
"an OCaml LSP via MCP ... after you complete a `dune build`"
([ocaml-zulip CLAUDE.md](https://mirror-fsn.tangled.network/xrpc/sh.tangled.git.temp.getBlob?path=ocaml-zulip%2FCLAUDE.md&ref=21d9dc5d7f2c20cfc424ade9a48d70578864e888&repo=did%3Aplc%3Atltbjxh7ssyqingecotojvsp)).

Gap this skill fills: the existing skill is broad; ours is *type-system-first* and
verification-driven ("compiler as oracle"), with an OCaml-5.4/Eio trap list.

---

## 1. SKILL.md skeleton (ready to adapt)

> Snippets are illustrative, not compiled: this host has no OCaml toolchain. Verify exact
> signatures against the installed `.mli` as the skill itself instructs. Line count: < 400.

```markdown
---
name: ocaml-typesystem
description: "Write and port OCaml 5.x (dune 3.x, Eio, cohttp-eio, tls-eio, yojson, cmdliner, alcotest) using the type system and compiler as the primary oracle. Use when creating, porting or debugging OCaml code, reading .mli files, fixing Eio switch/resource lifetimes, warnings-as-errors, or library API mismatches."
---

# OCaml type-system-first workflow

The OCaml compiler is fast, precise and total. Use it instead of guessing APIs.
Every rule below exists because an agent burned turns ignoring it.

## Non-negotiable loop

1. **Read the interface before writing code.** For every library call, open the installed
   `.mli` (find it with `ocamlfind query <pkg>` → `lib/<pkg>/*.mli`, or `opam show <pkg>`),
   or ask `ocaml-mcp`/`merlin`/`ocaml` for the type. Never write a function name from memory.
2. **Write the `.mli` (or a `let _ : sig ... end = ...` type constraint) first.** A module
   boundary turns internal errors into local ones and documents intent.
3. **Compile after every small step**: `dune build 2>&1 | head -40`. Fix the *first* error;
   later errors are usually cascades. Re-run until clean.
4. **Type errors are data.** "This expression has type X but an expression was expected of type Y"
   tells you the exact conversion needed (`X` may be a subtype; check with `(e :> t)`).
   Use `-dsource`/`-dtypedtree` or a `let () = ignore (f : A.t -> B.t)` probe to test a hypothesis.
5. **Probe the API cheaply.** `ocaml` toplevel with `#require "<pkg>"` (utop) or a 3-line
   `let _ = Cohttp_eio.Body.to_string` in a scratch file + `dune build` is faster than web search.
   If a function "doesn't exist", check the *module* the type actually lives in:
   `Http.Header.get`, not `Response.get`.
6. **Run the tests**: `dune runtest` (alcotest), then `dune build @all @fmt --auto-promote`
   only if fmt is configured. Never finish with failing warnings or unformatted code.

## Do

- Enable strict warnings in `dune` (dev profile makes them errors by default, see Dune
  [FAQ](https://dune.readthedocs.io/en/stable/faq.html) and
  [profiles](https://dune.readthedocs.io/en/stable/reference/dune-workspace/profile.html)):
  `(flags (:standard -w +a-4-40-41-42-44-45-48-70))` and make warning 8 (non-exhaustive match)
  and 11 (unused match case) fatal (`@8 @11`).
- Pattern-match on every variant you own without `_` catch-alls; let the compiler find new
  cases when a library adds constructors.
- Let types drive the design: concrete records for your own data, variants for states,
  `result` for fallible functions, `option` only for "absent".
- Use labelled arguments exactly as the `.mli` declares (`~sw`, `~net`, `~env`); pass `~sw` down
  to everything that creates resources.
- Use `Eio.Switch.run` around any code that creates resources (connections, fibers, streams)
  that must not outlive the call.
- For JSON: define a concrete record type and one `of_yojson`/`to_yojson` pair (hand-written
  or `[@@deriving yojson]`), and never let `Yojson.Safe.t` polymorphic variants leak into logic.
- For HTTP: `Cohttp_eio.Body.t` is `Eio.Flow.source_ty Eio.Resource.t` — read it with
  `Eio.Buf_read.of_flow ~max_size ... body |> Eio.Buf_read.take_all`; write with
  `Server.respond ~status ~body:...` or the `writer` closure.
- For URI query: `Uri.add_query_param`/`Uri.with_query'` take `(string * string) list`;
  `Uri.with_query` takes `(string * string list) list` (see
  [mirage/ocaml-uri#18](https://github.com/mirage/ocaml-uri/issues/18)).
- Convert floats explicitly: `Float.round` returns a float rounded to the nearest integer
  (ties away from zero, [stdlib docs](https://ocaml.org/manual/4.12/api/Stdlib.Float.html));
  `int_of_float (Float.round x)` if you need an int; `Printf.sprintf "%.2f"` for display.

## Don't

- Don't invent APIs ("`Body.to_string`", "`Response.get`"). If it's not in the `.mli`, it
  doesn't exist in that backend. `cohttp-eio` deliberately has *no* `Body.to_string`
  ([Cohttp_eio.Body docs](https://mirage.github.io/ocaml-cohttp/cohttp-eio/Cohttp_eio/Body/index.html)).
- Don't create a connection/client with a switch that ends before you use it. A switch
  frees everything created under it when its body returns; the resource "cannot outlive its
  switch" ([Eio.Switch](https://ocaml.github.io/odoc/eio/eio/Eio/Switch/index.html)).
  If a client connection dies after the first request, the switch is the suspect.
- Don't add `[@warning "-..."]` or `-w -a` to silence a warning you don't understand; fix
  the cause (add a case, remove dead code, annotate the type).
- Don't use polymorphic variants (`` `Assoc ``) for domain data just because Yojson returns them;
  convert at the boundary.
- Don't use `open` of two modules that both define `get`, `t`, `make`; use qualified names.
- Don't pass `Unix` blocking I/O into Eio code; use `Eio.Path`, `Eio.Net`, `Eio.Time`.
- Don't rely on `String.length`/`= ` for equality of JSON-derived values; structural
  comparison of polymorphic variants is fine but slow; compare concrete types.
- Don't write `let _ = ...` to "check" types in library code; use `let () = ignore (x : t)` in
  a test or scratch file.

## First-class modules and Eio resources (the hard part)

Eio models capabilities as `'a Eio.Resource.t` where `'a` is a *row* of capability tags.
The implementation is hidden in an extension constructor and recovered with a first-class
module:

```ocaml
(* Body.t = Eio.Flow.source_ty Eio.Resource.t *)
let read_body (body : Cohttp_eio.Body.t) =
  let module R = (val Eio.Resource.get body Eio.Flow.Pi.Source) in
  let buf = Eio.Buf_read.of_flow ~max_size:(1024 * 1024 * 64) body in
  Eio.Buf_read.take_all buf
```

- `Eio.Resource.get r ops` : `'a Eio.Resource.t -> 'a Eio.Resource.pi -> (module ...)`.
- `Cohttp_eio.Server.response` is `writer -> unit`, where `writer = Http.Request.t * IO.oc`
  (an `Eio.Buf_write.t`); call `Server.respond () ~status ~body:...` instead of touching it.
- When you need to pass an `Eio.Flow.two_way` (e.g. TLS), keep the exact type the `.mli`
  asks for: `Cohttp_eio.Client.make ~https:... net` expects
  `Uri.t -> 'a Eio.Net.stream_socket_ty Eio.Std.r -> _ Eio.Flow.two_way`.
- `Tls_eio.client_of_flow ?host config flow` wraps a flow; do not `Obj.magic`.

## Eio switch lifetime checklist

- [ ] Every `Client.make`, `Client.call ~sw`, `Net.connect ~sw`, `Fiber.fork ~sw`,
      `Net.listen ~sw` uses a switch that lives **at least as long as the resource**.
- [ ] A per-request helper that returns a value (not a live flow) can create its own
      `Eio.Switch.run` *inside*, so the connection is closed after the response is read.
- [ ] Reading the body fully before returning keeps the connection usable; if you must
      return early, drain or close it (`Body` is a source, `Eio.Flow.copy` to `Eio.Sink.drain`).
- [ ] `Eio.Cancel.protect` around cleanup that must run on cancellation.
- [ ] Tests wrap Eio code in `Eio_main.run @@ fun env -> ...`; calling Eio primitives outside
      the event loop raises `Effect.Unhandled`.

## Warnings-as-errors discipline

Dune's default `dev` profile treats warnings as errors and enables `@a`-style flags
(`-w @a-4-29-40-...`); the `release` profile does not
([Dune profiles](https://dune.readthedocs.io/en/stable/reference/dune-workspace/profile.html),
[FAQ](https://dune.readthedocs.io/en/stable/faq.html)). Keep `dev` strict; never ship with
`--profile release` to hide warnings. For a new warning:
1. Read the message; 2. add the missing match case; 3. if it is genuinely intentional
(an unused parameter in a callback), prefix it with `_` or use `[@warning "-unused-value-declaration"]`
on the single expression, with a comment.

## Library traps (OCaml 5.4 / current opam)

- **Floats**: `Float.round 2.5 = 3.0` (ties away from zero), `round` is not `int`;
  `Float.to_int` truncates. For JSON numbers use `Yojson.Safe.Util.to_float`.
- **Strings**: OCaml strings are byte arrays, not UTF-8; `String.length` is bytes. Use
  `String.concat`/`Buffer`; avoid `^` in loops.
- **JSON**: `Yojson.Safe.t` is ``[ `Null | `Bool ... | `Assoc ... ]``; use
  `Yojson.Safe.Util.member "key" json |> to_string_option` and pattern-match `Error`/`Type_error`.
  `Yojson.Safe.from_string` raises `Yojson.Json_error` — wrap with `try ... with`.
- **URI**: `Uri.of_string` never raises for most inputs; `Uri.host` is `string option`.
  `Uri.add_query_param'` takes `(string * string)`; `Uri.query` returns
  `(string * string list) list`.
- **HTTP headers**: `Http.Header.get h "content-type"` returns `string option` (case-insensitive);
  `Cohttp.Response.status` is a polymorphic variant ``[ `OK | `Not_found | ... ]``.
- **Cmdliner 2.x**: use `Cmd.v (Cmd.info "name" ~version) term` and `Cmd.eval'`/`Cmd.eval`;
  `Term.exit_status_of_result` is deprecated in 2.0
  ([cmdliner 2.0 CHANGES](https://ocaml.org/p/cmdliner/2.0.0/CHANGES.html)).
- **TLS RNG**: with `mirage-crypto-rng.unix` call `Mirage_crypto_rng_unix.use_default ()`
  once before the first handshake; `mirage-crypto-rng-eio` initialize is deprecated
  ([mirage-crypto-rng 1.2.0 CHANGES](https://ocaml.org/u/4246b3c9683fc8e8615b1e61d8e915d8/mirage-crypto-rng/1.2.0/doc/CHANGES.html)).
- **ca-certs**: `Ca_certs.authenticator ()` returns `(X509.Authenticator.t, [> `Msg of string]) result`.

## Testing with dune + alcotest

```dune
(test
 (name test_router)
 (libraries alcotest eio_main cohttp-eio yojson mylib))
```

```ocaml
let test_round () =
  Alcotest.(check int) "round" 3 (int_of_float (Float.round 2.5))

let test_http () =
  Eio_main.run @@ fun env ->
  let net = Eio.Stdenv.net env in
  Eio.Switch.run @@ fun sw ->
  (* start server on 127.0.0.1:0, make one request, assert body *)
  Alcotest.(check string) "body" "ok" body

let () =
  Alcotest.run "suite" [
    Alcotest.test_case "round" `Quick test_round;
    Alcotest.test_case "http" `Quick test_http;
  ]
```

Rules: pure functions get `check`/`check bool` tests; Eio tests always go through
`Eio_main.run`; use `~sw` per test; never bind a fixed port in tests (use `Eio.Net.listen`
with `reuse_addr:true` and `sockaddr:(`` `Tcp (Ipaddr.V4.loopback, 0) ``), read back the port).

## When stuck: ask the compiler, then the tools

- `dune build @check` (or `dune build 2>&1 | grep -m1 Error -A5`).
- `ocamlfind query -format "%d/%p" <pkg>` to locate `.mli`.
- `merlin` (`ocamlmerlin single type-enclosing -position ... -filename ...`) or an OCaml MCP
  server (`ocaml-mcp`, `atchoum`, `topup`) for exact inferred types.
- `opam show <pkg> --field=version` and the package's `CHANGES.md` for deprecations.
```

---

## 2. OCaml-5 / ecosystem failure modes worth encoding

Each: symptom → minimal fix. All verified against the cited `.mli`/docs or source.

1. **`Body.to_string` does not exist (cohttp-eio)**. `Cohttp_eio.Body.t = Eio.Flow.source_ty Eio.Resource.t`
   ([Body docs](https://mirage.github.io/ocaml-cohttp/cohttp-eio/Cohttp_eio/Body/index.html)).
   ```ocaml
   let read_body (body : Cohttp_eio.Body.t) =
     Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all)
   ```
2. **`Response.get` does not exist**. Headers live on `Http.Header`:
   ```ocaml
   match Http.Header.get (Http.Response.headers resp) "content-type" with
   | Some ct -> ... | None -> ...
   ```
   ([Header docs](https://mirage.github.io/ocaml-cohttp/cohttp/Cohttp/Header/index.html))
3. **`Server.writer` closure type**. `type response = writer -> unit`, `writer = Http.Request.t * IO.oc`
   ([Server docs](https://mirage.github.io/ocaml-cohttp/cohttp-eio/Cohttp_eio/Server/index.html)).
   Use the helper:
   ```ocaml
   Server.make ~callback:(fun _conn req body ->
     let _ = req in
     Server.respond_string ~status:`OK ~body:"ok" ())
   ```
4. **Client connection closed when switch ends**. `Eio.Switch.run` closes everything created
   under it; the resource cannot outlive its switch
   ([Eio.Switch](https://ocaml.github.io/odoc/eio/eio/Eio/Switch/index.html)).
   ```ocaml
   let with_client ~env f =
     Eio_main.run @@ fun env ->
     Eio.Switch.run @@ fun sw ->
     let client = Cohttp_eio.Client.make ~https:None (Eio.Stdenv.net env) in
     f ~sw client
   ```
   For a per-request call inside a long-lived server, open an inner `Eio.Switch.run` so the
   socket closes after the body is read (pattern from a real fix:
   [masc@013faa6](https://github.com/jeong-sik/masc/commit/013faa61a74f9825599e00627f5beaacc98bd836)).
5. **TLS client setup**. `Client.make ~https` expects a function `Uri.t -> flow -> two_way`;
   build it from `Ca_certs.authenticator` + `Tls.Config.client` + `Tls_eio.client_of_flow`
   (upstream example: [cohttp-eio client_proxy.ml](https://raw.githubusercontent.com/mirage/ocaml-cohttp/refs/heads/main/cohttp-eio/examples/client_proxy.ml);
   also packaged as [https-eio](https://ocaml.org/p/https-eio/0.1.0)).
6. **Unseeded RNG**. Before any TLS handshake: `Mirage_crypto_rng_unix.use_default ()`
   (mirage-crypto-rng 1.2.0 CHANGES, link above). Without it the handshake raises.
7. **`Float.round` returns float, rounds half away from zero**
   ([Stdlib.Float](https://ocaml.org/manual/4.12/api/Stdlib.Float.html)).
   ```ocaml
   let percent x = int_of_float (Float.round (x *. 100.))  (* or Printf.sprintf "%.0f%%" *)
   ```
8. **JSON polymorphic variants leak**. `Yojson.Safe.t` is a poly-variant; define concrete types:
   ```ocaml
   type msg = { role : string; content : string }
   let of_yojson j = match Yojson.Safe.Util.(j |> member "role" |> to_string_option,
                                             j |> member "content" |> to_string_option) with
     | Some role, Some content -> Ok { role; content }
     | _ -> Error "bad msg"
   ```
   ([Yojson intro](https://www.funcp.org/intro-to-yojson)).
9. **`Uri.with_query` vs `with_query'`**. Unprimed takes `(string * string list) list`,
   primed takes `(string * string) list` ([mirage/ocaml-uri#18](https://github.com/mirage/ocaml-uri/issues/18)).
   ```ocaml
   let u = Uri.add_query_param' (Uri.of_string "http://x/y") ("q", "1")
   ```
10. **Warnings-as-errors in dune dev profile** ([Dune FAQ](https://dune.readthedocs.io/en/stable/faq.html)).
    Non-exhaustive match (warning 8) and fragile match (warning 4) are errors. Fix by adding
    cases; to keep warning 4 enabled but not fatal for a boundary match, use
    `(flags (:standard -w +a-4))` — never `-w -a`.
11. **Fragile catch-all hides new constructors** (warning 4). Remove `_ -> ...` from matches
    on your own variants so the compiler points at every site when a constructor is added.
12. **`open` collision**: `open Cohttp` and `open Cohttp_eio` both bring `Body`, `Server`,
    `Client`. Use module-qualified calls (`Cohttp_eio.Body`, `Cohttp_eio.Client.make`).
13. **Cmdliner 2.0 API** (`Term.exit` removed/deprecated; `Cmd.make` preferred over `Cmd.v` for
    heavy constructors, [CHANGES](https://ocaml.org/p/cmdliner/2.0.0/CHANGES.html)).
    ```ocaml
    let cmd = Cmd.v (Cmd.info "proxy" ~version:"0.1") term in
    exit (Cmd.eval' cmd)
    ```
14. **Eio primitives outside event loop** → `Effect.Unhandled`. Wrap tests in
    `Eio_main.run` ([masc@30446fc](https://github.com/jeong-sik/masc/commit/30446fc573c77081730b348287f71f2c12eb4152)).
15. **cohttp-eio streaming response**: `Server.respond ~body:<Eio.Flow.source>` streams while
    the source is open; close it in `Eio.Path.with_open_in` scope
    ([server2.ml example](https://github.com/mirage/ocaml-cohttp/commit/master)).
16. **Blocking stdlib I/O in Eio** (`Unix.read`, `In_channel`) stalls the domain; use
    `Eio.Path.with_open_in`, `Eio.Buf_read`, `Eio.Net`.
17. **`cohttp-eio` requires `eio_main` for the event loop**; `Eio_main.run` is the entry point,
    `Eio.Stdenv.{net,fs,clock}` are capabilities, not globals.

---

## 3. Evidence / links

- OCaml Claude marketplaces: [avsm](https://github.com/avsm/ocaml-claude-marketplace),
  [smorimoto fork](https://github.com/smorimoto/ocaml-claude-marketplace),
  `ocaml` skill description on [SkillsMP](https://skillsmp.com/creators/avsm/ocaml-claude-marketplace/plugins-ocaml-dev-skills-ocaml).
- Anil Madhavapeddy's agentic OCaml notes: [Advent of Agentic Humps 2025](https://anil.recoil.org/notes/aoah-2025.md),
  [Claude OCaml Marketplace](https://anil.recoil.org/notes/aoah-2025-25), [devcontainer note](https://anil.recoil.org/notes/ocaml-claude-dev).
- Dune agent guidance: [dune AGENTS.md](https://browse.dgit.debian.org/ocaml-dune.git/tree/AGENTS.md),
  [Dune FAQ (warnings fatal by default)](https://dune.readthedocs.io/en/stable/faq.html),
  [Dune profiles](https://dune.readthedocs.io/en/stable/reference/dune-workspace/profile.html).
- OCaml MCP / tooling: [Kakadu/ocaml-mcp](https://github.com/Kakadu/ocaml-mcp),
  [tmattio/ocaml-mcp](https://github.com/tmattio/ocaml-mcp), [lyrm/atchoum](https://github.com/lyrm/atchoum),
  [tarides/topup](https://opam.ocaml.org/packages/topup/).
- Workflow posts: [discuss.ocaml.org "Vibe-coding in OCaml"](https://discuss.ocaml.org/t/vibe-coding-in-ocaml-a-bleg-from-a-retiree/18216/10),
  [ocaml-zulip CLAUDE.md](https://mirror-fsn.tangled.network/xrpc/sh.tangled.git.temp.getBlob?path=ocaml-zulip%2FCLAUDE.md&ref=21d9dc5d7f2c20cfc424ade9a48d70578864e888&repo=did%3Aplc%3Atltbjxh7ssyqingecotojvsp).
- cohttp-eio docs: [Body](https://mirage.github.io/ocaml-cohttp/cohttp-eio/Cohttp_eio/Body/index.html),
  [Server](https://mirage.github.io/ocaml-cohttp/cohttp-eio/Cohttp_eio/Server/index.html),
  [Client](https://mirage.github.io/ocaml-cohttp/cohttp-eio/Cohttp_eio/Client/index.html),
  [Header](https://mirage.github.io/ocaml-cohttp/cohttp/Cohttp/Header/index.html),
  [client_proxy.ml](https://raw.githubusercontent.com/mirage/ocaml-cohttp/refs/heads/main/cohttp-eio/examples/client_proxy.ml),
  [cohttp 6.3.0 CHANGES](https://ocaml.org/p/cohttp-eio/6.3.0/CHANGES.html).
- Eio: [Eio.Switch docs](https://ocaml.github.io/odoc/eio/eio/Eio/Switch/index.html),
  [switches issue #548](https://github.com/ocaml-multicore/eio/issues/548).
- OCaml 5.4: [release notes](https://ocaml.org/releases/5.4.0), [changelog](https://ocaml.org/changelog/2025-10-09-ocaml-540).
- stdlib Float rounding: [Stdlib.Float](https://ocaml.org/manual/4.12/api/Stdlib.Float.html).
- URI query: [mirage/ocaml-uri#18](https://github.com/mirage/ocaml-uri/issues/18).
- mirage-crypto RNG: [mirage-crypto-rng 1.2.0 CHANGES](https://ocaml.org/u/4246b3c9683fc8e8615b1e61d8e915d8/mirage-crypto-rng/1.2.0/doc/CHANGES.html).
- cmdliner 2.0: [CHANGES](https://ocaml.org/p/cmdliner/2.0.0/CHANGES.html).
- Yojson: [Intro to Yojson](https://www.funcp.org/intro-to-yojson).
- Real-world agent fixes: [masc cohttp-eio lifetime](https://github.com/jeong-sik/masc/commit/013faa61a74f9825599e00627f5beaacc98bd836),
  [masc Eio_main tests](https://github.com/jeong-sik/masc/commit/30446fc573c77081730b348287f71f2c12eb4152).

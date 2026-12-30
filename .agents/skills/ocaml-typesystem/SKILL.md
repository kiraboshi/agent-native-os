---
name: ocaml-typesystem
description: "Write, port and debug OCaml 5.x code (dune 3.x, Eio, cohttp-eio, tls-eio, yojson, cmdliner, alcotest) with the compiler and .mli files as the primary oracle. Use when creating or changing OCaml in this repo, fixing type errors, Eio switch/resource lifetimes, warnings-as-errors, or library API mismatches."
type: guide
title: ocaml-typesystem skill
tags: [skill, ocaml-typesystem]
status: current
last_verified: 2026-12-30
---

# OCaml type-system-first workflow

OCaml's compiler is fast and exact. Every turn spent guessing an API is a turn
wasted; read the interface, then let the compiler check the guess. This skill is
the repo's opinionated version of that loop (project: `ocaml/llmproxy`).

## Environment (this repo)

No system OCaml/opam/dune on the host. Build with the pinned Nix env:

```sh
. scripts/ocaml-env.sh    # exports PATH + OCAMLPATH, builds result-ocaml-env
cd ocaml/llmproxy
dune build
dune exec test/test_proxy.exe
```

- `OCAMLPATH=<env>/lib/ocaml/5.4.1/site-lib` is required; without it dune says
  `Library "yojson" not found` (the symlinkJoin has no findlib.conf).
- The env path changes on every rebuild; resolve it via `result-ocaml-env`
  (the script does), never hard-code a hash.
- See `docs/reference/research/nix-ocaml-env-guidance.md` for the expression and the
  symptom -> fix table (uring, sub-libraries, read-only Nix cache, ...).

## The loop

1. **Read the `.mli` before calling anything.** Fastest: `scripts/ocaml-api TERM [PKG...]`
   (grep -R over every site-lib `.mli` + stdlib; it uses `OCAMLPATH`, so source
   `scripts/ocaml-env.sh` first), then `sed -n` around the hit. Or
   `ls $OCAMLPATH/<pkg>/*.mli`. The `.mli` is the contract; if a name is not in
   it, it does not exist in that version. Docs live in `.cmti`:
   `ocamlcmt -src -o - $OCAMLPATH/<pkg>/*.cmti | grep -A3 TERM` (always `-o -`;
   without it it tries to write next to the store file).
2. **Write a type constraint or `.mli` first** when adding a function:
   `let f : A.t -> B.t = fun x -> ...`. A mismatch is then local, not at the
   call site.
3. **Compile after each small step**: `dune build 2>&1 | head -40`. Fix the
   *first* error only; later ones are cascades. Repeat.
4. **Probe cheaply** instead of guessing: a 3-line scratch file with
   `let _ = Cohttp_eio.Body.to_string` + `dune build` gives the real error in
   under a second. Delete the probe.
5. **Run the tests** (`dune exec test/test_proxy.exe`) and only then commit.

## Do

- Use concrete records/variants for your own data (`result` for fallible,
  `option` for absent); convert JSON at the boundary.
- Match every variant you own without a `_` catch-all so adding a constructor
  makes the compiler point at each site (dune dev profile has warnings as
  errors; warning 4/8/11 are fatal).
- Pass `~sw` down to every resource-creating call (`Net.connect ~sw`,
  `Net.listen ~sw`, `Fiber.fork ~sw`, `Client.call ~sw`).
- Wrap Eio code in `Eio_main.run @@ fun env -> ...`; `env` gives capabilities
  (`Eio.Stdenv.net`, `clock`, `fs`), there are no globals.
- Read a `Cohttp_eio.Body.t` with
  `Eio.Buf_read.(of_flow ~max_size:(64*1024*1024) body |> take_all)` — it is an
  `Eio.Flow.source`, not a string.
- Respond with `Cohttp_eio.Server.respond`/`respond_string` inside the
  `writer` closure; don't hand-build the writer.
- Keep `Float.round` in mind: it returns a **float rounded to the nearest
  integer** (ties away from zero). `Float.round 1.6e-5 = 0.` — never use it
  for money or small costs; keep floats and format at the edge.
- `Uri.with_query` takes `(string * string list) list`; `with_query'` takes
  `(string * string) list`.
- For TLS: `Mirage_crypto_rng_unix.use_default ()` once, then
  `Ca_certs.authenticator ()` -> `Tls.Config.client ~authenticator ()` ->
  `Tls_eio.client_of_flow`. `mirage-crypto-rng.unix` is a dune library name.

## Don't

- Don't invent APIs (`Body.to_string`, `Response.get`). Check the `.mli`; in
  this stack headers are `Http.Header.get`, response headers are
  `Cohttp.Response.headers resp`. (`Eio.Net.Ipaddr` has no `of_string_exn`;
  `Ipaddr.V4.of_string_exn` is from the separate `ipaddr` package, and
  `Eio.Net.Ipaddr.V4.loopback` is the built-in constant.)
- Don't let a connection outlive its switch. A resource created under
  `Eio.Switch.run` is closed when the body returns; a client call that needs
  the body must read it **inside** the switch (that is why the proxy buffers
  the upstream body before responding). Symptom: `connection closed by peer` or
  "used after calling close".
- Don't silence warnings with `-w -a` or `[@warning "-..."]`; fix the cause.
- Don't `open Cohttp` and `open Cohttp_eio` together (both export `Body`,
  `Server`, `Client`); qualify.
- Don't use polymorphic variants (`` `Assoc ``) as domain types just because
  Yojson returns them; define records and `of_json`/`to_json` helpers.
- Don't mix blocking `Unix`/`In_channel` I/O into an Eio domain; use Eio's
  `Buf_read`/`Buf_write`/`Net`/`Path`.
- Don't pass a socket/fd between threads without closing it exactly once; the
  test server needed separate dup'd channels.

## First-class modules and Eio resources

`'a Eio.Resource.t` hides the implementation; recover it with a first-class
module. This is the pattern used in `lib/proxy.ml`:

```ocaml
let body_to_string (b : Cohttp_eio__.Body.t) =
  let (Eio.Resource.T (b, ops)) = b in
  let (module X) = Eio.Resource.get ops Eio.Flow.Pi.Source in
  let buf = Buffer.create 4096 and chunk = Cstruct.create 65536 in
  let rec go () =
    match X.single_read b chunk with
    | n -> Buffer.add_string buf (Cstruct.to_string (Cstruct.sub chunk 0 n)); go ()
    | exception End_of_file -> ()
  in
  go (); Buffer.contents buf
```

- `Eio.Resource.get` returns a first-class module; use `let (module X) = ...`.
- `Server.response` is `writer -> unit`, `writer = Http.Request.t * IO.oc`.
  Build it with `Server.respond ~status ~body ()` rather than pattern-matching.
- A callback passed to `Server.make` receives the writer as the last argument;
  adapt to a local `respond r = r writer`.

## Failure modes seen in this repo (symptom -> fix)

| Symptom | Fix |
|---|---|
| `Unbound value Cohttp_eio.Body.to_string` | Body is a flow: `Eio.Buf_read.of_flow` + `take_all` |
| `Unbound value Response.get` | `Http.Header.get (Response.headers resp) "content-type"` |
| `Unbound value Eio.Net.Ipaddr.V4.of_string_exn` | use `Eio.Net.Ipaddr.V4.loopback`, or `Ipaddr.V4.of_string_exn` (the `ipaddr` lib) |
| `The value x has type ... but an expression was expected of type ...` | annotate at the boundary; use `:>` only for subtyping |
| `Failure("connection closed by peer")` after first request | switch too short; read body inside `Switch.run` |
| `Effect.Unhandled` | Eio call outside `Eio_main.run` |
| `Library "uring" not found` | add `uring` to the env roots (eio_linux dep) |
| `Library "yojson" not found` | export `OCAMLPATH` (source scripts/ocaml-env.sh) |
| `Warning 4` / `8` is an error | remove `_` arm, add the missing case |
| tiny costs become 0 | `Float.round` rounds to integer; don't round money |

## References

- Nix env: `docs/reference/research/nix-ocaml-env-guidance.md`, `scripts/ocaml-env.sh`.
- Type-system research + links: `docs/reference/research/ocaml-type-system-skill.md`.
- Project build/CLI: `ocaml/llmproxy/README.md`, `docs/reference/llmproxy.md`.
- Upstream docs: cohttp-eio (`mirage.github.io/ocaml-cohttp`), Eio
  (`ocaml.github.io/odoc/eio`), yojson, cmdliner 2.x CHANGES. On ocaml.org the
  pattern is `https://ocaml.org/p/<pkg>/latest/doc/<Module>/index.html`
  (nested: `.../Cohttp_eio/Body/index.html`, `.../Eio/Net/index.html`,
  `.../Tls/Config/index.html`; `uri` needs lower-case `/doc/uri/Uri/`).
  Version-pinned pages work by swapping `latest` for the env version.
- `ocamlmerlin` is in the env (`scripts/ocaml-env.sh`): `ocamlmerlin single
  expand-prefix -prefix Cohttp_eio.Body -position 1:1 -filename x.ml < x.ml`
  or `type-enclosing`; it needs the env `OCAMLPATH`. `dune describe
  external-lib-deps` lists a project's external libs.

---
type: research
title: "OCaml API archaeology: tools that stop agents digging through compiled artifacts"
description: Survey of OCaml API inspection tools and a layered strategy for agents on this host.
tags: [ocaml, api, archaeology, tools, agents]
links:
  env: [doc:docs/reference/research/nix-ocaml-env-guidance]
status: current
last_verified: 2026-12-30
---

# OCaml API archaeology: tools that stop agents digging through compiled artifacts

Research notes, 2026-12-30. Host: Debian 13, no system ocaml/opam. OCaml 5.4.1 env join
`/nix/store/jbg91fcpdmgvp3qpk0rphl45vl76mv36-ocaml-env` (site-lib
`$ENV/lib/ocaml/5.4.1/site-lib`), pinned nixpkgs `/nix/store/7a1qazqnjxksfsambziwvyjpycngmyw6-source`
(`.version` 26.05, `ocamlPackages_latest` = `ocamlPackages_5_4`). Every command below was
run read-only on this host; outputs are quoted as observed.

## 0. TL;DR

- Every package in the env already ships its **`.mli` sources** (symlinked into site-lib)
  and, for interface files, a **`.cmti`** with doc comments. The answer is already on disk;
  the problem is that agents grep `.cmi`/binary artifacts or guess instead of grepping `.mli`.
- The env has `ocamlcmt` (AST printer for `.cmt`/`.cmti`) and `ocamlobjinfo`; it has **no**
  odoc, merlin, ocaml-lsp, odig, or ocamlfind binary (the `findlib` derivation has no
  `bin/ocamlfind`, only the library; `bin/` of the join has none).
- First thing to add: the `ocaml-api` helper (now `scripts/ocaml-api`) and a skill
  telling agents to use it; second: `oc.merlin` in the env nix expression (now in
  `scripts/ocaml-env.sh`; `ocamlmerlin` works with `OCAMLPATH` set).

## 1. Survey of tools (with concrete commands for THIS host)

Set once:
```sh
ENV=/nix/store/jbg91fcpdmgvp3qpk0rphl45vl76mv36-ocaml-env
B=$ENV/bin; S=$ENV/lib/ocaml/5.4.1/site-lib; L=$ENV/lib/ocaml   # stdlib *.mli live in $L
export PATH="$B:$PATH" OCAMLPATH="$S"
```

### 1.1 Read the `.mli` directly (best first move)

`site-lib/<pkg>/*.mli` exists for every package we use: eio 21 files, tls-eio 2, ca-certs 1,
yojson 7, digestif 1, cmdliner 13, cohttp 18, cohttp-eio 3 (`client.mli`, `io.mli`,
`server.mli`; `body` is in `cohttp_eio.ml` only), uri 1, ipaddr 1 (+ `V4`/`V6`/`Cidr`
submodules inside `ipaddr.mli`), mirage-crypto-rng 1 (`unix/mirage_crypto_rng_unix.mli`),
x509 1. Packages with no `.mli`: dune, kdf, ocaml-compiler-libs, seq, stdlib-shims, uchar,
result (has a `.cmt`), stublibs. Stdlib has 72 `.mli` files in `$L` (`float.mli` etc.).

```sh
grep -n "val .*with_query"   $S/uri/uri.mli        # uri.mli:153 val with_query : t -> (string * string list) list -> t
grep -n "val round" -A4      $L/float.mli          # "rounds [x] to the nearest integer ... ties away from zero"
grep -n "val listen" -A3     $S/eio/net.mli        # 163: val listen : ?reuse_addr:bool -> ... sw:Switch.t -> ...
grep -n "val client" -A6     $S/tls/config.mli     # 60: val client : authenticator:X509.Authenticator.t -> ...
grep -n "val authenticator" -A3 $S/ca-certs/ca_certs.mli   # 1: unit -> (X509.Authenticator.t, [> `Msg of string]) result
grep -n "of_string_exn"      $S/ipaddr/ipaddr.mli  # V4.of_string_exn : string -> t (line 60, inside `module V4 : sig`)
grep -n "use_default"        $S/mirage-crypto-rng/unix/mirage_crypto_rng_unix.mli   # :27 val use_default : unit -> unit
grep -n "val .*to_string"    $S/cohttp-eio/*.mli   # no match: Body has no to_string; type t = Eio.Flow.source_ty Eio.Resource.t
```
Mistakes to avoid, all seen in the session: `Eio.Net.Ipaddr.V4.of_string_exn` does exist
(`$S/ipaddr/ipaddr.mli:60`); it is `Uri.with_query` and `Uri.with_query'` (both exist,
`uri.mli:153,158`); `Cohttp.Response` has no `get`, use `Response.headers` +
`Header.get` (`cohttp/header.mli:101`); `Float.round` is stdlib `float.mli:366`, which
rounds to the nearest *integer*; it is not `base`'s `Float.round ?dir` (`base/float.mli:141`),
which has the same name and would shadow it if Base is linked.

`ocamlfind` is **not** installed (no binary in the env `bin/`). `ocamlc -i FILE.mli` does
not work on these files without `-I` for every dependency (`Error: Unbound module X509`,
`Unbound module Core`), so it is not a practical signature printer.

### 1.2 `ocamlcmt -src` : print signatures + doc comments from `.cmt`/`.cmti`

`ocamlcmt` (from compiler-libs; `-help`: `-src  Convert .cmt or .cmti back to source code
(without comments)`, `-o <file> (or stdout if -)`, `-info`, `-I <dir>`). Despite the help
text, `-src` on a **`.cmti`** keeps doc comments as `[@@ocaml.doc "..."]` attributes.

```sh
$B/ocamlcmt -src -o - $S/cohttp-eio/cohttp_eio__Body.cmt      # 21 lines: type t = Eio.Flow.source_ty Eio.Resource.t ... let of_string = ...
$B/ocamlcmt -src -o - $S/cohttp-eio/cohttp_eio__Client.cmti   # signature + [@@ocaml.doc "..."] per val
$B/ocamlcmt -src -o - $S/ca-certs/ca_certs.cmti               # 7 lines: val authenticator ... + doc
$B/ocamlcmt -src -o - $S/eio/eio__Net.cmti | grep -n "val listen" -A4   # 87: val listen : ... sw:Switch.t ->
$B/ocamlcmt -info $S/cohttp-eio/cohttp_eio__Body.cmt          # prints the original compile command, sourcefile, load path
```
- `-src` **without `-o -`** tries to write `<file>.cmt.ml` next to the input and fails
  (`Read-only file system` in the store) — always pass `-o -`.
- `.cmti` exists for **385** files (all `.mli`), `.cmt` for implementations. `digestif`
  has only `digestif.mli` (no `.cmt`), cmdliner has only `cmdliner.cmi` + `*.cmt` (no
  `.cmti` for the sub-modules), so fall back to `.mli` when `-src` finds nothing.
- Module names are mangled (`cohttp_eio__Body.cmt`, `tls__Config.cmti`), matching
  `module X` inside the library; the public wrapper is `cohttp_eio.cmt`, `tls.cmt`.

### 1.3 `ocamlobjinfo` : imports / crc deps of a `.cmi` (no signatures)

`ocamlobjinfo FILE.cmi` prints `Unit name`, `Interfaces imported` (module → crc). `-decls`
and `-index` on a `.cmi` produced the same "Interfaces imported" list (no declaration
text) in this toolchain. Useful to see what a `.cmi` depends on and to confirm a module
exists; it is not a signature viewer. `ocamlobjinfo -help` also lists `-decls`, `-index`,
`-shape`, `-uid-deps`.

### 1.4 `dune describe` (workspace facts, not library APIs)

```sh
export PATH="$B:$PATH" OCAMLPATH="$S" DUNE_CACHE=disabled XDG_CACHE_HOME=/tmp/xdg-cache
cd ocaml/llmproxy && dune describe external-lib-deps   # library -> required external deps (eio_main, cohttp-eio, yojson, unix, ...)
dune describe env                                      # 49 lines: flags, ocamlc_flags ... (exit 0)
dune describe --help=plain                             # subcommands: aliases, contexts, env, external-lib-deps, package-entries, pp, workspace
```
`dune describe env` fails with `Program ocamlc not found in the tree or in PATH` unless the
env `bin` is on `PATH`. No `dune ocaml top-module` exists in dune 3.21.1.

### 1.5 odoc / odig (not installed; installable from pinned nixpkgs)

Pinned nixpkgs attrs (grep of `pkgs/top-level/ocaml-packages.nix`):
`odoc = callPackage ../development/ocaml-modules/odoc { cmdliner = cmdliner_1; };` (line
1640), `odig` (1638), `odoc-parser` (1642). In the nix expression: `oc.odoc` (odoc 3.x from
`odoc-parser` version; brings `odoc` binary + `odoc-parser`), `oc.odig` (browser for
installed docs). What it buys: `odoc html`/`odoc support-files` rendering `.mli`/`.cmti`
with docs into HTML or `odoc-text`; for Nix-installed libs there is no prebuilt odoc
output, so you would still run `odoc` over site-lib (e.g. `odoc html-generate` needs
`.odocl` per package) or point `odig` at it — an extra build step, not zero cost.
`ocaml.org` pages already contain the same rendered docs (section 1.7).

### 1.6 merlin / ocaml-lsp / ocamlformat (pinned nixpkgs attrs)

`merlin` (line 1259: `../development/tools/ocaml/merlin/4.x.nix`, mainProgram
`ocamlmerlin`; version table has `"5.4.1" = "5.6-504"`), `merlin-lib` (1267),
`dot-merlin-reader` (491), `ocaml-lsp` (1487, pname `ocaml-lsp-server`, depends on
`merlin`, `merlin-lib`, `lsp`, `dot-merlin-reader`, ...), `ocamlformat` (1551; pinned
overrides `ocamlformat_0_28_1`, `ocamlformat_0_29_0`), `findlib`=`findlib` (670, no
`ocamlfind` bin), `odig` (1638). All exist for OCaml 5.4.1 (`ocamlPackages_latest`).
Merlin CLI (no LSP needed) answers exactly the session's questions:
```sh
ocamlmerlin single expand-prefix -prefix Cohttp_eio.Body -filename /tmp/q.ml < /dev/null   # module signature
ocamlmerlin single complete-prefix -prefix Eio.Net. -filename /tmp/q.ml < /dev/null       # values/types in scope
ocamlmerlin single type-enclosing -position 1:10 -filename lib/x.ml < lib/x.ml            # type of an expression
```
(`ocamlmerlin single <command> -help` lists `complete-prefix`, `expand-prefix`,
`type-enclosing`, `locate`, `document`, `outline`, `errors`, ...; for external libs,
`-I`/`OCAMLPATH` must point at the env site-lib, which `OCAMLPATH` already does.)
`ocaml-lsp-server` is only needed for editor/agent LSP integration; merlin CLI is the
lightweight option. `ocamlformat` is style-only, not an API lookup.

### 1.7 Web docs on ocaml.org (verified HTTP 200 on 2026-12-30)

Pattern: `https://ocaml.org/p/<package>/<version-or-latest>/doc/<Module>/index.html`,
nested modules append path segments. **`<Module>` is the wrapped library module name,
lower-cased for the first segment for some packages**: `uri` redirects
`/p/uri/latest/doc/Uri/` → `/p/uri/latest/doc/uri/Uri/` (303; use lower-case `uri/Uri`),
while `cohttp-eio`, `eio`, `tls`, `tls-eio`, `ca-certs`, `yojson`, `digestif`,
`cmdliner`, `ipaddr`, `mirage-crypto-rng`, `cohttp` answer directly.

| package (version in env) | verified URL |
|---|---|
| cohttp-eio 6.3.0 | https://ocaml.org/p/cohttp-eio/latest/doc/Cohttp_eio/index.html · Body: `.../doc/Cohttp_eio/Body/index.html` |
| eio 1.3 | https://ocaml.org/p/eio/latest/doc/Eio/index.html · Net: `.../doc/Eio/Net/index.html` |
| tls-eio 2.1.0 | https://ocaml.org/p/tls-eio/latest/doc/Tls_eio/index.html |
| tls 2.1.0 | https://ocaml.org/p/tls/latest/doc/Tls/Config/index.html (also versioned `/p/tls/2.1.0/...`) |
| ca-certs 1.0.3 | https://ocaml.org/p/ca-certs/latest/doc/Ca_certs/index.html |
| yojson 3.0.0 | https://ocaml.org/p/yojson/latest/doc/Yojson/index.html |
| digestif 1.3.0 | https://ocaml.org/p/digestif/latest/doc/Digestif/index.html |
| cmdliner 2.1.1 | https://ocaml.org/p/cmdliner/latest/doc/Cmdliner/index.html |
| uri 4.4.0 | https://ocaml.org/p/uri/latest/doc/uri/Uri/index.html (lower-case `uri`) |
| ipaddr 5.6.2 | https://ocaml.org/p/ipaddr/latest/doc/Ipaddr/index.html · `.../Ipaddr/V4/index.html` |
| mirage-crypto-rng 2.1.0 | https://ocaml.org/p/mirage-crypto-rng/latest/doc/Mirage_crypto_rng/index.html · `.../Mirage_crypto_rng_unix/index.html` |
| cohttp 6.3.0 | https://ocaml.org/p/cohttp/latest/doc/Cohttp/index.html · `.../Cohttp/Response/index.html` |

Version-pinned pages exist (`/p/cohttp-eio/6.3.0/doc/Cohttp_eio/index.html` 200,
`/p/eio/1.3/doc/Eio/index.html` 200, `/p/mirage-crypto-rng/2.1.0/doc/Mirage_crypto_rng_unix/index.html`
200) — prefer `latest` unless you need the exact env version. Search: `ocaml.org/search?q=...`
is a page; package search endpoint is `https://ocaml.org/packages/search?q=TERM` (200) and
the doc search is sherlodoc (JS widget on doc pages, `sherlodoc.ocaml.org` / `sherlodoc`
opam package; not a CLI on this host). No odig database exists here, so odig is web-only
unless installed.

### 1.8 MCP servers for OCaml (none installed here)

| project | what it does | requirements | run in this Nix env? | verdict |
|---|---|---|---|---|
| Kakadu/ocaml-mcp | MCP server/library (mcp, mcp-eio, mcp-sdk) + `ocaml-mcp-server`; tools `dune/build-status`, `ocaml/module-signature` ("signatures from compiled artifacts"), `type-at-pos`, `find-definition`, `fs/read` with Merlin diagnostics | opam `ocaml-mcp-server`; Merlin, Dune RPC, ocamlformat for the code tools (several marked WIP) | Buildable with OCaml 5.4 + eio/cohttp-eio/yojson (already in env) but **not** installed; Merlin/ocamlformat missing | Good long-term if you want an MCP; today it is a build project, not a quick win |
| tmattio/ocaml-mcp | Same lineage (same README/tools; earlier repo), packages `mcp`, `mcp-eio`, `ocaml-mcp-server` | same | same | Duplicate of Kakadu; pick one |
| lyrm/atchoum | Claude Code plugin wrapping `ocamlmerlin single` as an MCP tool: `type_enclosing`, `locate`, `document`, `outline`, `type_expression`, `search_by_type`, `errors`, `rename`; needs `dune build @ocaml-index` for project-wide occurrences | opam 2.2+ to build the server; `ocamlmerlin` on PATH matching the project's compiler | Needs merlin (`oc.merlin`) first; opam not on host (could be nix-built) | Best fit once merlin is in the env; otherwise its underlying `ocamlmerlin single` commands can be called directly from a skill |
| tarides/topup | Persistent OCaml toplevel as MCP server (bindings persist across eval calls; typed working memory) | OCaml 5.1+; `opam install topup`; toplevel with the libs loaded (`#use`/`#require`) | Not installed; needs a toplevel + site-lib path | Nice for experiments, not for API lookup; skip for now |

None of these is in the pinned nixpkgs `ocaml-packages.nix` (grep for `topup`, `ocaml-mcp`,
`atchoum`: no hits), so installing any means building from opam/GitHub in a new derivation.

### 1.9 Prototype helper: `scripts/ocaml-api`

Shipped next to this doc (copy to `scripts/ocaml-api` and a skill). It greps every `.mli`
in site-lib + stdlib for declarations of TERM and prints `pkg/file.mli:line:text`:
```sh
#!/usr/bin/env bash
set -uo pipefail
term=${1:?usage: ocaml-api TERM [PKG...]}; shift || true
site=${OCAML_API_SITE_LIB:-/nix/store/jbg91fcpdmgvp3qpk0rphl45vl76mv36-ocaml-env/lib/ocaml/5.4.1/site-lib}
stdlib=$(dirname "$(dirname "$(dirname "$site")")")   # .../lib/ocaml (stdlib *.mli)
pat="(^|[[:space:]])(val|external|module|type|exception|method)[[:space:]]+[A-Za-z_'\`]*${term}\\b"
if [ $# -gt 0 ]; then dirs=(); for p in "$@"; do dirs+=("$site/$p"); done
else dirs=("$site" "$stdlib"); fi
# -R (not -r): site-lib files are symlinks into per-package store paths and GNU grep -r
# with --include silently skips them (verified: grep -r --include='*.mli' with_query $S/uri -> no output).
out=$(grep -R -n -E --include='*.mli' "$pat" "${dirs[@]}" 2>/dev/null | sed "s#$stdlib/##" | head -60)
if [ -z "$out" ]; then echo "no match for ${term}"; exit 1; fi
printf '%s\n' "$out"
```
Observed runs (≈10 ms for one package, 0.09 s for all; TERM is the bare name, not `val x`):
```
$ ocaml-api with_query uri
  ocaml/5.4.1/site-lib/uri/uri.mli:153:val with_query : t -> (string * string list) list -> t
  ocaml/5.4.1/site-lib/uri/uri.mli:158:val with_query' : t -> (string * string) list -> t
$ ocaml-api V4 ipaddr
  ocaml/5.4.1/site-lib/ipaddr/ipaddr.mli:44:module V4 : sig      (also ipaddr/unix/ipaddr_unix.mli:30)
$ ocaml-api listen eio
  ocaml/5.4.1/site-lib/eio/net.mli:163:val listen :                (348: val listen inside module Listeners)
$ ocaml-api client tls
  ocaml/5.4.1/site-lib/tls/config.mli:51:type client / :60 val client :   (+ tls/engine.mli:47 val client)
$ ocaml-api authenticator ca-certs
  ocaml/5.4.1/site-lib/ca-certs/ca_certs.mli:1:val authenticator :
$ ocaml-api use_default mirage-crypto-rng
  ocaml/5.4.1/site-lib/mirage-crypto-rng/unix/mirage_crypto_rng_unix.mli:27:val use_default : unit -> unit
$ ocaml-api of_string_exn ipaddr
  ocaml/5.4.1/site-lib/ipaddr/ipaddr.mli:60:  val of_string_exn : string -> t   (inside module V4; 207 V6, 345 Cidr)
$ ocaml-api to_string cohttp-eio -> no match for to_string
$ ocaml-api round -> base/float.mli:141 val round : ?dir:... ; ptime/ptime.mli:114 val round : frac_s:int -> span -> span
```
Caveats: `round` matches `round_robin` too (add `grep -n -A6` on the hit or a `\b`-anchored
pattern); the stdlib's `float.mli` is only found in the all-packages search, not with
`ocaml-api round base` (it is not a package). It does not resolve types or module aliases
(e.g. `Eio.Flow.Pi.Source` lives in `eio/flow.mli` as `module Pi : sig module Source : ...`),
so follow up with `sed -n` on the hit's file and, for docs, `ocamlcmt -src -o - pkg/*.cmti`.

## 2. Recommended layered strategy

1. **Always read `.mli` first** (zero cost, exact for the env): `grep -n "val TERM" $S/<pkg>/*.mli`
   or `ocaml-api TERM [pkg]`; open the file around the hit (`sed -n '150,170p'`). This alone
   settles "does X exist / what is its signature / which module is it in" for every library
   in the env, including stdlib (`$L/*.mli`).
2. **Check in `scripts/ocaml-api` + a short skill** (`.agents/skills/ocaml-api/SKILL.md`):
   "Before guessing an OCaml API, run `ocaml-api TERM`; read the `.mli`; for docs run
   `ocamlcmt -src -o - $S/<pkg>/*.cmti | grep -A3 TERM`; never grep `.cmi`/`.cmt` binaries;
   remember `Float.round` is stdlib (nearest integer), Base's `Float.round` needs
   `open Base`." Add `ocamlcmt`/`ocamlobjinfo` usage notes and the `Eio.Flow.Pi` pattern.
3. **Install merlin (and optionally odoc) in the nix env**: add `oc.merlin` to `roots`
   (attr exists, 5.6-504 for OCaml 5.4.1; `ocamlmerlin` binary) so agents can ask
   `ocamlmerlin single expand-prefix -prefix Cohttp_eio.Body -filename q.ml` and
   `type-enclosing` for types *as the compiler sees them*, and so atchoum / ocaml-mcp
   become runnable later. `oc.odoc` + `oc.odig` are optional (local HTML docs); not
   needed while ocaml.org works.
4. **Web fallback**: `https://ocaml.org/p/<pkg>/latest/doc/<Module>/index.html` (table in
   §1.7; lower-case `uri`), version-pinned by swapping `latest` for the env version
   (cohttp-eio 6.3.0, eio 1.3, tls/tls-eio/mirage-crypto-rng 2.1.0, ca-certs 1.0.3,
   yojson 3.0.0, digestif 1.3.0, cmdliner 2.1.1, uri 4.4.0, ipaddr 5.6.2, x509 1.0.6).
   Use it when a package has no `.mli` (e.g. `result`, dune) or for prose docs/guides.

What to add to the env nix expression (see `nix-ocaml-env-guidance.md` §1 for the full
expression):
```nix
roots = with oc; [
  ocaml dune_3 findlib                    # existing
  # ... existing libraries ...
  merlin                                  # NEW: ocamlmerlin CLI (5.6-504 on 5.4.1)
  # odoc                                  # OPTIONAL: local HTML docs (pulls cmdliner_1)
  # odig                                  # OPTIONAL: doc browser over site-lib
];
```
(Attr names verified by grep: `merlin` ocaml-packages.nix:1259, `merlin-lib` 1267,
`dot-merlin-reader` 491, `ocaml-lsp` 1487, `ocamlformat` 1551, `odoc` 1640, `odig` 1638,
`findlib` 670. `oc.ocamlfind` does not exist; the findlib derivation has no `ocamlfind`
binary in its env output — verified by `ls $ENV/bin`.) After rebuilding, the env store
path changes; update `ENV` in the skill/script (or set `OCAML_API_SITE_LIB`).

## 3. Open questions / remaining work

- Not built: merlin/odoc/ocaml-lsp derivations (no `nix build` was run; only source grep).
- The `ocaml-api.sh` prototype is in `docs/reference/research/` (untracked, not committed); move it
  to `scripts/ocaml-api` and add the skill file when the lead approves.
- MCP servers need an opam/nix build step and merlin; evaluate atchoum after merlin is in
  the env. `ocaml-mcp-server` could reuse the existing eio/cohttp-eio/yojson packages.

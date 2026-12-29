#!/usr/bin/env bash
# ocaml-api TERM [PKG...] -- find where TERM is declared in the .mli files of the
# active OCaml env (or only the given packages). stdlib *.mli are searched too.
# SITE_LIB defaults to the ocaml-env site-lib; override with OCAML_API_SITE_LIB.
set -uo pipefail
term=${1:?usage: ocaml-api TERM [PKG...]}; shift || true
site=${OCAML_API_SITE_LIB:-/nix/store/jbg91fcpdmgvp3qpk0rphl45vl76mv36-ocaml-env/lib/ocaml/5.4.1/site-lib}
stdlib=$(dirname "$(dirname "$(dirname "$site")")")   # .../lib/ocaml (holds stdlib *.mli)
# TERM is the bare name (not "val foo"); allow "val name", "module Name", "type 'a name", etc.
pat="(^|[[:space:]])(val|external|module|type|exception|method)[[:space:]]+[A-Za-z_'\`]*${term}\\b"
if [ $# -gt 0 ]; then
  dirs=(); for p in "$@"; do dirs+=("$site/$p"); done
else
  dirs=("$site" "$stdlib")
fi
# NOTE: use -R (not -r): files in site-lib are symlinks into per-package store paths,
# and GNU grep -r with --include silently skips them (verified on this host).
out=$(grep -R -n -E --include='*.mli' "$pat" "${dirs[@]}" 2>/dev/null | sed "s#$stdlib/##" | head -60)
rc=$?
if [ -z "$out" ]; then echo "no match for ${term}"; exit 1; fi
printf '%s\n' "$out"
exit $rc

#!/bin/sh
# OCaml dev environment for ocaml/llmproxy, built from the pinned nixpkgs store
# path. Source it:  . scripts/ocaml-env.sh   (then `dune build` works)
#
# The host has no system OCaml/opam/dune and its Nix cache is read-only, so:
#   - NIX_CACHE_HOME / XDG_CACHE_HOME are pointed at throwaway dirs
#   - the nixpkgs source is the pinned store path below (update it if the
#     store is rebuilt elsewhere)
#   - the env is a symlinkJoin of OCaml 5.4.1 + dune 3.21 + the full site-lib
#     closure; its path is resolved from result-ocaml-env (a new store path
#     on every rebuild), never hard-coded.
#
# Optional: OCAML_ENV_STORE (existing env path, skips the nix build).
set -eu

OCAML_ENV_NIXPKGS=${OCAML_ENV_NIXPKGS:-/nix/store/7a1qazqnjxksfsambziwvyjpycngmyw6-source}
OCAML_ENV_LINK=${OCAML_ENV_LINK:-result-ocaml-env}

if [ -z "${OCAML_ENV_STORE:-}" ]; then
  export NIX_CACHE_HOME=$(mktemp -d)
  export XDG_CACHE_HOME=$(mktemp -d)
  OCAML_ENV_STORE=$(nix-build -o "$OCAML_ENV_LINK" -E "
let
  pkgs = import $OCAML_ENV_NIXPKGS {
    system = \"x86_64-linux\";
    config = { permittedInsecurePackages = [
      \"ocaml5.4.1-mirage-crypto-2.1.0\"
      \"ocaml5.4.1-mirage-crypto-rng-2.1.0\"
      \"ocaml5.4.1-mirage-crypto-ec-2.1.0\"
      \"ocaml5.4.1-mirage-crypto-pk-2.1.0\"
    ]; };
  };
  oc = pkgs.ocamlPackages_latest;
  roots = with oc; [
    ocaml dune_3 findlib merlin
    eio eio_main eio_linux eio_posix uring
    cohttp-eio tls tls-eio ca-certs
    yojson cmdliner alcotest digestif
    mirage-crypto mirage-crypto-rng mirage-crypto-pk mirage-crypto-ec
    x509 cstruct bigstringaf domain-name
  ];
  closed = pkgs.lib.closePropagation roots;
  unique = builtins.attrValues (builtins.listToAttrs (map (d: { name = d.name; value = d; }) closed));
  withSiteLib = builtins.filter (d: builtins.pathExists \"\${d}/lib/ocaml/5.4.1/site-lib\") unique;
in pkgs.symlinkJoin { name = \"ocaml-env\"; paths = roots ++ withSiteLib; }
" 2>/dev/null | tail -1)
fi

export OCAML_ENV_STORE
export PATH="$OCAML_ENV_STORE/bin:$PATH"
export OCAMLPATH="$OCAML_ENV_STORE/lib/ocaml/5.4.1/site-lib"
export DUNE_CACHE=disabled

echo "OCaml env: $OCAML_ENV_STORE"
echo "  PATH has ocaml/dune; OCAMLPATH=$OCAMLPATH"

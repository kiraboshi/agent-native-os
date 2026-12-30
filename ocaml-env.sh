# Source: . ./ocaml-env.sh  — pins OCaml 5.4.1 + dune + the agentkb libraries from the
# pinned nixpkgs (same source as agent-native-os scripts/ocaml-env.sh) in one store path.
set -eu
export OCAML_ENV_STORE=${OCAML_ENV_STORE:-/nix/store/acljdrhpavjx60s1sg5ayhgnhjslw7fk-ocaml-env}
if [ -z "${OCAML_ENV_STORE:-}" ]; then
  export NIX_CACHE_HOME=$(mktemp -d) XDG_CACHE_HOME=$(mktemp -d)
  OCAML_ENV_STORE=$(nix-build -o /home/kirakira/code/agent-native-os/.agents/worktrees/lead-knowledge-impl/result-ocaml-env -E "
let
  pkgs = import /nix/store/7a1qazqnjxksfsambziwvyjpycngmyw6-source { system = \"x86_64-linux\"; config = { permittedInsecurePackages = [ \"ocaml5.4.1-mirage-crypto-2.1.0\" \"ocaml5.4.1-mirage-crypto-rng-2.1.0\" \"ocaml5.4.1-mirage-crypto-ec-2.1.0\" \"ocaml5.4.1-mirage-crypto-pk-2.1.0\" ]; }; };
  oc = pkgs.ocamlPackages_latest;
  roots = with oc; [ ocaml dune_3 findlib merlin eio eio_main eio_linux eio_posix uring
    cohttp-eio tls tls-eio ca-certs yojson cmdliner alcotest qcheck-core qcheck-alcotest digestif ptime
    pgx pgx_eio caqti caqti-eio caqti-driver-postgresql cmarkit bytesrw ];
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
# nix bytesrw.zstd omits the C stubs archive from its link flags; point the build at it
export ZSTD_STUBS="$OCAMLPATH/bytesrw/zstd/libbytesrw_zstd_stubs.a"

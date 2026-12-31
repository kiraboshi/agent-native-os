{
  description = "agent-native-os agent toolchain (immutable program environment for agentctl sessions)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # cua-driver is NOT in nixpkgs: it ships as a prebuilt release tarball.
    # Declared as a path flake input so the provenance (and its digest) is
    # visible in flake.lock instead of hidden inside a shell script.  The path
    # is relative to this flake so pure evaluation works; override with
    # `--override-input cua-driver path:/somewhere` when it lives elsewhere.
    cua-driver.url = "path:./vendor/cua-driver";
  };

  outputs = { self, nixpkgs, cua-driver }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };

      cua-driver-pkg = pkgs.stdenv.mkDerivation {
        pname = "cua-driver";
        version = "0.87.0";
        # The prebuilt binary is NOT committed (see .gitignore); supply it at
        # vendor/cua-driver/cua-driver or override the input:
        #   --override-input cua-driver path:/path/to/dir-containing-cua-driver
        src = cua-driver;
        dontConfigure = true;
        dontBuild = true;
        installPhase = ''
          runHook preInstall
          if [ ! -f cua-driver ]; then
            echo "ERROR: cua-driver binary missing from the flake input." >&2
            echo "  Place the 0.87.0 x86_64-linux release at vendor/cua-driver/cua-driver," >&2
            echo "  or pass --override-input cua-driver path:<dir>." >&2
            exit 1
          fi
          install -Dm755 cua-driver $out/bin/cua-driver
          runHook postInstall
        '';
      };

      # Playwright's Chromium build, pinned to the store path the controller
      # already uses.  Keep this as a fixed path so the browser build matches
      # what the CUA driver and CDP tests were verified against.
      chromium = "/nix/store/6bplgf8qcq92qqp2bs6p0kxnp87lg21x-playwright-chromium/chrome-linux64/chrome";

      tools = {
        python3 = pkgs.python314;
        ffmpeg = pkgs.ffmpeg-full;
        imagemagick = pkgs.imagemagick;
        xvfb = pkgs.xvfb;
        xfwm4 = pkgs.xfwm4;
        mcookie = pkgs.util-linux;
        xauth = pkgs.xauth;
        xdpyinfo = pkgs.xdpyinfo;
        xprop = pkgs.xprop;
        dbus = pkgs.dbus;
        atspi = pkgs.at-spi2-core;
        bubblewrap = pkgs.bubblewrap;
      };

      # The shared sandbox configuration document. One schema (sandbox/config.py)
      # describes display, qemu and unkernel backends; the runtime reads this
      # JSON from the store so provisioning and runtime never disagree.
      sandboxConfig = pkgs.runCommand "agent-sandbox-config" { } ''
        mkdir -p $out
        ${tools.python3}/bin/python3 ${./sandbox/config.py} defaults unkernel > $out/unkernel.json
        ${tools.python3}/bin/python3 ${./sandbox/config.py} defaults qemu > $out/qemu.json
        ${tools.python3}/bin/python3 ${./sandbox/config.py} defaults display > $out/display.json
      '';

      # One immutable store path: bin/ is a symlink farm of every tool the
      # session is allowed to execute, plus env.json (static environment
      # materialised at provision time; the agent never runs nix).
      toolchain = pkgs.runCommand "agent-toolchain" { } ''
        mkdir -p $out/bin
        ln -s ${tools.python3}/bin/python3 $out/bin/python3
        ln -s ${tools.ffmpeg}/bin/ffmpeg $out/bin/ffmpeg
        ln -s ${tools.imagemagick}/bin/import $out/bin/import
        ln -s ${tools.xvfb}/bin/Xvfb $out/bin/Xvfb
        ln -s ${tools.xfwm4}/bin/xfwm4 $out/bin/xfwm4
        ln -s ${tools.mcookie}/bin/mcookie $out/bin/mcookie
        ln -s ${tools.xauth}/bin/xauth $out/bin/xauth
        ln -s ${tools.xdpyinfo}/bin/xdpyinfo $out/bin/xdpyinfo
        ln -s ${tools.xprop}/bin/xprop $out/bin/xprop
        ln -s ${tools.bubblewrap}/bin/bwrap $out/bin/bwrap
        ln -s ${tools.dbus}/bin/dbus-daemon $out/bin/dbus-daemon
        ln -s ${tools.dbus}/bin/dbus-send $out/bin/dbus-send
        # at-spi-bus-launcher locates at-spi2-registryd relative to its own
        # libexec directory, so wrap the store binary instead of symlinking it
        # into the flat bin/ farm.
        cat > $out/bin/at-spi-bus-launcher <<EOF
        #!/bin/sh
        exec ${tools.atspi}/libexec/at-spi-bus-launcher "\$@"
        EOF
        chmod +x $out/bin/at-spi-bus-launcher
        ln -s ${cua-driver-pkg}/bin/cua-driver $out/bin/cua-driver
        ln -s ${chromium} $out/bin/chrome
        cat > $out/env.json <<'EOF'
        {"PATH_NOTE": "prepend $out/bin to PATH", "CUA_DRIVER_TELEMETRY": "0", "NO_AT_BRIDGE": "0"}
        EOF
      '';
      # unkernel: Linux 7.x compiled to WebAssembly (the wasm sandbox backend).
      # The npm package is fetched by Nix with a fixed hash; the Alpine distro
      # image is a fixed-hash release asset. Kernel and busybox are GPL-2.0,
      # the SDK is MIT.  The multiplexer is the spike entry point.
      unkernel-js = pkgs.stdenv.mkDerivation {
        pname = "unkernel";
        version = "0.3.0-261211-8c60aa6";
        src = pkgs.fetchurl {
          url = "https://registry.npmjs.org/unkernel/-/unkernel-0.3.0-261211-8c60aa6.tgz";
          hash = "sha256-gXGIllenSpUdgk8byauLA0ez8SSqMTo89Pas1k7HWnQ=";
        };
        dontConfigure = true;
        dontBuild = true;
        installPhase = ''
          mkdir -p $out/node_modules/unkernel $out/bin $out/lib
          cp -r . $out/node_modules/unkernel/
          cp ${./sandbox/unkernel_mux.mjs} $out/lib/unkernel_mux.mjs
          cat > $out/bin/unkernel-mux <<EOF
          #!/bin/sh
          exec ${pkgs.nodejs}/bin/node $out/lib/unkernel_mux.mjs "\$@"
          EOF
          chmod +x $out/bin/unkernel-mux
          cp -r ${sandboxConfig} $out/sandbox-config
        '';
      };

      # The OCaml llmproxy binary (the in-house LLM gateway). Built from the
      # source in ocaml/llmproxy with the same package set scripts/ocaml-env.sh
      # uses, so the pinned env and the packaged binary agree.
      llmproxy = pkgs.stdenv.mkDerivation {
        pname = "llmproxy";
        version = "0.2.0";
        src = ./ocaml/llmproxy;
        nativeBuildInputs = with pkgs.ocamlPackages_latest; [ dune_3 findlib ocaml ];
        buildInputs = with pkgs.ocamlPackages_latest; [
          eio eio_main cohttp-eio tls-eio ca-certs yojson digestif
          mirage-crypto-rng mirage-crypto cmdliner
        ];
        dontConfigure = true;
        buildPhase = "dune build -p llmproxy";
        installPhase = ''
          mkdir -p $out/bin
          install -m755 _build/default/bin/main.exe $out/bin/llmproxy
        '';
      };

      # The OCaml agentkb knowledge service (spec/knowledge §2.5.1). Built from
      # ocaml/agentkb with the pinned package set scripts/ocaml-env.sh uses
      # (lib/dune's libraries, plus the test-only alcotest/qcheck-alcotest that
      # `dune build -p` also builds). The bytesrw.zstd C stubs archive is found
      # at build time through OCAMLPATH and passed to dune via ZSTD_STUBS
      # (ocaml/agentkb/bin/dune reads %{env:ZSTD_STUBS=}).
      agentkb = pkgs.stdenv.mkDerivation {
        pname = "agentkb";
        version = "0.1.0";
        src = ./ocaml/agentkb;
        nativeBuildInputs = with pkgs.ocamlPackages_latest; [ dune_3 findlib ocaml ];
        buildInputs = with pkgs.ocamlPackages_latest; [
          eio eio_main cohttp-eio yojson digestif cmdliner
          caqti caqti-eio caqti-driver-postgresql
          cmarkit ptime pgx pgx_eio bytesrw
          alcotest qcheck-alcotest
        ] ++ [ pkgs.zstd ];
        dontConfigure = true;
        buildPhase = ''
          export ZSTD_STUBS=""
          for d in $(echo "$OCAMLPATH" | tr ':' ' '); do
            if [ -f "$d/bytesrw/zstd/libbytesrw_zstd_stubs.a" ]; then
              export ZSTD_STUBS="$d/bytesrw/zstd/libbytesrw_zstd_stubs.a"
              break
            fi
          done
          dune build -p agentkb
        '';
        installPhase = ''
          mkdir -p $out/bin
          install -m755 _build/default/bin/main.exe $out/bin/agentkb
        '';
      };

      # The OCaml agentctl controller binary (CLI + JSON-lines api-worker).
      # Built from ocaml/agentctl with the same package set as the other OCaml
      # services; `bin/agentctl` prefers this binary when present.
      agentctl = pkgs.stdenv.mkDerivation {
        pname = "agentctl";
        version = "0.1.0";
        src = ./ocaml/agentctl;
        nativeBuildInputs = with pkgs.ocamlPackages_latest; [ dune_3 findlib ocaml ];
        buildInputs = with pkgs.ocamlPackages_latest; [
          yojson digestif cmdliner uri yaml
        ];
        dontConfigure = true;
        buildPhase = "dune build -p agentctl";
        installPhase = ''
          mkdir -p $out/bin $out/libexec
          install -m755 _build/default/bin/main.exe $out/libexec/agentctl
          cat > $out/bin/agentctl <<'EOF'
          #!/bin/sh
          # Resolve spec/templates, dsh/, scripts/ from the checkout by default.
          : "''${AGENTCTL_CHECKOUT:=${./.}}"
          export AGENTCTL_CHECKOUT
          exec "$(dirname "$0")/../libexec/agentctl" "$@"
          EOF
          chmod 755 $out/bin/agentctl
        '';
      };

      # The knowledge service's PostgreSQL 17 cluster with pg_textsearch (BM25),
      # its own package so the cluster and the OCaml service pin the same
      # nixpkgs source (spec/knowledge §2.5.1).
      agentkb-postgres = pkgs.postgresql_17.withPackages (ps: [ ps.pg_textsearch ]);

      unkernel-distro = pkgs.fetchurl {
        url = "https://github.com/pithings/unkernel/releases/download/v0.3.0-261211-8c60aa6/alpine.erofs";
        hash = "sha256-e74O3NmWgkbgRaEbg0VN91SFETDhB5BBuC3CDks8AFA=";
      };

      # The two mount-test drivers (unkernel 9p + QEMU 9p), with their tools
      # pinned: QEMU for the TCG boot, python3 + 7z for the image/initramfs.
      mount-e2e = pkgs.writeShellScriptBin "agent-sandbox-mount-e2e" ''
        export PATH=${pkgs.python3}/bin:${pkgs.p7zip}/bin:${pkgs.qemu}/bin:$PATH
        export QEMU=${pkgs.qemu}/bin/qemu-system-x86_64
        export SANDBOX_SCRIPT_DIR=${./sandbox}
        exec ${pkgs.bash}/bin/bash ${./sandbox/mount_e2e.sh} "$@"
      '';
      qemu-mount-test = pkgs.writeShellScriptBin "agent-sandbox-qemu-mount-test" ''
        export PATH=${pkgs.python3}/bin:${pkgs.p7zip}/bin:${pkgs.qemu}/bin:$PATH
        export QEMU=${pkgs.qemu}/bin/qemu-system-x86_64
        export SANDBOX_SCRIPT_DIR=${./sandbox}
        exec ${pkgs.bash}/bin/bash ${./sandbox/qemu_mount_test.sh} "$@"
      '';

    in
    {
      packages.${system} = {
        agent-toolchain = toolchain;
        llmproxy = llmproxy;
        agentctl = agentctl;
        agentkb = agentkb;
        agentkb-postgres = agentkb-postgres;
        sandbox-config = sandboxConfig;
        unkernel-js = unkernel-js;
        unkernel-alpine = unkernel-distro;
        virtiofsd = pkgs.virtiofsd;
        mount-e2e = mount-e2e;
        qemu-mount-test = qemu-mount-test;
        # Default package is the toolchain so `nix build .` just works.
        default = toolchain;
      };

      # `nix develop` gives an interactive shell with the same tools; the
      # controller uses `nix print-dev-env` to materialise a static env JSON at
      # provision time instead of running this at agent runtime.
      devShells.${system}.default = pkgs.mkShell {
        packages = builtins.attrValues tools ++ [ cua-driver-pkg ];
      };
    };
}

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
    in
    {
      packages.${system} = {
        agent-toolchain = toolchain;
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

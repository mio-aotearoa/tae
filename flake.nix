{
  description = "tae — display calibration, together";

  inputs = {
    nixpkgs.url = "https://nixos.org/channels/nixpkgs-unstable/nixexprs.tar.zst";

    # Upstream sources. They are patched and built below so the integrations stay reproducible.
    openvpcal = {
      url = "github:Netflix/OpenVPCal";
      flake = false;
    };
    d65 = {
      url = "github:Tinnci/d65";
      flake = false;
    };
    soft-color-calibrator = {
      url = "github:alexandrewillame/soft-color-calibrator";
      flake = false;
    };

    # Pinned upstream archives. DisplayCAL 3.8.9.3 in this archive is Python 2 only, so the
    # build below uses the maintained Python 3 DisplayCAL (same project) from nixpkgs instead.
    displaycal = {
      url = "https://displaycal.net/download/DisplayCAL.tar.gz";
      flake = false;
    };
    argyll = {
      url = "https://www.argyllcms.com/Argyll_V3.5.0_src.zip";
      type = "file";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      openvpcal,
      d65,
      soft-color-calibrator,
      displaycal,
      argyll,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
      version = "0.1.0";

      mkPackages =
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          lib = pkgs.lib;

          # SoftCal: add the cross-platform SoftCal.Cli project (uses SoftCal.Core only).
          softcalPatched = pkgs.applyPatches {
            name = "soft-color-calibrator-tae";
            src = soft-color-calibrator;
            patches = [
              ./patches/softcal-cli.patch
              ./patches/softcal-android-tae.patch
            ];
          };

          softcal-cli = pkgs.buildDotnetModule {
            pname = "softcal-cli";
            inherit version;
            src = softcalPatched;
            projectFile = "src/SoftCal.Cli/SoftCal.Cli.csproj";
            nugetDeps = [
              (pkgs.dotnetCorePackages.fetchNupkg {
                pname = "Wacton.Unicolour";
                version = "8.0.0";
                hash = "sha256-ZLKdAqIhR1rcJtfwg1NPSQhPi2m+Kio5BpTuHATn3bE=";
              })
            ];
            dotnet-sdk = pkgs.dotnet-sdk_10;
            dotnet-runtime = pkgs.dotnet-runtime_10;
            executables = [ "softcal-cli" ];
            meta = {
              description = "Soft Color Calibrator CLI: colour error and white matching";
              license = lib.licenses.gpl3Plus;
              mainProgram = "softcal-cli";
              platforms = lib.platforms.linux ++ lib.platforms.darwin;
            };
          };

          # ArgyllCMS 3.5.0 from the pinned source archive, using nixpkgs' recipe.
          argyllSrc = pkgs.runCommand "argyll-3.5.0-src" { nativeBuildInputs = [ pkgs.unzip ]; } ''
            unzip -q ${argyll} -d unpack
            cp -a unpack/Argyll_V3.5.0/. "$out"
          '';
          argyllcms = pkgs.argyllcms.overrideAttrs (old: {
            version = "3.5.0";
            src = argyllSrc;
            patches = (old.patches or [ ]) ++ [
              ./patches/argyll-zlib-unistd.patch
              ./patches/argyll-tae-measure.patch
            ];
          });

          # DisplayCAL (Python 3 branch, 3.9.19) overridden to use our patched ArgyllCMS 3.5.0.
          displaycalTae = pkgs.displaycal.override { inherit argyllcms; };

          # d65 is a Swift package. The SwiftPM package in nixpkgs does not ship swift-build,
          # so swift and swiftpm are both on PATH. It builds on Linux and macOS.
          d65Cli = lib.optionalAttrs (pkgs.stdenv.hostPlatform.isLinux || pkgs.stdenv.hostPlatform.isDarwin) {
            d65 = pkgs.stdenvNoCC.mkDerivation {
              pname = "d65";
              version = "0.1.0";
              src = pkgs.applyPatches {
                name = "d65-tae";
                src = d65;
                patches = [ ./patches/d65-ios-tae.patch ];
              };
              dontShrinkRpath = true;
              nativeBuildInputs = [
                pkgs.swift
                pkgs.swiftpm
                pkgs.binutils
                pkgs.patchelf
              ];
              buildPhase = ''
                runHook preBuild
                export HOME="$TMPDIR"
                swift build --configuration release --disable-sandbox
                runHook postBuild
              '';
              installPhase = ''
                runHook preInstall
                mkdir -p $out/bin
                cp .build/release/d65 $out/bin/d65-bin
                cat > $out/bin/d65 <<EOF
                #!${pkgs.stdenv.shell}
                export LD_LIBRARY_PATH="${pkgs.swift}/lib/swift/linux:${pkgs.swiftPackages.stdlib}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
                exec "$out/bin/d65-bin" "\$@"
                EOF
                chmod +x $out/bin/d65
                runHook postInstall
              '';
              meta = {
                description = "D65 white-point calibration with a phone probe";
                license = lib.licenses.mit;
                platforms = lib.platforms.linux ++ lib.platforms.darwin;
                mainProgram = "d65";
              };
            };
          };

          # OpenVPCal: launcher that runs the pinned source with uv (first run fetches its
          # Python dependencies, so network is needed once).
          openvpcal-cli = pkgs.writeShellApplication {
            name = "openvpcal";
            runtimeInputs = [
              pkgs.uv
              pkgs.python311
            ];
            text = ''
              set -eu
              state_dir="''${TAE_STATE_DIR:-''${XDG_CACHE_HOME:-$HOME/.cache}/tae}"
              mkdir -p "$state_dir"
              export UV_PROJECT_ENVIRONMENT="$state_dir/openvpcal-venv"
              exec uv run --project ${openvpcal} \
                python ${openvpcal}/packages/open_vp_cal/src/open_vp_cal/main.py "$@"
            '';
            meta.description = "OpenVPCal: LED wall / in-camera VFX calibration";
          };

          # DisplayCAL's command line tools (the GUI lives in tae-gui).
          displaycalCli = pkgs.runCommand "displaycal-cli" { } ''
            mkdir -p $out/bin
            for tool in displaycal-3dlut-maker displaycal-apply-profiles \
              displaycal-eecolor-to-madvr-converter displaycal-profile-info \
              displaycal-scripting-client displaycal-synthprofile \
              displaycal-vrml-to-x3d-converter displaycal-vrml-to-x3d-converter-console; do
              ln -s ${displaycalTae}/bin/$tool $out/bin/$tool
            done
          '';

          # tae-screen: solid calibration patch displayer (Tkinter desktop windows + LAN browser server).
          tae-screen = pkgs.writeShellApplication {
            name = "tae-screen";
            runtimeInputs = [ (pkgs.python3.withPackages (ps: [ ps.tkinter ])) ];
            text = ''
              exec python3 ${./tools/tae-screen.py} "$@"
            '';
            meta = {
              description = "Display solid white/gray/RGB calibration patches on one or two screens";
              license = lib.licenses.mit;
              mainProgram = "tae-screen";
              platforms = lib.platforms.linux ++ lib.platforms.darwin;
            };
          };

          # tae-cli: the command line tools on the ArgyllCMS base.
          tae-cli = pkgs.symlinkJoin {
            name = "tae-cli-${version}";
            paths = [
              argyllcms
              displaycalCli
              softcal-cli
              tae-screen
            ]
            ++ lib.optional (d65Cli ? d65) d65Cli.d65;
            meta = {
              description = "tae CLI toolset: ArgyllCMS base plus DisplayCAL CLI, d65, SoftCal CLI and tae-screen";
              license = lib.licenses.mit;
              inherit version;
              platforms = lib.platforms.linux ++ lib.platforms.darwin;
            };
          };

          # tae-gui: the graphical tools (DisplayCAL, OpenVPCal and tae-screen).
          tae-gui = pkgs.symlinkJoin {
            name = "tae-gui-${version}";
            paths = [
              displaycalTae
              openvpcal-cli
              tae-screen
            ];
            meta = {
              description = "tae GUI toolset: DisplayCAL, OpenVPCal and tae-screen";
              license = lib.licenses.mit;
              inherit version;
              platforms = lib.platforms.linux ++ lib.platforms.darwin;
            };
          };
        in
        {
          inherit
            tae-cli
            tae-gui
            tae-screen
            softcal-cli
            argyllcms
            openvpcal-cli
            ;
          displaycal = displaycalTae;
        }
        // d65Cli;

      allPackages = forAllSystems mkPackages;
    in
    {
      packages = allPackages;

      # Nix-managed smoke tests for the patched tools and CLI self-tests.
      checks = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          argyllcms = self.packages.${system}.argyllcms;
        in
        {
          argyllcms-tools =
            pkgs.runCommand "argyllcms-tools"
              {
                nativeBuildInputs = [ pkgs.python3 ];
              }
              ''
                test -x ${argyllcms}/bin/tae-iphone
                test -x ${argyllcms}/bin/tae-android
                ${argyllcms}/bin/tae-iphone --help
                ${argyllcms}/bin/tae-android --help

                # End-to-end mock Android probe test:
                #   Case 1 (sequential): lock -> reference -> target -> unlock
                #   Case 2 (simultaneous): lock(mode=simultaneous) -> measure-both -> unlock
                python3 - <<'PY' &
                import json
                from http.server import BaseHTTPRequestHandler, HTTPServer
                from urllib.parse import urlparse, parse_qs

                state = {"locked": False, "measure_calls": 0, "both_calls": 0}
                class Handler(BaseHTTPRequestHandler):
                    def log_message(self, *args): pass
                    def do_GET(self):
                        u = urlparse(self.path)
                        q = parse_qs(u.query)
                        if u.path == "/tae/info":
                            body = {"kind": "android", "sensors": ["camera"], "model": "MockPhone", "locked": state["locked"], "raw": True}
                        elif u.path == "/tae/lock":
                            state["locked"] = True
                            body = {"locked": True, "mode": q.get("mode", ["sequential"])[0], "layout": q.get("layout", ["lr"])[0], "raw": True, "exposure": 0.016, "slope": 1.0, "slopeR": 1.0, "slopeG": 1.0, "slopeB": 1.0, "R": 160.0, "G": 160.0, "B": 160.0, "clipped": 0.0}
                        elif u.path == "/tae/measure":
                            state["measure_calls"] += 1
                            if not state["locked"] and q.get("autolock", ["1"])[0] != "0":
                                state["locked"] = True
                            if state["measure_calls"] in (1, 3):
                                r, g, b = 160.0, 160.0, 160.0
                            else:
                                r, g, b = 150.0, 160.0, 175.0
                            body = {"X": 59.0, "Y": 62.7, "Z": 68.0, "R": r, "G": g, "B": b, "locked": state["locked"], "raw": True, "slope": 1.0, "slopeR": 1.0, "slopeG": 1.0, "slopeB": 1.0, "exposure": 0.016, "clipped": 0.0, "frames": 8}
                        elif u.path == "/tae/measure-both":
                            state["both_calls"] += 1
                            if not state["locked"] and q.get("autolock", ["1"])[0] != "0":
                                state["locked"] = True
                            body = {
                                "mode": "simultaneous", "layout": q.get("layout", ["lr"])[0],
                                "locked": state["locked"], "raw": True,
                                "slope": 1.0, "slopeR": 1.0, "slopeG": 1.0, "slopeB": 1.0,
                                "exposure": 0.016, "frames": 8,
                                "X": 59.0, "Y": 62.7, "Z": 68.0,
                                "R": 150.0, "G": 160.0, "B": 175.0,
                                "refX": 60.0, "refY": 62.7, "refZ": 68.0,
                                "refR": 160.0, "refG": 160.0, "refB": 160.0,
                                "refClipped": 0.0, "clipped": 0.0,
                                "diffRed": 0.9375, "diffBlue": 1.09375, "diffSize": 0.0896, "tint": "bluer",
                            }
                        elif u.path == "/tae/unlock":
                            state["locked"] = False
                            body = {"locked": False}
                        else:
                            body = {"error": "unknown path"}
                        data = json.dumps(body).encode()
                        self.send_response(200)
                        self.send_header("Content-Type", "application/json")
                        self.send_header("Content-Length", str(len(data)))
                        self.end_headers()
                        self.wfile.write(data)
                srv = HTTPServer(("127.0.0.1", 0), Handler)
                with open("mock.port", "w") as f:
                    f.write(str(srv.server_port))
                for _ in range(20):
                    srv.handle_request()
                assert state["locked"] is False, f"expected camera unlocked at end, got {state}"
                assert state["both_calls"] == 2, f"expected 2 measure-both calls, got {state}"
                PY
                SERVER_PID=$!
                trap 'kill $SERVER_PID 2>/dev/null || true' EXIT
                for _ in $(seq 1 50); do
                  test -s mock.port && break
                  sleep 0.05
                done
                PORT=$(cat mock.port)

                # Case 1 (tae-android)
                ${argyllcms}/bin/tae-android --host 127.0.0.1 --port "$PORT" --lock --out ref.ti3
                grep -q "CTI3" ref.ti3
                ${argyllcms}/bin/tae-android --host 127.0.0.1 --port "$PORT" --out target.ti3
                grep -q "CTI3" target.ti3
                ${argyllcms}/bin/tae-android --host 127.0.0.1 --port "$PORT" --unlock

                # Case 1 (softcal-cli match-white)
                ${self.packages.${system}.softcal-cli}/bin/softcal-cli match-white \
                  --host 127.0.0.1 --port "$PORT" --current 100 100 100 --once --no-prompt > match1.out
                cat match1.out
                grep -q "recommended=" match1.out
                grep -qv "recommended=100 / 100 / 100" match1.out

                # Case 2 (tae-android --both)
                ${argyllcms}/bin/tae-android --host 127.0.0.1 --port "$PORT" --lock --both --layout lr \
                  --out-ref both-ref.ti3 --out both-target.ti3 --unlock
                grep -q "CTI3" both-ref.ti3
                grep -q "CTI3" both-target.ti3

                # Case 2 (softcal-cli match-white --both)
                ${self.packages.${system}.softcal-cli}/bin/softcal-cli match-white \
                  --host 127.0.0.1 --port "$PORT" --both --layout lr --current 100 100 100 --once --no-prompt > match2.out
                cat match2.out
                grep -q "same frame" match2.out
                grep -q "recommended=" match2.out
                grep -qv "recommended=100 / 100 / 100" match2.out

                wait $SERVER_PID
                touch $out
              '';
          tae-screen-selftest = pkgs.runCommand "tae-screen-selftest" { } ''
            ${self.packages.${system}.tae-screen}/bin/tae-screen --help
            ${self.packages.${system}.tae-screen}/bin/tae-screen --selftest
            touch $out
          '';
          softcal-cli-selftest = pkgs.runCommand "softcal-cli-selftest" { } ''
            ${self.packages.${system}.softcal-cli}/bin/softcal-cli selftest
            touch $out
          '';
        }
        // pkgs.lib.optionalAttrs (self.packages.${system} ? d65) {
          d65-selftest = pkgs.runCommand "d65-selftest" { } ''
            ${self.packages.${system}.d65}/bin/d65 selftest
            touch $out
          '';
        }
      );

      apps = forAllSystems (
        system:
        {
          default = {
            type = "app";
            program = "${self.packages.${system}.argyllcms}/bin/dispcal";
          };
          dispcal = {
            type = "app";
            program = "${self.packages.${system}.argyllcms}/bin/dispcal";
          };
          displaycal = {
            type = "app";
            program = "${self.packages.${system}.displaycal}/bin/displaycal";
          };
          softcal-cli = {
            type = "app";
            program = "${self.packages.${system}.softcal-cli}/bin/softcal-cli";
          };
          tae-screen = {
            type = "app";
            program = "${self.packages.${system}.tae-screen}/bin/tae-screen";
          };
          openvpcal = {
            type = "app";
            program = "${self.packages.${system}.openvpcal-cli}/bin/openvpcal";
          };
        }
        // nixpkgs.lib.optionalAttrs (self.packages.${system} ? d65) {
          d65 = {
            type = "app";
            program = "${self.packages.${system}.d65}/bin/d65";
          };
        }
      );

      devShells = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        {
          default = pkgs.mkShell {
            packages = [
              pkgs.uv
              pkgs.python311
            ];
          };
        }
      );

      formatter = forAllSystems (system: (import nixpkgs { inherit system; }).nixfmt);
    };
}

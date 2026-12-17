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

          # DisplayCAL (Python 3 branch, 3.9.19) plus its ArgyllCMS measurement engine.
          displaycalTae = pkgs.symlinkJoin {
            name = "displaycal-tae";
            paths = [
              pkgs.displaycal
              argyllcms
            ];
            meta = pkgs.displaycal.meta // {
              description = "DisplayCAL with ArgyllCMS for tae";
            };
          };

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
              ln -s ${pkgs.displaycal}/bin/$tool $out/bin/$tool
            done
          '';

          # tae-cli: the command line tools on the ArgyllCMS base.
          tae-cli = pkgs.symlinkJoin {
            name = "tae-cli-${version}";
            paths = [
              argyllcms
              displaycalCli
              softcal-cli
            ]
            ++ lib.optional (d65Cli ? d65) d65Cli.d65;
            meta = {
              description = "tae CLI toolset: ArgyllCMS base plus DisplayCAL CLI, d65 and SoftCal CLI";
              license = lib.licenses.mit;
              inherit version;
              platforms = lib.platforms.linux ++ lib.platforms.darwin;
            };
          };

          # tae-gui: the graphical tools (DisplayCAL and OpenVPCal).
          tae-gui = pkgs.symlinkJoin {
            name = "tae-gui-${version}";
            paths = [
              pkgs.displaycal
              openvpcal-cli
            ];
            meta = {
              description = "tae GUI toolset: DisplayCAL and OpenVPCal";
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
          argyllcms-tools = pkgs.runCommand "argyllcms-tools" { } ''
            test -x ${argyllcms}/bin/tae-iphone
            test -x ${argyllcms}/bin/tae-android
            ${argyllcms}/bin/tae-iphone --help
            ${argyllcms}/bin/tae-android --help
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

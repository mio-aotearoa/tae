# tae

`tae` provides two profiles for display calibration. ArgyllCMS is the base, and the
other tools are built from pinned sources and patched into the profiles as separate
commands. There is no `tae` command.

- `tae-cli`: command line tools (`dispcal`, `dispread`, `colprof`, `tae-iphone`,
  `tae-android`, `d65`, `softcal-cli`, DisplayCAL CLI helpers).
- `tae-gui`: graphical tools (`displaycal`, `openvpcal`).

| Command(s) | Tool | Language | Upstream |
| --- | --- | --- | --- |
| `dispcal`, `dispread`, `colprof`, `dispwin`, ... | **ArgyllCMS** (base) | C | `argyllcms.com` |
| `displaycal` | **DisplayCAL** on top of ArgyllCMS | Python | `displaycal.net` |
| `tae-iphone` | New Argyll measure tool: generic modern iPhone (ambient-light sensor) | C / Swift | patched ArgyllCMS + `Tinnci/d65` D65Probe |
| `tae-android` | New Argyll measure tool: generic modern Android (camera only) | C / C# | patched ArgyllCMS + `alexandrewillame/soft-color-calibrator` SoftCal.Phone |
| `d65` | White-point gains measured with a phone | Swift | `Tinnci/d65` |
| `softcal-cli` | Soft Color Calibrator CLI (colour error, white match, gains) | C# / .NET 10 | `alexandrewillame/soft-color-calibrator` |
| `openvpcal` | OpenVPCal LED wall / in-camera VFX calibration | Python | `Netflix/OpenVPCal` |

## Patchset

All upstream sources are pinned as flake inputs. Patches live in `patches/` and are
applied at build time.

- `patches/argyll-zlib-unistd.patch` fixes the bundled zlib in ArgyllCMS 3.5.0 so it
  builds on current Linux (zlib included `<unistd.h>` only on macOS).
- `patches/argyll-tae-measure.patch` adds the two new Argyll measure tools `tae-iphone`
  and `tae-android`. They ask the phone app over HTTP for XYZ measurements and write an
  Argyll `.ti3` file.
- `patches/softcal-android-tae.patch` adds `src/SoftCal.Phone/TaeMeasure.cs` (HTTP server
  on port 8766, camera only) to SoftCal Camera.
- `patches/d65-ios-tae.patch` adds `Apps/D65Probe/TaeMeasureServer.swift` (HTTP server on
  port 8765, ambient-light sensor) to D65Probe.
- `patches/softcal-cli.patch` adds `src/SoftCal.Cli` to soft-color-calibrator. It uses
  only `SoftCal.Core`, so it builds and runs on Linux, macOS and Windows with .NET 10.
  Commands:
  - `softcal-cli selftest`
  - `softcal-cli error <x> <y> [--target-x <x>] [--target-y <y>]`
  - `softcal-cli white-diff <measured r g b> <reference r g b> [--slope <s>]`
  - `softcal-cli next-gains --current <r> <g> <b> --diff <red> <blue> [--cap <n>] [--gamma <g>]`

## Build and run (Nix)

```sh
nix build .#tae-cli        # CLI tools
nix build .#tae-gui        # GUI tools
ls result/bin              # no "tae" binary
./result/bin/dispcal -?    # from tae-cli
./result/bin/tae-iphone --host <phone-ip> --patches "255,255,255" --out white.ti3
./result/bin/tae-android --host <phone-ip> --patches "255,255,255" --out white.ti3
./result/bin/d65 selftest
./result/bin/softcal-cli selftest
./result/bin/displaycal --help   # from tae-gui
```

Individual outputs: `tae-cli`, `tae-gui`, `argyllcms`, `displaycal`, `softcal-cli`,
`d65`, `openvpcal-cli`.

`nix run . -- -?` runs `dispcal`. `nix run .#d65 -- selftest` and other per-tool
apps are available too.

## Platform support

| Platform | Toolset | softcal-cli | d65 | DisplayCAL / Argyll | OpenVPCal | SoftCal phone apps |
| --- | --- | --- | --- | --- | --- | --- |
| Linux (x86_64, aarch64) | Nix | Nix | SwiftPM (Nix) | nixpkgs | launcher | n/a |
| macOS (x86_64, arm64) | Nix | Nix | SwiftPM (Nix) | nixpkgs | launcher | n/a |
| Windows | manual / WSL | `dotnet build src/SoftCal.Cli -c Release` | SwiftPM / repo build | upstream installers | launcher script | n/a |
| Android | n/a | n/a | n/a | n/a | n/a | `src/SoftCal.Phone` |
| iOS / iPadOS | n/a | n/a | `Apps/D65Probe` | n/a | n/a | `src/SoftCal.Phone.iOS` |

Notes:

- Nix builds natively on Linux and macOS only. On Windows, run the tools from the
  upstream repos (`build.bat`, `dotnet build`, SwiftPM). Phone probes are built from
  the upstream repos with their existing scripts (`build-phone.bat`, `build-ios.sh`).
- The `displaycal` input is the archive from `displaycal.net` (3.8.9.3). That release is
  Python 2.6–2.7 only and cannot run on current Python. The flake therefore uses the
  maintained Python 3 DisplayCAL (3.9.19) from nixpkgs, same project.
- The `argyll` input is `Argyll_V3.5.0_src.zip`; the flake builds ArgyllCMS 3.5.0 from
  it with nixpkgs' recipe and the zlib patch.

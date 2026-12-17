# tae

`tae` provides two profiles for display calibration. ArgyllCMS is the base, and the
other tools are built from pinned sources and patched into the profiles as separate
commands. There is no `tae` command.

- `tae-cli`: command line tools (`dispcal`, `dispread`, `colprof`, `tae-iphone`,
  `tae-android`, `tae-screen`, `d65`, `softcal-cli`, DisplayCAL CLI helpers).
- `tae-gui`: graphical tools (`displaycal`, `openvpcal`, `tae-screen`).

| Command(s) | Tool | Language | Upstream |
| --- | --- | --- | --- |
| `dispcal`, `dispread`, `colprof`, `dispwin`, ... | **ArgyllCMS** (base) | C | `argyllcms.com` |
| `displaycal` | **DisplayCAL** on top of ArgyllCMS | Python | `displaycal.net` |
| `tae-iphone` | New Argyll measure tool: generic modern iPhone (ambient-light sensor) | C / Swift | patched ArgyllCMS + `Tinnci/d65` D65Probe |
| `tae-android` | New Argyll measure tool: generic modern Android (camera only) | C / C# | patched ArgyllCMS + `alexandrewillame/soft-color-calibrator` SoftCal.Phone |
| `tae-screen` | Solid calibration patch displayer (desktop windows & LAN web server) | Python | `tae` (`tools/tae-screen.py`) |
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
  Argyll `.ti3` file. Default phone port is 8765 for `tae-iphone` and 8766 for
  `tae-android`; use `--port` to override it.
- `patches/softcal-android-tae.patch` adds `src/SoftCal.Phone/TaeMeasure.cs` (HTTP server
  on port 8766, camera only) and on-phone controls/overlays to SoftCal Camera. It supports
  `/tae/info`, `/tae/lock`, `/tae/measure`, `/tae/measure-both` and `/tae/unlock`, covering
  both **Case 1** (lock on reference screen first, then measure target screen) and **Case 2**
  (view reference and target screens simultaneously in the same camera frame with symmetric
  `REF` / `TARGET` ROIs in `lr`, `rl`, `tb` or `bt` layouts). It locks exposure, white
  balance, ISO and focus via `PhoneCamera.PrepareAsync` and returns averaged camera RGB,
  tone-curve slope and relative XYZ.
- `patches/d65-ios-tae.patch` adds `Apps/D65Probe/TaeMeasureServer.swift` (HTTP server on
  port 8765, ambient-light sensor) to D65Probe. It is disabled in the simulator build,
  which has no ambient-light sensor.
- `patches/softcal-cli.patch` adds `src/SoftCal.Cli` to soft-color-calibrator. It uses
  only `SoftCal.Core`, so it builds and runs on Linux, macOS and Windows with .NET 10.
  Commands:
  - `softcal-cli selftest`
  - `softcal-cli error <x> <y> [--target-x <x>] [--target-y <y>]`
  - `softcal-cli white-diff <measured r g b> <reference r g b> [--slope <s>]`
  - `softcal-cli next-gains --current <r> <g> <b> --diff <red> <blue> [--cap <n>] [--gamma <g>]`
  - `softcal-cli match-white --host <phone-ip> [--both --layout lr] [--current <r> <g> <b>]`
    (Case 1 sequential or Case 2 `--both` simultaneous reference-to-target RGB gain matching)

## Build and run (Nix)

```sh
nix build .#tae-cli        # CLI tools
nix build .#tae-gui        # GUI tools
ls result/bin              # no "tae" binary
./result/bin/dispcal -?    # from tae-cli
./result/bin/tae-screen --dual                # open REFERENCE + TARGET white patch windows
./result/bin/tae-screen --serve               # or serve fullscreen patches over LAN for any device
./result/bin/tae-iphone --host <phone-ip> --patches "255,255,255" --out white.ti3
./result/bin/tae-android --host <phone-ip> --lock --out ref.ti3
./result/bin/tae-android --host <phone-ip> --out target.ti3
./result/bin/tae-android --host <phone-ip> --unlock
./result/bin/tae-android --host <phone-ip> --lock --both --layout lr --out-ref ref.ti3 --out target.ti3 --unlock
./result/bin/softcal-cli match-white --host <phone-ip> --current 100 100 100
./result/bin/softcal-cli match-white --host <phone-ip> --both --layout lr --current 100 100 100
./result/bin/d65 selftest
./result/bin/softcal-cli selftest
./result/bin/displaycal --help   # from tae-gui
```

Individual outputs: `tae-cli`, `tae-gui`, `tae-screen`, `argyllcms`, `displaycal`,
`softcal-cli`, `d65`, `openvpcal-cli`.

Run the Nix-managed smoke tests with `nix flake check`.

`nix run . -- -?` runs `dispcal`. `nix run .#d65 -- selftest` and other per-tool
apps are available too.

## Platform support

| Platform | Toolset | softcal-cli | d65 | DisplayCAL / Argyll | OpenVPCal | Phone probe app |
| --- | --- | --- | --- | --- | --- | --- |
| Linux (x86_64, aarch64) | Nix | Nix | SwiftPM (Nix) | nixpkgs | launcher | n/a |
| macOS (x86_64, arm64) | Nix | Nix | SwiftPM (Nix) | nixpkgs | launcher | n/a |
| Windows | manual / WSL | `dotnet build src/SoftCal.Cli -c Release` | SwiftPM / repo build | upstream installers | launcher script | n/a |
| Android | n/a | n/a | n/a | n/a | n/a | `src/SoftCal.Phone` (patched SoftCal Camera, `tae-android`) |
| iOS / iPadOS | n/a | n/a | `Apps/D65Probe` | n/a | n/a | `Apps/D65Probe` (patched D65Probe, `tae-iphone`) |

Notes:

- Nix builds natively on Linux and macOS only. On Windows, run the tools from the
  upstream repos (`build.bat`, `dotnet build`, SwiftPM). `build-phone.bat` builds the
  patched SoftCal Camera app. On iOS, build the patched D65Probe app (`Apps/D65Probe`)
  on macOS with Xcode and XcodeGen (`project.yml`); `build-ios.sh` builds the upstream
  SoftCal iOS app instead.
- The `displaycal` input is the archive from `displaycal.net` (3.8.9.3). That release is
  Python 2.6–2.7 only and cannot run on current Python. The flake therefore uses the
  maintained Python 3 DisplayCAL (3.9.19) from nixpkgs, same project.
- The `argyll` input is `Argyll_V3.5.0_src.zip`; the flake builds ArgyllCMS 3.5.0 from
  it with nixpkgs' normal C toolchain (stdenv) and the patches above.
- The Android SoftCal Camera app was built on Linux with the .NET 10 Android workload,
  JDK 17 and the Android SDK (platform 36, build-tools 36.0.0) from nixpkgs. The signed
  debug APK is `SoftCalCamera.apk`. Build steps:
  - Install the workload with `dotnet workload install android --skip-manifest-update`
    in a writable .NET 10 SDK copy.
  - Build `src/SoftCal.Phone/SoftCal.Phone.csproj` in Release with
    `-p:AndroidSdkDirectory=<sdk>/libexec/android-sdk`, `-p:JavaSdkDirectory=<jdk17>/lib/openjdk`,
    `-p:AndroidPackageFormats=apk` and `-p:UseDefaultPublishRuntimeIdentifier=false`
    (the last flag avoids a Linux host runtime pack restore).
  - Set `USERPROFILE` to a writable directory. The upstream project stores intermediate
    files under `$(USERPROFILE)\Android\build\SoftCal.Phone`.
  - If the Android SDK binutils scripts fail on NixOS, change their `#!/bin/bash` shebang
    to `#!/usr/bin/env bash`.

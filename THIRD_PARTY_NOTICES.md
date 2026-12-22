# Third-party notices

Terminal Launcher is licensed under Apache-2.0. This file records notices for
components bundled in the source tree or rootfs distribution; it does not
replace the licences that accompany those components.

## xterm.js

`third_party/xterm` is MIT-licensed. Its licence text is retained at
`third_party/xterm/LICENSE`; local modifications are documented in
`third_party/xterm/PATCHES.md`.

## Fonts

The following bundled fonts are licensed under the SIL Open Font License 1.1.
The complete licence text is included once at `licenses/OFL-1.1.txt`.

| Font asset | Copyright notice | Upstream source |
| --- | --- | --- |
| `FiraCode-Regular.ttf` | Copyright (c) 2014, The Fira Code Project Authors | https://github.com/tonsky/FiraCode |
| `IBMPlexMono-Regular.ttf` | Copyright © 2017 IBM Corp. with Reserved Font Name "Plex" | https://github.com/google/fonts/tree/main/ofl/ibmplexmono |
| `IBMPlexSansArabic-Regular.ttf` | Copyright © 2017 IBM Corp. with Reserved Font Name "Plex" | https://github.com/google/fonts/tree/main/ofl/ibmplexsansarabic |
| `SpaceMono-Regular.ttf` | Copyright 2016 The Space Mono Project Authors | https://github.com/googlefonts/spacemono |
| `VT323-Regular.ttf` | Copyright 2011, The VT323 Project Authors | https://github.com/google/fonts/tree/main/ofl/vt323 |

## Google ML Kit text recognition

The app includes `com.google.mlkit:text-recognition` (bundled Latin model), a
proprietary library used under the
[ML Kit terms](https://developers.google.com/ml-kit/terms). It reads text off
the screen for `phone screen labels`, on the phone. The components that would
send its usage statistics are removed in `AndroidManifest.xml`.

## Arch Linux ARM keyring data

The rootfs overlay includes public keyring data in
`android/app/src/main/assets/rootfs-overlay/usr/share/pacman/keyrings/` from
the `archlinuxarm-keyring` package, version `20240419-2`. Its source package
and SHA-256 are recorded beside the files in `TERMINAL-LAUNCHER-SOURCE`.
These are public keys, not private signing material.

## ASL SDK

`packages` is the ASL SDK submodule, licensed under Apache-2.0. Its bundled
native-library notices remain in `packages/NOTICE`: PRoot is GPL-2.0,
`talloc` is LGPL-3.0-or-later, and `libandroid-shmem` is BSD-3-Clause. See
that notice for upstream source and provenance information.

## Arch Linux ARM rootfs

The downloadable Arch Linux ARM rootfs is built by `tool/rootfs/build.sh` from
Arch Linux ARM packages. Each package is licensed on its own terms; the image
contains the relevant package licence materials at `/usr/share/licenses`.

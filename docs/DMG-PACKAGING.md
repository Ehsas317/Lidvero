# DMG Packaging — Lidvero

Date: 2026-12-12
Machine/arch: arm64 (`uname -m` → `arm64`). **The DMG is arm64-only** — it contains the arm64 `Lidvero` binary built on this Mac by `./build.sh`; it is not a universal/Intel build.

## Artifact

- Path: `/Users/apple/lidvero/dist/Lidvero.dmg` (left on disk; `dist/` is gitignored)
- Size: 826,934 bytes (808K)
- SHA-256: `384727b1e6cfb02a3e8ec7236fac3e33b6c14c86b2c26310b46846101de126fa`
- Format: compressed read-only UDZO (`UDIF read-only compressed (zlib)`, `hdiutil imageinfo`)
- Volume name: `Lidvero`

## Script

`scripts/make-dmg.sh`

- `set -euo pipefail`, cds to repo root.
- Builds via existing `./build.sh` (does not duplicate its logic) unless `SKIP_BUILD=1`.
- Output path honors `LIDVERO_DMG_OUT` (default `dist/Lidvero.dmg`); creates the output directory first.
- Stages a clean temp dir containing exactly `Lidvero.app` + `Applications -> /Applications` symlink (drag-to-install). No README, no `.DS_Store`/window styling — default icon view.
- Creates the DMG with:
  `hdiutil create -volname "Lidvero" -srcfolder <stage> -ov -format UDZO dist/Lidvero.dmg`
- In-script verification: `codesign --verify --strict` on the staged `Lidvero.app`, `hdiutil verify`, `ls -lh`, `shasum -a 256`.

Usage:

```bash
./scripts/make-dmg.sh
SKIP_BUILD=1 ./scripts/make-dmg.sh
LIDVERO_DMG_OUT=dist/Lidvero.dmg ./scripts/make-dmg.sh
```

## Contents (post-build mount verification)

Mounted read-only outside the script with `hdiutil attach -nobrowse -readonly`, listed, then detached:

```text
$ ls -la /Volumes/Lidvero
total 0
drwx------  4 apple  staff  128 12 Dec 20:59 .
drwxr-xr-x  5 root   wheel  160 12 Dec 20:59 ..
lrwxr-xr-x  1 apple  staff   13 12 Dec 20:59 Applications -> /Applications
drwxr-xr-x  3 apple  staff   96 12 Dec 20:59 Lidvero.app

$ readlink /Volumes/Lidvero/Applications
/Applications

$ ls -lh /Volumes/Lidvero/Lidvero.app/Contents/MacOS/
total 1680
-rwxr-xr-x  1 apple  staff   838K 12 Dec 20:59 Lidvero
```

Exactly two entries: `Lidvero.app` and the `Applications` symlink. Detached after listing (`"disk4" ejected`).

## Verification results

| Check                                                   | Result                                                                                                                                     |
| ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `./build.sh` (via `scripts/make-dmg.sh`)                | PASS — `Build complete!`, `Built Lidvero.app` (pre-existing Sendable warnings in `Engine.swift`/`Detector.swift` only; unrelated to packaging) |
| `codesign --verify --strict` (staged app, in-script)    | PASS (`codesign: OK`)                                                                                                                      |
| `codesign --verify --strict` (mounted app, post-verify) | PASS (`mounted codesign: OK`)                                                                                                              |
| `hdiutil verify dist/Lidvero.dmg`                           | PASS — `hdiutil: verify: checksum of "dist/Lidvero.dmg" is VALID` (CRC32 `$16719401`)                                                          |
| `hdiutil attach -nobrowse -readonly` + `ls`             | PASS — `Lidvero.app` + `Applications -> /Applications` only; detached cleanly                                                                  |
| Binary architecture                                     | `Mach-O 64-bit executable arm64`                                                                                                           |

Note: this macOS emits `hdiutil: WARNING: ... is deprecated. Please use 'diskutil image ...'` warnings for `create`/`verify`/`attach`/`detach`. The required `hdiutil` commands still succeeded; left as specified for this task.

## Repo changes for this task

- `scripts/make-dmg.sh` (new)
- `docs/DMG-PACKAGING.md` (this file)
- `.gitignore`: added `dist/`

`dist/Lidvero.dmg` and `Lidvero.app/` remain on disk, gitignored. `build.sh`/`Package.swift`/`Sources/` were not modified.

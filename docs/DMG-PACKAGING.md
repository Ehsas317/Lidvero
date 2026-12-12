# DMG Packaging — BAT

Date: 2026-12-12
Machine/arch: arm64 (`uname -m` → `arm64`). **The DMG is arm64-only** — it contains the arm64 `BAT` binary built on this Mac by `./build.sh`; it is not a universal/Intel build.

## Artifact

- Path: `/Users/apple/bat/dist/BAT.dmg` (left on disk; `dist/` is gitignored)
- Size: 826,934 bytes (808K)
- SHA-256: `384727b1e6cfb02a3e8ec7236fac3e33b6c14c86b2c26310b46846101de126fa`
- Format: compressed read-only UDZO (`UDIF read-only compressed (zlib)`, `hdiutil imageinfo`)
- Volume name: `BAT`

## Script

`scripts/make-dmg.sh`

- `set -euo pipefail`, cds to repo root.
- Builds via existing `./build.sh` (does not duplicate its logic) unless `SKIP_BUILD=1`.
- Output path honors `BAT_DMG_OUT` (default `dist/BAT.dmg`); creates the output directory first.
- Stages a clean temp dir containing exactly `BAT.app` + `Applications -> /Applications` symlink (drag-to-install). No README, no `.DS_Store`/window styling — default icon view.
- Creates the DMG with:
  `hdiutil create -volname "BAT" -srcfolder <stage> -ov -format UDZO dist/BAT.dmg`
- In-script verification: `codesign --verify --strict` on the staged `BAT.app`, `hdiutil verify`, `ls -lh`, `shasum -a 256`.

Usage:

```bash
./scripts/make-dmg.sh
SKIP_BUILD=1 ./scripts/make-dmg.sh
BAT_DMG_OUT=dist/BAT.dmg ./scripts/make-dmg.sh
```

## Contents (post-build mount verification)

Mounted read-only outside the script with `hdiutil attach -nobrowse -readonly`, listed, then detached:

```text
$ ls -la /Volumes/BAT
total 0
drwx------  4 apple  staff  128 12 Dec 20:59 .
drwxr-xr-x  5 root   wheel  160 12 Dec 20:59 ..
lrwxr-xr-x  1 apple  staff   13 12 Dec 20:59 Applications -> /Applications
drwxr-xr-x  3 apple  staff   96 12 Dec 20:59 BAT.app

$ readlink /Volumes/BAT/Applications
/Applications

$ ls -lh /Volumes/BAT/BAT.app/Contents/MacOS/
total 1680
-rwxr-xr-x  1 apple  staff   838K 12 Dec 20:59 BAT
```

Exactly two entries: `BAT.app` and the `Applications` symlink. Detached after listing (`"disk4" ejected`).

## Verification results

| Check                                                   | Result                                                                                                                                     |
| ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `./build.sh` (via `scripts/make-dmg.sh`)                | PASS — `Build complete!`, `Built BAT.app` (pre-existing Sendable warnings in `Engine.swift`/`Detector.swift` only; unrelated to packaging) |
| `codesign --verify --strict` (staged app, in-script)    | PASS (`codesign: OK`)                                                                                                                      |
| `codesign --verify --strict` (mounted app, post-verify) | PASS (`mounted codesign: OK`)                                                                                                              |
| `hdiutil verify dist/BAT.dmg`                           | PASS — `hdiutil: verify: checksum of "dist/BAT.dmg" is VALID` (CRC32 `$16719401`)                                                          |
| `hdiutil attach -nobrowse -readonly` + `ls`             | PASS — `BAT.app` + `Applications -> /Applications` only; detached cleanly                                                                  |
| Binary architecture                                     | `Mach-O 64-bit executable arm64`                                                                                                           |

Note: this macOS emits `hdiutil: WARNING: ... is deprecated. Please use 'diskutil image ...'` warnings for `create`/`verify`/`attach`/`detach`. The required `hdiutil` commands still succeeded; left as specified for this task.

## Repo changes for this task

- `scripts/make-dmg.sh` (new)
- `docs/DMG-PACKAGING.md` (this file)
- `.gitignore`: added `dist/`

`dist/BAT.dmg` and `BAT.app/` remain on disk, gitignored. `build.sh`/`Package.swift`/`Sources/` were not modified.

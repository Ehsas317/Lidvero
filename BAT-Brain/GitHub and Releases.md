# GitHub and Releases

- Private repo: https://github.com/Ehsas317/BAT (owner Ehsas317)
- CI: `.github/workflows/build.yml` (macos build + selftest, binary-name fallback Sentinel→BAT)
- License: none declared yet (decide before sharing code)
- Signing: ad-hoc today → stable self-signed identity next → Developer ID + notarization only if distributing
- Install: `./build.sh install` → `/Applications/BAT.app` + LaunchAgent `com.bat.app`
- Main commits: initial import f1829ed → stage-1 rename 7f5bbb1/a5356d4 → CI bf46e7b → hardening checkpoint 4e70de3

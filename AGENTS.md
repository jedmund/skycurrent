# Working on SkyCurrent

Cross-platform desktop utility for discovering, benchmarking, and routing Granblue Fantasy (`game.granbluefantasy.jp`) across Akamai edge nodes.

Read [CONTRIBUTING.md](CONTRIBUTING.md) for the full code, UI, and validation rules.

## Layout

- `macos/` — Native Swift 6 / SwiftUI macOS 26+ app (`Package.swift`, `Tests/SkyCurrentTests/`, and `Sources/SkyCurrent/` split into `App/`, `Models/`, `Networking/`, `Store/`, `System/`, `Views/`). Built with `./scripts/build-macos.sh` → `build/bin/SkyCurrent.app`.
- `wails/` — Windows & Linux app (Wails v2), all Go in `package main`:
  - `main.go`, `app.go`, `probe.go`, `hosts.go`, `settings.go` — Core probing, hosts pinning, settings, auto-refresh, and Wails bindings.
  - `platform_windows.go`, `tray_windows.go` — Pure-Go Win32 APIs (Mica/Win10 fallback, PEB browser detection, UAC elevation via `--apply-hosts`, Win32 tray). **No PowerShell.**
  - `platform_linux.go`, `tray_linux.go` — GNOME & KDE Plasma detection, accent colors, `/proc` + Flatpak browser discovery, `pkexec` hosts pinning, XDG autostart, D-Bus StatusNotifierItem tray.
  - `platform_darwin.go`, `platform_other.go`, `tray_other.go` — Non-Windows/Linux stubs for running `go test` / dev builds locally.
- `wails/frontend/` — TypeScript + Vite UI for Windows (Fluent 2 / Mica) and Linux (Libadwaita / Breeze). `src/lib/` holds state, ranking, and types; `src/ui/` holds rendering. Wails bindings live in `wails/frontend/wailsjs/` (regenerate with `wails generate module` from `wails/`).
- `scripts/` — Shared build, version-bumping (`version.json`), lint, install, and release helpers.
- `docs/escape-hatches.md` — Inventory of every AppKit escape hatch in `macos/`.

## Rules

- **Feature parity:** Changes to probing, favorites, sorting, columns, auto-refresh, route health, or terminology must land on both `macos/` and `wails/` unless explicitly OS-specific.
- **macOS build boundary:** Never build macOS with Wails. Always use `./scripts/build-macos.sh`.
- **SwiftUI first:** Every AppKit escape hatch (`NSViewRepresentable`, `NSViewControllerRepresentable`, `NSApplicationDelegateAdaptor`, `NSEvent` monitors, `NSStatusItem`, `NSWindow`/`NSToolbar` access) must have a row in [docs/escape-hatches.md](docs/escape-hatches.md).
- **Strict safety:** Swift 6 strict concurrency, no force unwraps/casts outside tests, document every `@unchecked Sendable` with `// swiftlint:disable:next unchecked_concurrency` and a reason. Strict TypeScript with no `any` or `@ts-ignore`.
- **Shrink baselines, never grow them:** `.swiftlint-baseline.json` holds pre-existing SwiftLint violations (mostly file/body lengths). When fixing one, run `./scripts/lint.sh --update-baseline` in the same commit. Never add new violations to it.
- **No AI prose:** Keep README, UI labels, status messages, and commits concise and human.

## Validate before pushing

```sh
./scripts/lint.sh
(cd macos && swift test)
./scripts/build-macos.sh --no-bump
(cd wails/frontend && npm run build)
(cd wails && CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go vet ./...)
(cd wails && go test -run TestBuildUpdatedHostsContent ./...)
```

If Go exported methods or structs changed, run `(cd wails && PATH="$HOME/go/bin:$PATH" wails generate module)` and include the updated `wails/frontend/wailsjs/` files.

## Commits and MRs

GitLab (remote `origin`) is the source repo.
GitHub (`jedmund/skycurrent`) is a push mirror of `main` and tags. Never push there; the next sync overwrites it.

- Survey first (`git status`, `git diff`, `git log --oneline -5`).
- Stage explicit paths with `git add -- <path> ...`. Never `git add -A`, `git add .`, or `git commit -a`.
- Conventional Commits (`type(scope): summary`), short subject, terse body saying why.
- No AI or tool attribution (`Co-Authored-By`, session trailers) in commits or MR descriptions.
- Never pass `--no-verify` or `--no-gpg-sign`.
- Never publish a release tag (`./scripts/release.sh`) without being asked. Confirm the version number with the user first, and default to a patch (see Versioning in [CONTRIBUTING.md](CONTRIBUTING.md)).

# Contributing to SkyCurrent

SkyCurrent is a cross-platform desktop app for finding faster Akamai edge nodes for Granblue Fantasy (`game.granbluefantasy.jp`) and routing browsers through them.

## Architecture and platform parity

SkyCurrent has two frontends that must stay in feature and terminology parity:

- **`macos/`** — Native macOS 26+ Swift 6 / SwiftUI app (`Network.framework`, Swift Charts, AppKit `NSSplitViewController` inspector, `NSStatusItem` menu bar). Never build it with Wails.
- **`wails/`** — Windows (Win11 Mica / Win10 Fluent 2 + Win32 System Tray) and Linux (GNOME Libadwaita & KDE Plasma Breeze + D-Bus StatusNotifierItem tray) app built with Go and Wails v2.

When adding or changing user-facing behavior:

- Implement it on **both** `macos/` and `wails/` in the same MR unless the change is strictly OS-specific (such as macOS Dock/menu bar mode or Linux Flatpak browser discovery).
- Keep shared contracts synchronized across Swift and Go/TypeScript:
  - Resolver catalog, AWS Tokyo baseline host (`dynamodb.ap-northeast-1.amazonaws.com`), and probe path (`/r?t=`).
  - Route health thresholds (latency degradation / unreachable alerts).
  - Auto-refresh intervals, favorites behavior, and UI terminology (e.g., `System` / `System DNS`, `Pinned`, `Best`, `Routed here`).
- Keep OS integrations native:
  - **macOS:** SwiftUI first. Document every AppKit escape hatch in [docs/escape-hatches.md](docs/escape-hatches.md) in the same MR.
  - **Windows:** Pure Go + Win32 APIs (`platform_windows.go`, `tray_windows.go`). Never shell out to `powershell.exe` or `cmd.exe`.
  - **Linux:** Pure Go (`/proc`, `pkexec`, XDG Autostart, D-Bus `StatusNotifierItem`) with Libadwaita on GNOME and Breeze on KDE Plasma.

## Code standards

### File size and structure

Keep files focused around one responsibility:

- **Swift:** Warn at 400 lines, cap at 600 lines (enforced by `.swiftlint.yml`).
- **Go, TypeScript, CSS:** Target under 500 lines per production file.

The limit is a backstop, not a target. Existing oversized files (`wails/frontend/src/main.ts`, `wails/frontend/src/style.css`, `app.go`, `SkyCurrentStore.swift`, `ProbeEngine.swift`, `probe.go`, etc.) are tracked via `.swiftlint-baseline.json` (for Swift) and should shrink when touched rather than grow further. Split along real responsibilities (state, probing, dialogs, rendering), never into arbitrary `Part1`/`Part2` fragments.

### Swift (macOS)

- Swift 6 strict concurrency everywhere. Do not add `@unchecked Sendable`, `nonisolated(unsafe)`, or `@preconcurrency` without a comment explaining why it is safe (enforced by SwiftLint `unchecked_concurrency`).
- No force unwraps (`!`), `try!`, or `as!` outside tests.
- Prefer native SwiftUI and Liquid Glass APIs over custom chrome. Check Apple Developer Documentation before introducing an AppKit workaround.
- Run `./scripts/lint.sh` before pushing. If a refactor fixes baseline violations, run `./scripts/lint.sh --update-baseline` in the same commit so the baseline only shrinks; never add new violations to the baseline.

### Go (Windows & Linux backend)

- Format all Go files with `gofmt`.
- Keep platform-specific syscalls isolated behind build tags (`*_windows.go`, `*_linux.go`, `*_darwin.go`, `*_other.go`).
- Never leave goroutines without a cancellation path (`context.Context` or stop channel) and clean up timers/tray resources in `shutdown`.
- Validate IP addresses and untrusted inputs at boundaries (`net.ParseIP(...).To4()`).
- Regenerate Wails bindings (`wails generate module` from `wails/`) whenever exported `App` methods or structs change.

### TypeScript & CSS (`wails/frontend/`)

- Strict TypeScript (`strict`, `noUnusedLocals`, `noUnusedParameters`, `noImplicitReturns`). Avoid `any`, `@ts-ignore`, and `@ts-expect-error`.
- Use CSS custom properties from the theme blocks (Fluent 2, GNOME Libadwaita, KDE Breeze) rather than hardcoded per-component colors.
- Escape all interpolated strings in HTML templates (`escapeHtml`).

### UI copy

- Keep labels, tooltips, and status messages direct and human. Avoid filler prose or full-sentence explanations where a structured key-value row or short label works better.

## Environment and validation

| Platform / Check | Command |
| --- | --- |
| All local lints (SwiftLint, `gofmt`, `go vet`, `tsc`) | `./scripts/lint.sh` |
| macOS unit tests | `(cd macos && swift test)` |
| macOS production `.app` build | `./scripts/build-macos.sh --no-bump` |
| Frontend typecheck & bundle | `(cd wails/frontend && npm run build)` |
| Go unit tests (offline-safe) | `(cd wails && go test -run TestBuildUpdatedHostsContent ./...)` |
| Windows cross-compile vet | `(cd wails && CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go vet ./...)` |
| Windows production `.exe` build | `./scripts/build-windows.sh --no-bump` |
| Linux build (native or Docker on macOS) | `./scripts/build-linux.sh --no-bump` |

Run focused validation for the platforms you touched and report what ran and passed in your MR description.

## Commits, merge requests, and releases

- Use **Conventional Commits** (`feat:`, `fix:`, `refactor:`, `chore:`, `docs:`, `ci:`, `test:`), with an optional scope (`feat(macos): ...`, `fix(windows): ...`).
- Stage explicit paths (`git add -- <path> ...`). Do not use `git add -A`, `git add .`, or `git commit -a`.
- Keep commits focused: separate refactors from behavior changes and generated Wails bindings/build bumps from feature edits where practical.
- Never pass `--no-verify` or `--no-gpg-sign`.
- Do not include AI or tool attribution (`Co-Authored-By`, session trailers, etc.) in commits or MR descriptions.
- Do not commit build outputs (`build/bin/`, `dist/`, `wails/build/bin/`, `wails/frontend/dist/`, `macos/.build/`).
- Cut releases with `./scripts/release.sh` (pushes a `v*` tag that builds macOS, Windows, and Linux and publishes to GitLab and GitHub via `.gitlab-ci.yml`).
- `feat`, `fix`, `perf`, and `style` subjects appear in the release notes, so write them for users. Use `refactor`, `chore`, `docs`, `ci`, or `test` for everything else. Preview the next release with `./scripts/release-notes.sh next HEAD`.

### macOS signing

Release builds are signed with the Developer ID certificate in the Mac runner's login keychain, then notarized by `scripts/notarize-macos.sh`. That needs three protected CI variables: `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_KEY_PATH` (type **File**). The release stops if either step fails. Local builds are signed ad hoc.

### Versioning

| Bump | When | Command |
| --- | --- | --- |
| Patch (1.1.**1**) | Default. Fixes, visual polish, and small changes to existing features | `./scripts/release.sh` |
| Minor (1.**2**.0) | Users can do something they couldn't before | `./scripts/release.sh minor` |
| Major (**2**.0.0) | A redesign, or a change that breaks saved settings or drops an OS version | `./scripts/release.sh major` |

A `feat` commit doesn't need a minor release on its own. The build number goes up with every release. When in doubt, use a patch.

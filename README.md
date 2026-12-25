# SkyCurrent

Desktop tool for finding faster Akamai edge nodes for Granblue Fantasy (`game.granbluefantasy.jp`).

Granblue's game domain sits behind Akamai in front of AWS Japan (`ap-northeast-1`). A normal `ping` only measures your hop to the nearest Akamai edge, not the trip from that edge back to Tokyo. Different DNS resolvers return different Akamai PoPs, and some have much better routing to AWS Japan than others.

SkyCurrent queries your system DNS and a set of public resolvers to collect Akamai edge IPs, benchmarks each one over a warm TLS connection against an uncached origin path, and compares them against your direct latency to AWS Tokyo (`dynamodb.ap-northeast-1.amazonaws.com`).

## Usage

Pick any tested IP from the table and open the inspector (`⌃⌘I` on macOS, `Ctrl+I` on Windows) to:

- **Launch a browser routed to that IP** using `--host-resolver-rules="MAP game.granbluefantasy.jp <IP>"`. Supports Vivaldi, Chrome, SRWare Iron, Edge, Brave, and Chromium using your normal profile (prompts to restart the browser if it's already open). Chromium will show an "unsupported command-line flag" banner at the top; that's normal and can be dismissed.
- **Monitor a PoP live** (`⌘L` / `Ctrl+L`) with warm requests every 1.5s, or retest it 5 times.
- **Copy the launch flag** or **pin the IP in your hosts file** temporarily. Akamai rotates edge IPs over time, so unpin when you're done or if a route degrades.

You can set your default browser, manage saved custom IPs, toggle launch at login, and optionally hide Chromium's flag warning banner (`--test-type`) in Settings (`⌘,` on macOS, `Ctrl+,` on Windows/Linux).

- **macOS:** Settings lets you run in the menu bar only, both the Dock and menu bar, or the Dock only.
- **Windows:** Closing the window minimizes to the System Tray (`Quit SkyCurrent` in the tray menu or `Ctrl+Q` to exit).
- **Linux (GNOME & KDE Plasma):** Automatically adopts Libadwaita styling + GNOME accent colors on GNOME and Breeze styling + `kdeglobals` accent colors on KDE Plasma. Supports native packages and Flatpak browsers, PolicyKit (`pkexec`) for `/etc/hosts`, XDG autostart, and a D-Bus StatusNotifierItem tray on KDE Plasma (and GNOME with AppIndicator).

## Project layout

- `macos/` — Native Swift/SwiftUI app for macOS 26+ using `Network.framework` and Swift Charts.
- `wails/` — Windows (Fluent 2 / Mica with Win 10 fallback) and Linux (GNOME Libadwaita & KDE Breeze) app built with Go and Wails v2. The UI is in `wails/frontend/`.
- `scripts/` — Build, lint, install, and release scripts. Built apps go to `build/bin/`.

## Building

Build numbers are tracked in `version.json` and incremented automatically by the build scripts (pass `--no-bump` to rebuild without incrementing).

### Both platforms (shared build number)

```bash
./scripts/build-all.sh
```

### macOS

Requires macOS 26+ and Xcode 26+:

```bash
./scripts/build-macos.sh
# outputs build/bin/SkyCurrent.app

cd macos && swift test
```

### Windows

Requires Go, Node.js, and Wails v2:

```bash
./scripts/build-windows.sh
# outputs build/bin/SkyCurrent.exe

cd wails && go test ./...
```

### Linux (GNOME & KDE Plasma)

Requires Go, Node.js, Wails v2, `libgtk-3-dev`, and `libwebkit2gtk-4.1-dev` (or Docker on macOS):

```bash
./scripts/build-linux.sh
# native on Linux -> build/bin/SkyCurrent-linux
# via Docker on macOS -> build/bin/SkyCurrent-linux-amd64

# Install binary, icon, and .desktop entry to ~/.local
./scripts/install-linux.sh
```

## Releases

Pushing a version tag (`v*`) triggers `.gitlab-ci.yml`, which builds macOS (on the Apple Silicon runner), Windows, and Linux in parallel, uploads binaries + `SHA256SUMS.txt` to the GitLab Generic Package Registry, and publishes a GitLab Release. The same files are then published as a [GitHub release](https://github.com/jedmund/skycurrent/releases).

Development happens on GitLab. The GitHub repository is a mirror of `main` and the version tags.

```bash
./scripts/release.sh 1.0.1
```

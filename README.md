# SkyCurrent

Desktop tool for finding faster Akamai edge nodes for Granblue Fantasy (`game.granbluefantasy.jp`).

Granblue's game domain sits behind Akamai in front of AWS Japan (`ap-northeast-1`). A normal `ping` only measures your hop to the nearest Akamai edge, not the trip from that edge back to Tokyo. Different DNS resolvers return different Akamai PoPs, and some have much better routing to AWS Japan than others.

SkyCurrent queries your system DNS and a set of public resolvers to collect Akamai edge IPs, benchmarks each one over a warm TLS connection against an uncached origin path, and compares them against your direct latency to AWS Tokyo (`dynamodb.ap-northeast-1.amazonaws.com`).

## Usage

Pick any tested IP from the table and open the inspector (`⌃⌘I` on macOS, `Ctrl+I` on Windows) to:

- **Launch a browser routed to that IP** using `--host-resolver-rules="MAP game.granbluefantasy.jp <IP>"`. Supports Vivaldi, Chrome, SRWare Iron, Edge, Brave, and Chromium using your normal profile (prompts to restart the browser if it's already open). Chromium will show an "unsupported command-line flag" banner at the top; that's normal and can be dismissed.
- **Monitor a PoP live** (`⌘L` / `Ctrl+L`) with warm requests every 1.5s, or retest it 5 times.
- **Copy the launch flag** or **pin the IP in your hosts file** temporarily. Akamai rotates edge IPs over time, so unpin when you're done or if a route degrades.

You can set your default browser in Settings (`⌘,` on macOS, `Ctrl+,` on Windows). On macOS, Settings also lets you run SkyCurrent in the menu bar only, both the Dock and menu bar, or the Dock only. On Windows, closing the window minimizes it to the System Tray (use `Quit SkyCurrent` from the tray menu or `Ctrl+Q` to exit).

## Project layout

- `macos/` — Native Swift/SwiftUI app for macOS 26+ using `Network.framework` and Swift Charts.
- Root Go code + `frontend/` — Windows app built with Go and Wails v2 (WebView2, Windows 11 Mica with opaque fallback on Windows 10).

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

go test ./...
```

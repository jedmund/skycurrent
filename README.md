# SkyCurrent

A native macOS & Windows utility for discovering and benchmarking **Akamai edge PoPs** in front of **Granblue Fantasy** (`game.granbluefantasy.jp` → AWS Japan `ap-northeast-1`).

## Architecture
- **macOS (`macos/`):** 100% native **Swift 6 + SwiftUI + macOS Liquid Glass** app using Apple's `Network.framework` (`NWConnection` + `EstablishmentReport`), `Swift Charts`, `NSWorkspace` (real browser app icons, default-profile launch, active route tracking), AppKit `NSSplitViewController` full-height inspector (starts closed), native `Table`, `.toolbar`, `.safeAreaBar`, and Settings (`⌘,`).
- **Windows (root Go + Wails v2):** Windows 11 **Mica + Fluent 2** WebView2 `.exe` with full feature parity — collapsible right inspector (starts closed), Settings dialog (`Ctrl+,`) for Default Browser & active route tracking, direct-launch browser flyout, real extracted `.exe` icons, Live Monitor, and UAC-elevated hosts pinning.

## What it does
- **Measures your AWS Tokyo baseline** (`dynamodb.ap-northeast-1.amazonaws.com`) so you know your physical RTT floor to Japan.
- **Discovers Akamai edge IPs** across System DNS, 10 public DNS resolvers (Cloudflare, Google DNS, Quad9, OpenDNS, Level3, AdGuard, ControlD, Quad101, CleanBrowsing, Verisign), and regional Google DoH ECS queries—plus custom IPs.
- **Benchmarks true origin TTFB** over a warm persistent TLS connection to uncached `/r?t=...`, separating **Edge Ping** (TCP handshake to Akamai) from **Origin TTFB** to AWS Japan.
- **Live Monitor (`⌘L`):** Streams warm origin pings every `1.5s` into a real-time sparkline.
- **Safe PoP switching:**
  - **Launch Browser:** Launches your default Chromium browser profile (Vivaldi, Google Chrome, SRWare Iron, Microsoft Edge, Brave, Chromium) with `--host-resolver-rules` (prompts to cleanly restart the browser if already running so your login and tabs stay intact).
  - **Copy Flag:** Copies `--host-resolver-rules="MAP game.granbluefantasy.jp <IP>"`.
  - **Pin / Unpin Hosts:** Temporarily pins the selected IP in `/etc/hosts` (macOS) or `C:\Windows\System32\drivers\etc\hosts` (Windows) and flushes the OS DNS cache.

## Building

### macOS (Native SwiftUI Liquid Glass `.app`)
Requires macOS 26+ and Xcode 26+:

```bash
./scripts/build-macos.sh
# Output: build/bin/SkyCurrent.app

cd macos && swift test
```

### Windows (`.exe`)
Requires Go, Node.js, and Wails v2:

```bash
wails build -platform windows/amd64
# Output: build/bin/SkyCurrent.exe
```

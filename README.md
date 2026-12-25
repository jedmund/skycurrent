# SkyCurrent

SkyCurrent is a tool for finding Akamai edge nodes for Granblue Fantasy. In theory, this helps you always connect to the node with the fastest connection to game servers.

![SkyCurrent on macOS, showing a list of edge nodes](docs/images/skycurrent-macos.png)

![SkyCurrent on Windows, with the Inspector pane open](docs/images/skycurrent-windows.png)

## Why is this needed?

After the two-week timeskip (also known as the AWS migration), Granblue Fantasy's server infrastructure now sits behind what's called a **CDN (content delivery network)**. This CDN, Akamai, has many servers around the world, and pinging `game.granbluefantasy.jp` only connects you to the closest one. That server then facilitates your connection to the actual Granblue Fantasy servers in Japan.

The problem is, some of these Akamai servers, or **edge nodes**, are not always that close to you, and your ISP may route you to an edge node that isn't that great. SkyCurrent surfaces several nearby edge nodes and lets you manually pick one for one browser, or for your entire computer.

## How to use

When you open SkyCurrent, it will run a scan for edge nodes and measure them against AWS Tokyo servers. You'll be able to see your default DNS-selected edge nodes as **System**, and the best possible edge node will be marked as **Best**.

Double-click on a row to open the **Inspector pane**, where you can set a DNS override for a specific browser, or add it to your system via the `hosts` file.

There are a few other features you can explore for yourself, such as:

- Starring known good servers so you can easily come back to them later
- Showing a live readout of pings from a server
- Automatically refreshing the edge server list on a time interval
- A desktop GUI and a menu bar/tray icon for minimized use

## How to download

Visit the [Releases page](https://github.com/jedmund/skycurrent/releases/latest) for the most up-to-date version of the app for your platform. SkyCurrent is built for macOS, Windows, and some Linux desktop environments.

## Q&A

**What browsers are supported?**

- Google Chrome
- Microsoft Edge
- Vivaldi
- SRWare Iron
- Brave
- Chromium

**Is there any risk to my account for using this tool?**

No, there should be no risk. SkyCurrent sends small test requests to Granblue Fantasy to measure server response times, but these requests don't include your account or game data.

**There's a banner in my browser after I route my browser via SkyCurrent. How do I turn it off?**

This banner is harmless and is your browser doing its job. Find the **Hide Chromium flag warning banner** in Settings and the banner should go away the next time you launch your browser from SkyCurrent.

## How to build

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

## Contributing

Found a bug or have an idea? [Open an issue](https://github.com/jedmund/skycurrent/issues). This repository is a mirror, so please open an issue before working on a pull request. See [CONTRIBUTING.md](CONTRIBUTING.md) for code guidelines.

## License

SkyCurrent is available under the [MIT License](LICENSE).

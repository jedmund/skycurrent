import AppKit
import SwiftUI

struct MenuBarView: View {
    @Bindable var store: SkyCurrentStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme

    private var topResults: [ProbeResult] {
        // Show fastest PoP per /24 cluster (up to 6) so the popover stays scannable
        let sorted = store.results
            .filter { $0.error == nil && $0.originTtfbMs > 0 }
            .sorted { $0.originTtfbMs < $1.originTtfbMs }
        var seen: Set<String> = []
        var picked: [ProbeResult] = []
        for item in sorted {
            if !seen.contains(item.subnetPrefix) || item.ip == store.pinnedIP || !store.activeBrowsers(for: item.ip).isEmpty {
                seen.insert(item.subnetPrefix)
                picked.append(item)
            }
            if picked.count >= 6 { break }
        }
        return picked
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection

            if store.showMenuBarRestartPrompt, let browser = store.pendingRestartBrowser, let ip = store.pendingRestartIP {
                Divider()
                restartPromptBanner(browser: browser, ip: ip)
            }

            if !store.sortedActiveRoutes.isEmpty || store.pinnedIP != nil {
                Divider()
                activeStatusSection
            }

            Divider()
            popsSection

            Divider()
            footerSection
        }
        .frame(width: 320)
        .onAppear {
            store.ensureInitialScanStarted()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("SkyCurrent")
                    .font(.headline)
                Text(headerSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer()

            Button {
                store.startScan()
            } label: {
                if store.isScanning {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                }
            }
            .buttonStyle(.borderless)
            .disabled(store.isScanning)
            .help("Scan Akamai PoPs")

            Button {
                openMainWindow()
            } label: {
                Image(systemName: "macwindow")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("Open SkyCurrent Window")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var headerSubtitle: String {
        if store.isScanning {
            return store.scanTotal > 0
                ? "Testing \(store.scanCompleted)/\(store.scanTotal) PoPs…"
                : "Discovering PoPs…"
        }
        return store.subtitleText
    }

    // MARK: - Inline Restart Confirmation (works even when main window is closed)

    private func restartPromptBanner(browser: BrowserApp, ip: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(nsImage: browser.menuIcon)
                Text("\(browser.name) is running")
                    .font(.callout.weight(.semibold))
            }
            Text("Restart \(browser.name) with your default profile routed to \(ip)?")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Restart \(browser.name)") {
                    store.showMenuBarRestartPrompt = false
                    store.confirmRestartAndLaunch()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Cancel") {
                    store.showMenuBarRestartPrompt = false
                    store.pendingRestartBrowser = nil
                    store.pendingRestartIP = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.08))
    }

    // MARK: - Active Route & Hosts Pin Status

    private var activeStatusSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(store.sortedActiveRoutes) { route in
                HStack(spacing: 7) {
                    Image(nsImage: route.browser.menuIcon)
                    Text(route.browser.name)
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text(route.ip)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if let pinned = store.pinnedIP {
                HStack(spacing: 6) {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("Pinned \(pinned)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Unpin") {
                        store.unpinHosts()
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .underline()
                    .disabled(store.isPinBusy)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Top PoPs

    private var popsSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            if topResults.isEmpty {
                HStack(spacing: 8) {
                    if store.isScanning {
                        ProgressView().controlSize(.small)
                        Text("Benchmarking Akamai PoPs…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No PoPs scanned yet")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 18)
            } else {
                ForEach(topResults) { item in
                    popRow(item)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
    }

    private func popRow(_ item: ProbeResult) -> some View {
        let optimal = store.isOptimal(item)
        let isBest = store.bestResult?.ip == item.ip
        let isPinned = store.pinnedIP == item.ip
        let activeHere = store.activeBrowsers(for: item.ip)

        return HStack(spacing: 6) {
            Button {
                if let browser = store.defaultBrowser {
                    store.requestLaunchBrowser(browser, ip: item.ip, fromMenuBar: true)
                } else {
                    inspectInWindow(item.ip)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(item.ip)
                        .font(.system(.callout, design: .monospaced))
                        .fontWeight(.medium)

                    if !activeHere.isEmpty {
                        ForEach(activeHere) { b in
                            Image(nsImage: b.menuIcon)
                        }
                    }

                    if isPinned {
                        miniBadge("Pinned", color: .orange)
                    } else if isBest {
                        miniBadge("Best", color: windAccentColor)
                    } else if item.isCurrent {
                        miniBadge("Current", color: .blue)
                    }

                    Spacer(minLength: 4)

                    Text(String(format: "%.1f ms", item.originTtfbMs))
                        .font(.callout.monospacedDigit())
                        .fontWeight(optimal ? .semibold : .regular)
                        .foregroundStyle(optimal ? windAccentColor : .secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(
                store.defaultBrowser.map { "Click to launch \($0.name) routed to \(item.ip)" }
                    ?? "Inspect \(item.ip)"
            )

            Menu {
                if !store.browsers.isEmpty {
                    ForEach(store.browsers) { browser in
                        Button {
                            store.requestLaunchBrowser(browser, ip: item.ip, fromMenuBar: true)
                        } label: {
                            Label {
                                Text("Open in \(browser.name)")
                            } icon: {
                                Image(nsImage: browser.menuIcon)
                            }
                        }
                    }
                    Divider()
                }

                Button {
                    inspectInWindow(item.ip)
                } label: {
                    Label("Inspect in Window", systemImage: "sidebar.trailing")
                }

                Button {
                    let flag = SystemIntegration.launchFlag(for: item.ip)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(flag, forType: .string)
                } label: {
                    Label("Copy Launch Flag", systemImage: "doc.on.doc")
                }

                Button(role: isPinned ? .destructive : nil) {
                    if isPinned {
                        store.unpinHosts()
                    } else {
                        store.pinHosts(ip: item.ip)
                    }
                } label: {
                    Label(
                        isPinned ? "Remove /etc/hosts Pin" : "Pin to /etc/hosts…",
                        systemImage: isPinned ? "pin.slash" : "pin"
                    )
                }
                .disabled(store.isPinBusy)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.001), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 4) {
            Button("Open SkyCurrent") {
                openMainWindow()
            }
            .buttonStyle(.borderless)
            .font(.callout)

            Spacer()

            Button("Settings…") {
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
                DispatchQueue.main.async {
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .foregroundStyle(.secondary)

            Text("·")
                .foregroundStyle(.tertiary)

            Button("Quit") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    // MARK: - Helpers

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first(where: { $0.identifier?.rawValue == "main" })?.makeKeyAndOrderFront(nil)
        }
    }

    private func inspectInWindow(_ ip: String) {
        store.userPickedIP = true
        store.selectedIP = ip
        store.isInspectorPresented = true
        openMainWindow()
    }

    private func miniBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }

    private var windAccentColor: Color {
        colorScheme == .dark
            ? Color(red: 0.24, green: 0.89, blue: 0.54)
            : Color(red: 0.0, green: 0.45, blue: 0.28)
    }
}

import AppKit
import SwiftUI

/// Native AppKit `NSStatusItem` + `NSMenu` controller so every row, submenu,
/// and shortcut gets genuine macOS Liquid Glass hover highlights and keyboard tracking.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let store: SkyCurrentStore
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var observationTask: Task<Void, Never>?

    init(store: SkyCurrentStore) {
        self.store = store
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        syncVisibility()
    }

    func syncVisibility() {
        if store.displayMode.showsMenuBar {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                item.menu = menu
                statusItem = item
            }
            updateStatusIcon()
        } else if let existing = statusItem {
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
        }
    }

    func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbolName = store.routeAlert != nil
            ? "exclamationmark.triangle"
            : "point.bottomleft.forward.to.point.topright.scurvepath"
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "SkyCurrent")
        img?.isTemplate = true
        button.image = img
        button.toolTip = store.routeAlert?.message ?? "SkyCurrent"
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.ensureInitialScanStarted()
        menu.removeAllItems()

        // 1. Top status header card (custom SwiftUI view hosted cleanly in NSMenu)
        let headerItem = NSMenuItem()
        let headerView = MenuBarHeaderView(store: store)
        let hosting = NSHostingView(rootView: headerView)
        let targetWidth: CGFloat = 292
        let size = hosting.fittingSize
        hosting.frame = NSRect(x: 0, y: 0, width: targetWidth, height: max(size.height, 44))
        headerItem.view = hosting
        menu.addItem(headerItem)

        menu.addItem(.separator())

        // 2. One-click quick launch for the fastest node
        if let best = store.bestResult, let defBrowser = store.defaultBrowser {
            let quickItem = NSMenuItem(
                title: String(format: "Launch %@ → %@ (%.1f ms)", defBrowser.name, best.ip, best.originTtfbMs),
                action: #selector(handleLaunchAction(_:)),
                keyEquivalent: ""
            )
            quickItem.target = self
            quickItem.image = defBrowser.menuIcon
            quickItem.representedObject = LaunchPayload(browser: defBrowser, ip: best.ip)
            menu.addItem(quickItem)
            menu.addItem(.separator())
        }

        // 3. Top Akamai nodes (each row has native hover highlight + cascading submenu)
        let nodes = topMenuNodes()
        menu.addItem(.sectionHeader(title: "Akamai Nodes"))

        if nodes.isEmpty {
            let emptyItem = NSMenuItem(
                title: store.isScanning ? "Benchmarking Akamai nodes…" : "No nodes scanned yet",
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for node in nodes {
                menu.addItem(makeNodeMenuItem(node, menuWidth: targetWidth))
            }
        }

        menu.addItem(.separator())

        // 4. Primary app actions (with native hover & right-aligned shortcuts)
        let openItem = NSMenuItem(title: "Open SkyCurrent", action: #selector(handleOpenWindow), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let scanItem = NSMenuItem(
            title: store.isScanning ? "Scanning…" : "Scan Akamai Nodes",
            action: #selector(handleScan),
            keyEquivalent: "r"
        )
        scanItem.keyEquivalentModifierMask = .command
        scanItem.target = self
        scanItem.isEnabled = !store.isScanning
        menu.addItem(scanItem)

        if let pinned = store.pinnedIP {
            let unpinItem = NSMenuItem(
                title: "Unpin /etc/hosts (\(pinned))",
                action: #selector(handleUnpin),
                keyEquivalent: ""
            )
            unpinItem.target = self
            unpinItem.isEnabled = !store.isPinBusy
            menu.addItem(unpinItem)
        }

        for route in store.sortedActiveRoutes {
            let clearItem = NSMenuItem(
                title: "Reset \(route.browser.name) Override (\(route.ip))",
                action: #selector(handleClearOverrideAction(_:)),
                keyEquivalent: ""
            )
            clearItem.target = self
            clearItem.image = route.browser.menuIcon
            clearItem.representedObject = route.browser
            menu.addItem(clearItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.keyEquivalentModifierMask = .command
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit SkyCurrent", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = .command
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Node Item & Cascading Submenu

    private func topMenuNodes() -> [ProbeResult] {
        let sorted = store.results
            .filter { $0.error == nil && $0.originTtfbMs > 0 }
            .sorted { $0.originTtfbMs < $1.originTtfbMs }
        var seen: Set<String> = []
        var picked: [ProbeResult] = []
        for item in sorted {
            if !seen.contains(item.subnetPrefix)
                || item.ip == store.pinnedIP
                || item.isFavorite
                || !store.activeBrowsers(for: item.ip).isEmpty
            {
                seen.insert(item.subnetPrefix)
                picked.append(item)
            }
            if picked.count >= 6 { break }
        }
        // Always include pinned, favorite, or active-browser nodes even if ranked below top 6 or failed
        let pickedIPs = Set(picked.map(\.ip))
        for item in store.results {
            guard !pickedIPs.contains(item.ip) else { continue }
            if item.ip == store.pinnedIP || item.isFavorite || !store.activeBrowsers(for: item.ip).isEmpty {
                picked.append(item)
            }
        }
        return picked
    }

    private func makeNodeMenuItem(_ node: ProbeResult, menuWidth: CGFloat) -> NSMenuItem {
        let item = NSMenuItem(title: node.ip, action: nil, keyEquivalent: "")
        item.attributedTitle = formattedNodeTitle(node, width: menuWidth)

        if let activeBrowser = store.activeBrowsers(for: node.ip).first {
            item.image = activeBrowser.menuIcon
        }

        // Cascading native submenu on hover
        let sub = NSMenu()
        sub.autoenablesItems = false

        if !node.location.isEmpty {
            sub.addItem(.sectionHeader(title: node.location))
        }

        if let def = store.defaultBrowser {
            let launchDef = NSMenuItem(
                title: "Launch in \(def.name)",
                action: #selector(handleLaunchAction(_:)),
                keyEquivalent: ""
            )
            launchDef.target = self
            launchDef.image = def.menuIcon
            launchDef.representedObject = LaunchPayload(browser: def, ip: node.ip)
            sub.addItem(launchDef)
        }

        for other in store.alternateBrowsers {
            let openOther = NSMenuItem(
                title: "Open in \(other.name)",
                action: #selector(handleLaunchAction(_:)),
                keyEquivalent: ""
            )
            openOther.target = self
            openOther.image = other.menuIcon
            openOther.representedObject = LaunchPayload(browser: other, ip: node.ip)
            sub.addItem(openOther)
        }

        if !store.browsers.isEmpty {
            sub.addItem(.separator())
        }

        let activeHere = store.activeBrowsers(for: node.ip)
        for activeBrowser in activeHere {
            let resetItem = NSMenuItem(
                title: "Reset \(activeBrowser.name) Override",
                action: #selector(handleClearOverrideAction(_:)),
                keyEquivalent: ""
            )
            resetItem.target = self
            resetItem.image = activeBrowser.menuIcon
            resetItem.representedObject = activeBrowser
            sub.addItem(resetItem)
        }
        if !activeHere.isEmpty {
            sub.addItem(.separator())
        }

        let favItem = NSMenuItem(
            title: node.isFavorite ? "Remove from Favorites" : "Add to Favorites",
            action: #selector(handleToggleFavoriteAction(_:)),
            keyEquivalent: ""
        )
        favItem.target = self
        favItem.representedObject = node.ip
        sub.addItem(favItem)

        let inspectItem = NSMenuItem(
            title: "Inspect in Window",
            action: #selector(handleInspectAction(_:)),
            keyEquivalent: ""
        )
        inspectItem.target = self
        inspectItem.representedObject = node.ip
        sub.addItem(inspectItem)

        let copyItem = NSMenuItem(
            title: "Copy Launch Flag",
            action: #selector(handleCopyFlagAction(_:)),
            keyEquivalent: ""
        )
        copyItem.target = self
        copyItem.representedObject = node.ip
        sub.addItem(copyItem)

        let isPinned = store.pinnedIP == node.ip
        let pinItem = NSMenuItem(
            title: isPinned ? "Remove /etc/hosts Pin" : "Pin to /etc/hosts…",
            action: #selector(handleTogglePinAction(_:)),
            keyEquivalent: ""
        )
        pinItem.target = self
        pinItem.representedObject = node.ip
        pinItem.isEnabled = !store.isPinBusy
        sub.addItem(pinItem)

        if store.customIPs.contains(node.ip) {
            sub.addItem(.separator())
            let removeCustom = NSMenuItem(
                title: "Remove Custom IP",
                action: #selector(handleRemoveCustomIPAction(_:)),
                keyEquivalent: ""
            )
            removeCustom.target = self
            removeCustom.representedObject = node.ip
            sub.addItem(removeCustom)
        }

        item.submenu = sub
        return item
    }

    private func formattedNodeTitle(_ node: ProbeResult, width: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        let rightStop = NSTextTab(textAlignment: .right, location: width - 48)
        paragraph.tabStops = [rightStop]

        let attr = NSMutableAttributedString()

        let ipAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium),
            .paragraphStyle: paragraph,
        ]
        attr.append(NSAttributedString(string: node.ip, attributes: ipAttrs))

        let tag: String? = if store.pinnedIP == node.ip {
            "  Pinned"
        } else if node.isFavorite {
            "  ★"
        } else if store.bestResult?.ip == node.ip {
            "  Best"
        } else if node.isCurrent {
            "  System"
        } else {
            nil
        }

        if let tag {
            let tagColor: NSColor = if store.pinnedIP == node.ip {
                .systemOrange
            } else if node.isFavorite {
                .systemYellow
            } else if store.bestResult?.ip == node.ip {
                .systemGreen
            } else {
                .systemBlue
            }
            attr.append(NSAttributedString(string: tag, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: tagColor,
                .paragraphStyle: paragraph,
            ]))
        }

        let optimal = store.isOptimal(node)
        let msText: String
        let msColor: NSColor
        let msWeight: NSFont.Weight
        if node.error != nil || node.originTtfbMs <= 0 {
            msText = "\tError"
            msColor = .systemRed
            msWeight = .regular
        } else {
            msText = String(format: "\t%.1f ms", node.originTtfbMs)
            msColor = optimal ? .systemGreen : .secondaryLabelColor
            msWeight = optimal ? .semibold : .regular
        }
        attr.append(NSAttributedString(
            string: msText,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: msWeight),
                .foregroundColor: msColor,
                .paragraphStyle: paragraph,
            ]
        ))

        return attr
    }

    // MARK: - Actions

    @objc private func handleLaunchAction(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? LaunchPayload else { return }
        store.launchBrowserFromMenuBar(payload.browser, ip: payload.ip)
    }

    @objc private func handleToggleFavoriteAction(_ sender: NSMenuItem) {
        guard let ip = sender.representedObject as? String else { return }
        store.toggleFavorite(ip)
    }

    @objc private func handleInspectAction(_ sender: NSMenuItem) {
        guard let ip = sender.representedObject as? String else { return }
        store.userPickedIP = true
        store.selectedIP = ip
        store.isInspectorPresented = true
        store.openMainWindow()
    }

    @objc private func handleCopyFlagAction(_ sender: NSMenuItem) {
        guard let ip = sender.representedObject as? String else { return }
        let flag = SystemIntegration.launchFlag(for: ip)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(flag, forType: .string)
    }

    @objc private func handleTogglePinAction(_ sender: NSMenuItem) {
        guard let ip = sender.representedObject as? String else { return }
        if store.pinnedIP == ip {
            store.unpinHosts()
        } else {
            store.pinHosts(ip: ip)
        }
    }

    @objc private func handleRemoveCustomIPAction(_ sender: NSMenuItem) {
        guard let ip = sender.representedObject as? String else { return }
        store.removeCustomIP(ip)
    }

    @objc private func handleClearOverrideAction(_ sender: NSMenuItem) {
        guard let browser = sender.representedObject as? BrowserApp else { return }
        store.requestClearBrowserOverride(browser)
    }

    @objc private func handleOpenWindow() {
        store.openMainWindow()
    }

    @objc private func handleScan() {
        store.startScan()
    }

    @objc private func handleUnpin() {
        store.unpinHosts()
    }

    @objc private func handleOpenSettings() {
        store.openSettingsWindow()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}

private final class LaunchPayload: NSObject {
    let browser: BrowserApp
    let ip: String

    init(browser: BrowserApp, ip: String) {
        self.browser = browser
        self.ip = ip
    }
}

// MARK: - Custom Header View Hosted Inside NSMenu

private struct MenuBarHeaderView: View {
    var store: SkyCurrentStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("SkyCurrent")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text(headerMetric)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if !store.sortedActiveRoutes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(store.sortedActiveRoutes) { route in
                        HStack(spacing: 6) {
                            Image(nsImage: route.browser.menuIcon)
                            Text(route.browser.name)
                                .font(.system(size: 11.5, weight: .medium))
                            Spacer()
                            Text(route.ip)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let best = store.bestResult, let cur = store.currentResult, cur.error == nil {
                let gain = cur.originTtfbMs - best.originTtfbMs
                if best.ip != cur.ip && gain >= 8 {
                    Text(String(format: "%@ is %.0f ms faster than System DNS", best.ip, gain))
                        .font(.system(size: 11.5))
                        .foregroundStyle(windAccentColor)
                } else {
                    Text(String(format: "System DNS (%.0f ms) is already optimal", cur.originTtfbMs))
                        .font(.system(size: 11.5))
                        .foregroundStyle(windAccentColor)
                }
            } else if store.isScanning {
                Text(store.scanTotal > 0 ? "Testing \(store.scanCompleted) of \(store.scanTotal) nodes…" : "Discovering Akamai nodes…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            if let alert = store.routeAlert {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                    Text(alert.message)
                        .font(.system(size: 11.5, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(alert.severity == .critical ? .red : .orange)
            }

            if let pinned = store.pinnedIP {
                HStack(spacing: 5) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                    Text(store.pinnedAgeLabel.map { "Hosts pinned to \(pinned) · \($0)" } ?? "Hosts pinned to \(pinned)")
                        .font(.system(size: 11.5, design: .monospaced))
                }
                .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(width: 292, alignment: .leading)
    }

    private var headerMetric: String {
        if let base = store.baseline, base.ttfbMs > 0 {
            return String(format: "AWS Tokyo %.1f ms", base.ttfbMs)
        }
        return SkyCurrentConfig.targetHost
    }

    private var windAccentColor: Color {
        colorScheme == .dark
            ? Color(red: 0.24, green: 0.89, blue: 0.54)
            : Color(red: 0.0, green: 0.45, blue: 0.28)
    }
}

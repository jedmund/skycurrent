import SwiftUI

struct ContentView: View {
    @Bindable var store: SkyCurrentStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        SplitInspectorContainer(
            isInspectorPresented: $store.isInspectorPresented,
            isCenterToolbarVisible: $store.isCenterToolbarVisible,
            isInspectorToolbarVisible: $store.isInspectorToolbarVisible,
            centerToolbarOpacity: $store.centerToolbarOpacity,
            inspectorToolbarOpacity: $store.inspectorToolbarOpacity,
            minInspectorWidth: 330,
            idealInspectorWidth: 356,
            maxInspectorWidth: 420,
            onBuildScanContextMenu: { buildAutoRefreshContextMenu() },
            onBuildColumnsContextMenu: { buildColumnsContextMenu() }
        ) {
            // Main pane: Native macOS Table with system scroll edge effect under Liquid Glass toolbar
            Table(
                store.visibleResults,
                selection: $store.selectedIP,
                sortOrder: $store.sortOrder,
                columnCustomization: $store.columnCustomization
            ) {
                TableColumn("", value: \.sortFavoriteKey) { row in
                    Button {
                        store.toggleFavorite(row.ip)
                    } label: {
                        Image(systemName: row.isFavorite ? "star.fill" : "star")
                            .font(.system(size: 12))
                            .foregroundStyle(row.isFavorite ? Color.yellow : Color.secondary.opacity(0.42))
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .buttonStyle(.plain)
                    .help(row.isFavorite ? "Remove from Favorites" : "Add to Favorites")
                }
                .width(24)

                TableColumn("Akamai Edge", value: \.ip) { row in
                    HStack(spacing: 7) {
                        Text(row.ip)
                            .font(.system(.body, design: .monospaced))
                            .fontWeight(.medium)
                            .foregroundStyle(store.isSlow(row) ? .secondary : .primary)

                        let activeBrowsers = store.activeBrowsers(for: row.ip)
                        if !activeBrowsers.isEmpty {
                            HStack(spacing: 3) {
                                ForEach(activeBrowsers) { b in
                                    Image(nsImage: b.icon)
                                        .resizable()
                                        .interpolation(.high)
                                        .frame(width: 14, height: 14)
                                        .help("\(b.name) is currently routed to \(row.ip)")
                                }
                            }
                        }

                        if row.isPinned {
                            rowBadge("Pinned", color: .orange)
                        } else if store.bestResult?.ip == row.ip {
                            rowBadge("Best", color: windAccentColor)
                        } else if row.isCurrent {
                            rowBadge("System", color: .blue)
                        }
                    }
                }
                .width(min: 165, ideal: 190)
                .customizationID("ip")
                .disabledCustomizationBehavior(.visibility)

                TableColumn("Location", value: \.location) { row in
                    Text(row.location.isEmpty ? "—" : row.location)
                        .foregroundStyle(row.location.isEmpty ? .tertiary : .secondary)
                }
                .width(min: 96, ideal: 120)
                .customizationID("location")

                TableColumn("Resolver", value: \.primaryResolverLabel) { row in
                    Text(row.primaryResolverLabel)
                        .foregroundStyle(.secondary)
                        .help(row.sources.joined(separator: ", "))
                }
                .width(min: 100, ideal: 122)
                .customizationID("resolver")

                TableColumn("Edge", value: \.sortEdgeKey) { row in
                    Group {
                        if store.retestingIP == row.ip {
                            ProgressView().controlSize(.mini)
                        } else if row.error != nil {
                            Text("—").foregroundStyle(.tertiary)
                        } else {
                            Text(String(format: "%.1f ms", row.edgePingMs))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 64, ideal: 76)
                .customizationID("edge")

                TableColumn("Origin TTFB", value: \.sortOriginKey) { row in
                    Group {
                        if let err = row.error {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .help(err)
                        } else {
                            let optimal = store.isOptimal(row)
                            let slow = store.isSlow(row)
                            Text(String(format: "%.1f ms", row.originTtfbMs))
                                .monospacedDigit()
                                .fontWeight(optimal ? .bold : (slow ? .regular : .semibold))
                                .foregroundStyle(optimal ? windAccentColor : (slow ? .secondary : .primary))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 84, ideal: 94)
                .customizationID("originTtfb")

                TableColumn("vs Tokyo", value: \.sortDeltaKey) { row in
                    Group {
                        if row.error != nil || (store.baseline?.ttfbMs ?? 0) <= 0 {
                            Text("—").foregroundStyle(.tertiary)
                        } else {
                            let delta = row.originTtfbMs - (store.baseline?.ttfbMs ?? 0)
                            Text(formatDelta(delta))
                                .monospacedDigit()
                                .foregroundStyle(delta >= 110 ? Color.orange : .secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 76, ideal: 88)
                .customizationID("vsTokyo")
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .contextMenu(forSelectionType: String.self) { selectedIDs in
                if let ip = selectedIDs.first {
                    let isFav = store.isFavorite(ip)
                    Button {
                        store.toggleFavorite(ip)
                    } label: {
                        Label(isFav ? "Remove from Favorites" : "Add to Favorites", systemImage: isFav ? "star.slash" : "star")
                    }

                    Toggle("Show Favorites First", isOn: $store.sortFavoritesFirst)

                    Divider()

                    if let browser = store.defaultBrowser {
                        Button {
                            store.userPickedIP = true
                            store.selectedIP = ip
                            store.requestLaunchBrowser(browser, ip: ip)
                        } label: {
                            Label("Launch in \(browser.name)", systemImage: "safari")
                        }
                    }

                    Button {
                        store.userPickedIP = true
                        store.selectedIP = ip
                        store.retestSelected()
                    } label: {
                        Label("Retest 5×", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.isScanning || store.retestingIP != nil)

                    Button {
                        store.selectedIP = ip
                        store.copyLaunchFlag()
                    } label: {
                        Label("Copy Launch Flag", systemImage: "doc.on.doc")
                    }

                    Divider()

                    let isPinned = store.pinnedIP == ip
                    Button(role: isPinned ? .destructive : nil) {
                        store.selectedIP = ip
                        store.togglePinSelected()
                    } label: {
                        Label(isPinned ? "Remove /etc/hosts Pin" : "Pin to /etc/hosts…", systemImage: isPinned ? "pin.slash" : "pin")
                    }
                    .disabled(store.isPinBusy)
                }
            }
            .overlay {
                if store.visibleResults.isEmpty {
                    if store.isScanning {
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.regular)
                            Text(store.scanPhaseMessage.isEmpty ? "Discovering Akamai PoPs…" : store.scanPhaseMessage)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ContentUnavailableView(
                            "No Akamai PoPs Scanned",
                            systemImage: "waveform.path.ecg",
                            description: Text("Click Scan to compare Akamai edge routes to AWS Japan.")
                        )
                    }
                }
            }
            .safeAreaBar(edge: .bottom) {
                bottomGlassBar
            }
        } inspector: {
            InspectorView(store: store)
        }
        .ignoresSafeArea(.container, edges: .top)
        .navigationTitle("SkyCurrent")
        .navigationSubtitle(store.subtitleText)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $store.filterMode) {
                    ForEach(FilterMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            if store.isCenterToolbarVisible {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        store.customIPError = nil
                        store.showCustomIPSheet = true
                    } label: {
                        Label("Test IP", systemImage: "plus")
                    }
                    .opacity(store.centerToolbarOpacity)
                    .help("Test a custom Akamai edge IP (⇧⌘I)")

                    Button {
                        if !store.isScanning {
                            store.startScan()
                        }
                    } label: {
                        if store.isScanning {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 16, height: 16)
                        } else {
                            Label("Scan PoPs", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                        }
                    }
                    .opacity(store.centerToolbarOpacity)
                    .help(scanButtonTooltip)
                }
            }

            // Built-in NSToolbar button well for the inspector (only present when inspector is open)
            if store.isInspectorToolbarVisible {
                ToolbarSpacer(.flexible)

                ToolbarItemGroup(placement: .primaryAction) {
                    inspectorToolbarButtons
                        .opacity(store.inspectorToolbarOpacity)
                }
            }

            ToolbarSpacer(.fixed)

            // Always the right-most standalone button so users never move the mouse to toggle the sidebar
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.isInspectorPresented.toggle()
                } label: {
                    Label(
                        store.isInspectorPresented ? "Hide Inspector" : "Show Inspector",
                        systemImage: "sidebar.trailing"
                    )
                }
                .help(store.isInspectorPresented ? "Hide Inspector (⌃⌘I)" : "Show Inspector (⌃⌘I)")
            }
        }
        .sheet(isPresented: $store.showCustomIPSheet) {
            customIPSheet
        }
        .alert(
            "Restart \(store.pendingRestartBrowser?.name ?? "Browser")?",
            isPresented: $store.showRestartAlert
        ) {
            Button("Restart \(store.pendingRestartBrowser?.name ?? "Browser")") {
                store.confirmRestartAndLaunch()
            }
            Button("Cancel", role: .cancel) {
                store.pendingRestartBrowser = nil
                store.pendingRestartIP = nil
            }
        } message: {
            Text("\(store.pendingRestartBrowser?.name ?? "This browser") is currently running. Chromium browsers only apply custom Akamai routing when launched fresh.\n\nQuit and relaunch with your default profile routed to \(store.pendingRestartIP ?? "")?")
        }
        .onChange(of: store.selectedIP) { _, newVal in
            if newVal != nil && !store.isScanning {
                store.userPickedIP = true
            }
        }
        .onAppear {
            store.openMainWindowHandler = { openWindow(id: "main") }
            store.openSettingsWindowHandler = { openSettings() }
        }
        .task {
            store.ensureInitialScanStarted()
        }
    }

    private var scanButtonTooltip: String {
        if let short = store.autoRefreshInterval.shortLabel {
            return "Scan Akamai PoPs (⌘R) · Auto-refresh every \(short) · Right-click to change"
        }
        return "Scan Akamai PoPs (⌘R) · Right-click for auto-refresh"
    }

    private func buildAutoRefreshContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let scanNow = NSMenuItem(
            title: store.isScanning ? "Scanning…" : "Scan Now",
            action: #selector(AutoRefreshMenuTarget.scanNow(_:)),
            keyEquivalent: ""
        )
        scanNow.target = AutoRefreshMenuTarget.shared
        scanNow.representedObject = store
        scanNow.isEnabled = !store.isScanning
        menu.addItem(scanNow)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: "Auto-Refresh PoPs"))

        for interval in AutoRefreshInterval.allCases {
            let item = NSMenuItem(
                title: interval.title,
                action: #selector(AutoRefreshMenuTarget.selectInterval(_:)),
                keyEquivalent: ""
            )
            item.target = AutoRefreshMenuTarget.shared
            item.tag = interval.rawValue
            item.representedObject = store
            item.state = (store.autoRefreshInterval == interval) ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func buildColumnsContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let columns: [(id: String, title: String, alwaysVisible: Bool)] = [
            ("ip", "Akamai Edge", true),
            ("location", "Location", false),
            ("resolver", "Resolver", false),
            ("edge", "Edge", false),
            ("originTtfb", "Origin TTFB", false),
            ("vsTokyo", "vs Tokyo", false),
        ]

        for col in columns {
            let item = NSMenuItem(
                title: col.title,
                action: #selector(ColumnMenuTarget.toggleColumn(_:)),
                keyEquivalent: ""
            )
            item.target = ColumnMenuTarget.shared
            item.representedObject = ColumnMenuPayload(store: store, columnID: col.id)
            let visible = col.alwaysVisible || store.columnCustomization[visibility: col.id] != .hidden
            item.state = visible ? .on : .off
            item.isEnabled = !col.alwaysVisible
            menu.addItem(item)
        }

        return menu
    }

    // MARK: - Inspector Built-in Toolbar Buttons

    @ViewBuilder
    private var inspectorToolbarButtons: some View {
        let sel = store.selectedResult
        let isLive = sel.map { store.isLiveActive && store.liveIP == $0.ip } ?? false
        let isPinned = sel.map { store.pinnedIP == $0.ip } ?? false

        Button {
            withAnimation(.snappy) {
                store.toggleLiveMonitor()
            }
        } label: {
            Label(
                isLive ? "Stop Live Monitor" : "Live Monitor",
                systemImage: "waveform.path.ecg"
            )
        }
        .tint(isLive ? windAccentColor : nil)
        .disabled(sel == nil)
        .help(isLive ? "Stop live monitoring (⌘L)" : "Stream warm pings every 1.5s (⌘L)")

        Button {
            store.retestSelected()
        } label: {
            if let sel, store.retestingIP == sel.ip {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 16, height: 16)
            } else {
                Label("Retest 5×", systemImage: "arrow.clockwise")
            }
        }
        .disabled(sel == nil || store.retestingIP != nil || store.isScanning)
        .help("Retest this PoP with 5 warm probes")

        Menu {
            Button {
                store.copyLaunchFlag()
            } label: {
                Label("Copy Launch Flag", systemImage: "doc.on.doc")
            }
            .disabled(sel == nil)

            Divider()

            Button(role: isPinned ? .destructive : nil) {
                store.togglePinSelected()
            } label: {
                Label(
                    isPinned ? "Remove /etc/hosts Pin" : "Pin to /etc/hosts…",
                    systemImage: isPinned ? "pin.slash" : "pin"
                )
            }
            .disabled(sel == nil || store.isPinBusy)

            if let sel, store.customIPs.contains(sel.ip) {
                Divider()
                Button(role: .destructive) {
                    store.removeCustomIP(sel.ip)
                } label: {
                    Label("Remove Custom IP", systemImage: "trash")
                }
            }
        } label: {
            Label("More Actions", systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .disabled(sel == nil)
        .help("Copy flag or pin to /etc/hosts")
    }

    // MARK: - Floating Liquid Glass Bottom Bar

    private var bottomGlassBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    if store.isScanning {
                        ProgressView(value: store.scanProgressFraction)
                            .progressViewStyle(.linear)
                            .frame(width: 68)
                    }

                    verdictText
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)

                Spacer(minLength: 8)

                if let alert = store.routeAlert {
                    let color: Color = alert.severity == .critical ? .red : .orange
                    Button {
                        store.userPickedIP = true
                        store.selectedIP = alert.ip
                        store.isInspectorPresented = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                            Text(alert.message)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(color)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(color.opacity(0.2)).interactive(), in: .capsule)
                }

                if let activeRoute = store.sortedActiveRoutes.first {
                    Button {
                        store.userPickedIP = true
                        store.selectedIP = activeRoute.ip
                        store.isInspectorPresented = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(nsImage: activeRoute.browser.icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 14, height: 14)
                            Text(activeRoute.ip)
                                .font(.system(.caption, design: .monospaced))
                            if store.sortedActiveRoutes.count > 1 {
                                Text("+\(store.sortedActiveRoutes.count - 1)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .help("\(activeRoute.browser.name) is currently routed to \(activeRoute.ip) — click to select")
                }

                if let pinned = store.pinnedIP {
                    HStack(spacing: 6) {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                        Text(pinned)
                            .font(.system(.caption, design: .monospaced))
                        Button("Unpin") {
                            store.unpinHosts()
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.semibold))
                        .underline()
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassEffect(.regular.tint(.orange.opacity(0.22)).interactive(), in: .capsule)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private var verdictText: some View {
        if store.statusIsError {
            Text(store.statusText).foregroundStyle(.red)
        } else if store.statusIsPositive {
            Text(store.statusText).foregroundStyle(windAccentColor)
        } else if store.isScanning && store.bestResult == nil {
            Text(store.scanPhaseMessage).foregroundStyle(.secondary)
        } else if let best = store.bestResult, let cur = store.currentResult, cur.error == nil {
            let gain = cur.originTtfbMs - best.originTtfbMs
            if best.ip != cur.ip && gain >= 8 {
                HStack(spacing: 4) {
                    Text(best.ip)
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                    Text("is")
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.0f ms faster", gain))
                        .fontWeight(.semibold)
                        .foregroundStyle(windAccentColor)
                    Text(String(format: "than System DNS (%.0f ms)", cur.originTtfbMs))
                        .foregroundStyle(.secondary)
                }
            } else {
                let over = (store.baseline?.ttfbMs ?? 0) > 0 ? cur.originTtfbMs - (store.baseline?.ttfbMs ?? 0) : 0
                HStack(spacing: 4) {
                    Text("System DNS")
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.0f ms", cur.originTtfbMs))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    Text("is already optimal")
                        .fontWeight(.semibold)
                        .foregroundStyle(windAccentColor)
                    if over > 0 {
                        Text(String(format: "(+%.0f ms over Tokyo)", over))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        } else {
            Text(store.statusText).foregroundStyle(.secondary)
        }
    }

    // MARK: - Custom IP Sheet

    private var customIPSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Test Custom Akamai Edge IP")
                .font(.headline)

            Text("Enter an IPv4 Akamai edge address to benchmark its warm RTT to AWS Japan.")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextField("23.214.22.228", text: $store.customIPInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit {
                    store.probeCustomIP()
                }

            if let err = store.customIPError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    store.showCustomIPSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    store.probeCustomIP()
                } label: {
                    if store.isProbingCustomIP {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Probe IP")
                    }
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(store.isProbingCustomIP || store.customIPInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    // MARK: - Helpers

    private func rowBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }

    private var windAccentColor: Color {
        colorScheme == .dark
            ? Color(red: 0.24, green: 0.89, blue: 0.54)
            : Color(red: 0.0, green: 0.45, blue: 0.28)
    }

    private func formatDelta(_ v: Double) -> String {
        let sign = v > 0 ? "+" : "−"
        return String(format: "%@%.1f ms", sign, abs(v))
    }
}

@MainActor
private final class AutoRefreshMenuTarget: NSObject {
    static let shared = AutoRefreshMenuTarget()

    @objc func scanNow(_ sender: NSMenuItem) {
        guard let store = sender.representedObject as? SkyCurrentStore, !store.isScanning else { return }
        store.startScan()
    }

    @objc func selectInterval(_ sender: NSMenuItem) {
        guard let store = sender.representedObject as? SkyCurrentStore,
              let interval = AutoRefreshInterval(rawValue: sender.tag) else { return }
        store.setAutoRefreshInterval(interval)
    }
}

private final class ColumnMenuPayload: NSObject {
    let store: SkyCurrentStore
    let columnID: String

    init(store: SkyCurrentStore, columnID: String) {
        self.store = store
        self.columnID = columnID
    }
}

@MainActor
private final class ColumnMenuTarget: NSObject {
    static let shared = ColumnMenuTarget()

    @objc func toggleColumn(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ColumnMenuPayload else { return }
        let current = payload.store.columnCustomization[visibility: payload.columnID]
        payload.store.columnCustomization[visibility: payload.columnID] = (current == .hidden) ? .visible : .hidden
    }
}

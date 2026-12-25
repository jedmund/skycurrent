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
                    FavoriteStarCell(isFavorite: row.isFavorite) {
                        store.toggleFavorite(row.ip)
                    }
                }
                .width(24)

                TableColumn("Akamai Edge", value: \.ip) { row in
                    EdgeAddressCell(
                        row: row,
                        isSlow: store.isSlow(row),
                        isBest: store.bestResult?.ip == row.ip,
                        activeBrowsers: store.activeBrowsers(for: row.ip),
                        windAccentColor: windAccentColor
                    )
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
                    EdgePingCell(row: row, isRetesting: store.retestingIP == row.ip)
                }
                .width(min: 64, ideal: 76)
                .customizationID("edge")

                TableColumn("Origin TTFB", value: \.sortOriginKey) { row in
                    OriginTTFBCell(
                        row: row,
                        isOptimal: store.isOptimal(row),
                        isSlow: store.isSlow(row),
                        windAccentColor: windAccentColor
                    )
                }
                .width(min: 84, ideal: 94)
                .customizationID("originTtfb")

                TableColumn("vs Tokyo", value: \.sortDeltaKey) { row in
                    DeltaCell(row: row, baselineMs: store.baseline?.ttfbMs ?? 0)
                }
                .width(min: 76, ideal: 88)
                .customizationID("vsTokyo")
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .contextMenu(
                forSelectionType: String.self,
                menu: { selectedIDs in
                    rowContextMenu(for: selectedIDs)
                },
                primaryAction: { selectedIDs in
                    guard let ip = selectedIDs.first else { return }
                    store.userPickedIP = true
                    store.selectedIP = ip
                    if !store.isInspectorPresented {
                        store.isInspectorPresented = true
                    }
                }
            )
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
                BottomStatusBar(store: store, windAccentColor: windAccentColor)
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
            CustomIPSheet(store: store)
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
            let name = store.pendingRestartBrowser?.name ?? "This browser"
            let targetIP = store.pendingRestartIP ?? ""
            Text(
                "\(name) is currently running. Chromium browsers only apply custom Akamai routing " +
                "when launched fresh.\n\nQuit and relaunch with your default profile routed to \(targetIP)?"
            )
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

    // MARK: - Helpers

    private var windAccentColor: Color {
        colorScheme == .dark
            ? Color(red: 0.24, green: 0.89, blue: 0.54)
            : Color(red: 0.0, green: 0.45, blue: 0.28)
    }
}

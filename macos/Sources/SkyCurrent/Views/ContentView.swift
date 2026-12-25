import SwiftUI

struct ContentView: View {
    @Bindable var store: SkyCurrentStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // Native macOS Table with system scroll edge effect under Liquid Glass toolbar
        Table(
            store.visibleResults,
            selection: tableSelection,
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
                store.selectNode(ip)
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
                        Text(store.scanPhaseMessage.isEmpty ? "Discovering Akamai nodes…" : store.scanPhaseMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ContentUnavailableView(
                        "No Akamai Nodes Scanned",
                        systemImage: "waveform.path.ecg",
                        description: Text("Click Scan to compare Akamai edge routes to AWS Japan.")
                    )
                }
            }
        }
        .safeAreaBar(edge: .bottom) {
            BottomStatusBar(store: store, windAccentColor: windAccentColor)
        }
        // Size the panes, not the window: a minimum width around the whole view makes the
        // inspector slide halfway open and then snap.
        .frame(minWidth: 464, minHeight: 468)
        .navigationTitle("SkyCurrent")
        .navigationSubtitle(store.subtitleText)
        .toolbar { mainToolbar }
        .inspector(isPresented: $store.isInspectorPresented) {
            InspectorView(store: store)
                .inspectorColumnWidth(min: 330, ideal: 356, max: 420)
                .toolbar { inspectorToolbar }
        }
        .background {
            HeaderContextMenu(
                onBuildColumnsContextMenu: { buildColumnsContextMenu() }
            )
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
        .onAppear {
            store.openMainWindowHandler = { openWindow(id: "main") }
            store.openSettingsWindowHandler = { openSettings() }
        }
        .task {
            store.ensureInitialScanStarted()
        }
    }

    // MARK: - Toolbar

    private var autoRefreshInterval: Binding<AutoRefreshInterval> {
        Binding(
            get: { store.autoRefreshInterval },
            set: { store.setAutoRefreshInterval($0) }
        )
    }

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                store.customIPError = nil
                store.showCustomIPSheet = true
            } label: {
                Label("Test IP", systemImage: "plus")
            }
            .help("Add a custom node IP")
        }

        ToolbarSpacer(.fixed)

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                store.startScan()
            } label: {
                Label("Scan Nodes", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
            }
            .disabled(store.isScanning)
            .help("Re-scan nodes")

            // A separate menu, because a menu with a primary action draws a bar before its chevron
            Menu {
                Picker("Auto-Refresh", selection: autoRefreshInterval) {
                    ForEach(AutoRefreshInterval.allCases) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Auto-Refresh", systemImage: "chevron.down")
            }
            .menuIndicator(.hidden)
            .help("Auto-refresh")
        }
    }

    @ToolbarContentBuilder
    private var inspectorToolbar: some ToolbarContent {
        // Always present, so the sidebar button stays at the edge while the inspector closes
        ToolbarSpacer(.flexible)

        if store.isInspectorPresented {
            ToolbarItemGroup(placement: .primaryAction) {
                inspectorToolbarButtons
            }

            ToolbarSpacer(.fixed)
        }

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
            .help(store.isInspectorPresented ? "Hide Inspector" : "Show Inspector")
        }
    }

    @ViewBuilder
    private var inspectorToolbarButtons: some View {
        let sel = store.selectedResult
        let isLive = sel.map { store.isLiveActive && store.liveIP == $0.ip } ?? false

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
        .help(isLive ? "Stop live monitoring" : "Enable live monitoring")

        Button {
            store.retestSelected()
        } label: {
            if let sel, store.retestingIP == sel.ip {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 16, height: 16)
            } else {
                Label("Re-test Node", systemImage: "arrow.clockwise")
            }
        }
        .disabled(sel == nil || store.retestingIP != nil || store.isScanning)
        .help("Re-test node")
    }

    // MARK: - Helpers

    private var windAccentColor: Color {
        colorScheme == .dark
            ? Color(red: 0.24, green: 0.89, blue: 0.54)
            : Color(red: 0.0, green: 0.45, blue: 0.28)
    }
}

extension ContentView {
    /// Marks a clicked row as the user's pick, so a scan doesn't move the selection.
    private var tableSelection: Binding<String?> {
        Binding(
            get: { store.selectedIP },
            set: { ip in
                if let ip {
                    store.selectNode(ip)
                } else {
                    store.selectedIP = nil
                }
            }
        )
    }
}

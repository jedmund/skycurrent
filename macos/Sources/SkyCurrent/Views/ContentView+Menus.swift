import AppKit
import SwiftUI

extension ContentView {
    @ViewBuilder
    func rowContextMenu(for selectedIDs: Set<String>) -> some View {
        if let ip = selectedIDs.first {
            let isFav = store.isFavorite(ip)
            Button {
                store.toggleFavorite(ip)
            } label: {
                Label(
                    isFav ? "Remove from Favorites" : "Add to Favorites",
                    systemImage: isFav ? "star.slash" : "star"
                )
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
                Label(
                    isPinned ? "Remove /etc/hosts Pin" : "Pin to /etc/hosts…",
                    systemImage: isPinned ? "pin.slash" : "pin"
                )
            }
            .disabled(store.isPinBusy)
        }
    }

    func buildAutoRefreshContextMenu() -> NSMenu {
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
        menu.addItem(NSMenuItem.sectionHeader(title: "Auto-Refresh Nodes"))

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

    func buildColumnsContextMenu() -> NSMenu {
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

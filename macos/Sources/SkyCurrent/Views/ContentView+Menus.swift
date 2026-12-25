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
                Label("Re-test Node", systemImage: "arrow.clockwise")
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

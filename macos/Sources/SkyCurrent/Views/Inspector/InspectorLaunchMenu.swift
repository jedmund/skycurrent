import SwiftUI

/// The menu beside the Launch button: other browsers, overrides, launch flag, and hosts pin.
struct InspectorLaunchMenu: View {
    @Bindable var store: SkyCurrentStore
    let ip: String

    var body: some View {
        Menu {
            browserItems
            overrideItems
            routeItems
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .help("Other browsers, launch flag, and hosts pin")
    }

    @ViewBuilder
    private var browserItems: some View {
        let others = store.alternateBrowsers
        ForEach(others) { other in
            let isRoutedHere = store.activeBrowserRoutes[other.id]?.ip == ip
            Button {
                store.requestLaunchBrowser(other, ip: ip)
            } label: {
                Label {
                    Text(isRoutedHere ? "\(other.name) (Routed here)" : "Open in \(other.name)")
                } icon: {
                    Image(nsImage: other.menuIcon)
                }
            }
            .disabled(isRoutedHere)
        }
        if !others.isEmpty {
            Divider()
        }
    }

    @ViewBuilder
    private var overrideItems: some View {
        let activeRoutes = store.sortedActiveRoutes
        ForEach(activeRoutes) { route in
            Button(role: .destructive) {
                store.requestClearBrowserOverride(route.browser)
            } label: {
                Label("Reset \(route.browser.name) Override", systemImage: "arrow.uturn.backward")
            }
        }
        if !activeRoutes.isEmpty {
            Divider()
        }
    }

    @ViewBuilder
    private var routeItems: some View {
        let isPinned = store.pinnedIP == ip

        Button {
            store.copyLaunchFlag()
        } label: {
            Label("Copy Launch Flag", systemImage: "doc.on.doc")
        }

        Button(role: isPinned ? .destructive : nil) {
            store.togglePinSelected()
        } label: {
            Label(
                isPinned ? "Remove /etc/hosts Pin" : "Pin to /etc/hosts…",
                systemImage: isPinned ? "pin.slash" : "pin"
            )
        }
        .disabled(store.isPinBusy)

        if store.customIPs.contains(ip) {
            Divider()
            Button(role: .destructive) {
                store.removeCustomIP(ip)
            } label: {
                Label("Remove Custom Node", systemImage: "trash")
            }
        }
    }
}

import SwiftUI

struct SettingsView: View {
    @Bindable var store: SkyCurrentStore

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettingsTab(store: store)
            }

            Tab("Browser", systemImage: "globe") {
                BrowserSettingsTab(store: store)
            }

            Tab("Edges", systemImage: "star") {
                EdgesSettingsTab(store: store)
            }
        }
        .frame(width: 480)
        .onAppear {
            store.refreshLaunchAtLoginState()
        }
    }
}

// MARK: - General Tab

private struct GeneralSettingsTab: View {
    @Bindable var store: SkyCurrentStore

    var body: some View {
        Form {
            Section {
                Picker("Show SkyCurrent in", selection: $store.displayMode) {
                    ForEach(AppDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)

                Picker("Auto-Refresh Nodes", selection: $store.autoRefreshInterval) {
                    ForEach(AutoRefreshInterval.allCases) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                .pickerStyle(.menu)

                Toggle("Launch at Login", isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { store.setLaunchAtLogin($0) }
                ))

                if store.launchAtLoginRequiresApproval {
                    HStack {
                        Text("Approve SkyCurrent in System Settings → Login Items.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Login Items") {
                            SystemIntegration.openLoginItemsSettings()
                        }
                        .controlSize(.small)
                    }
                }

                if let err = store.launchAtLoginError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } footer: {
                Text(displayModeFooter)
            }

            Section {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(versionLabel)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var versionLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private var displayModeFooter: String {
        switch store.displayMode {
        case .menuBarOnly:
            return "Runs quietly in the menu bar without a Dock icon. Open the full window anytime from the menu bar."
        case .dockAndMenuBar:
            return "Shows in both the Dock and the menu bar for quick node switching."
        case .dockOnly:
            return "Shows only in the Dock with no menu bar icon."
        }
    }
}

// MARK: - Browser Tab

private struct BrowserSettingsTab: View {
    @Bindable var store: SkyCurrentStore

    var body: some View {
        Form {
            Section {
                if store.browsers.isEmpty {
                    Text(
                        "No supported Chromium browsers detected " +
                        "(Vivaldi, Google Chrome, SRWare Iron, Microsoft Edge, Brave, or Chromium)."
                    )
                    .foregroundStyle(.secondary)
                } else {
                    Picker("Default Browser", selection: $store.defaultBrowserID) {
                        ForEach(store.browsers) { browser in
                            Label {
                                Text(browser.name)
                            } icon: {
                                Image(nsImage: browser.menuIcon)
                            }
                            .tag(browser.id)
                        }
                    }
                    .pickerStyle(.menu)
                }

                Toggle("Hide Chromium flag warning banner", isOn: $store.hideUnsupportedFlagBanner)
            } footer: {
                Text(
                    "Adds --test-type when launching a browser to hide Chromium's " +
                    "\"unsupported command-line flag\" banner. Best used with a dedicated Granblue browser."
                )
            }

            Section("Active Browser Routes") {
                if store.sortedActiveRoutes.isEmpty {
                    Text("No browsers are currently routed through SkyCurrent.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.sortedActiveRoutes) { route in
                        HStack(spacing: 10) {
                            Image(nsImage: route.browser.icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 18, height: 18)
                            Text(route.browser.name)
                            Spacer()
                            Text(route.ip)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Button("Reset") {
                                store.requestClearBrowserOverride(route.browser)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Relaunch \(route.browser.name) with normal DNS")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Edges Tab

private struct EdgesSettingsTab: View {
    @Bindable var store: SkyCurrentStore

    private var listHeight: CGFloat {
        let rowCount = max(1, store.favoriteIPs.count) + max(1, store.customIPs.count)
        return min(460, max(260, CGFloat(170 + rowCount * 36)))
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show Favorites First", isOn: $store.sortFavoritesFirst)
            }

            Section("Favorites") {
                if store.favoriteIPs.isEmpty {
                    Text("No favorite edge nodes. Click the star next to any node to keep it in the list.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.favoriteIPs, id: \.self) { ip in
                        HStack {
                            Image(systemName: "star.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                            Text(ip)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Button(role: .destructive) {
                                store.toggleFavorite(ip)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .help("Remove \(ip) from favorites")
                        }
                    }

                    HStack {
                        Spacer()
                        Button("Clear All Favorites", role: .destructive) {
                            store.clearFavorites()
                        }
                    }
                }
            }

            Section("Saved Custom IPs") {
                if store.customIPs.isEmpty {
                    Text("No saved custom IPs. Use + in the toolbar to test and save an Akamai edge IP.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.customIPs, id: \.self) { ip in
                        HStack {
                            Text(ip)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Button(role: .destructive) {
                                store.removeCustomIP(ip)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .help("Remove \(ip)")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: listHeight)
    }
}

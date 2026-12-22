import SwiftUI

struct SettingsView: View {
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

                Picker("Auto-Refresh PoPs", selection: $store.autoRefreshInterval) {
                    ForEach(AutoRefreshInterval.allCases) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                .pickerStyle(.menu)

                Toggle("Show Favorites First", isOn: $store.sortFavoritesFirst)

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
            } header: {
                Text("General")
            } footer: {
                Text(displayModeFooter)
            }

            Section {
                if store.browsers.isEmpty {
                    Text("No supported Chromium browsers detected (Vivaldi, Google Chrome, SRWare Iron, Microsoft Edge, Brave, or Chromium).")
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
            } header: {
                Text("Browser")
            } footer: {
                Text("Adds --test-type when launching a browser to hide Chromium's \"unsupported command-line flag\" banner. Best used with a dedicated Granblue browser.")
            }

            if !store.sortedActiveRoutes.isEmpty {
                Section("Active Browser Routes") {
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

            Section {
                if store.favoriteIPs.isEmpty {
                    Text("No favorite edge nodes. Click the star next to any PoP to keep it in the list.")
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
            } header: {
                Text("Favorites")
            }

            if !store.customIPs.isEmpty {
                Section("Saved Custom IPs") {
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
        .frame(width: 470)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            store.refreshLaunchAtLoginState()
        }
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
            return "Shows in both the Dock and the menu bar for quick PoP switching."
        case .dockOnly:
            return "Shows only in the Dock with no menu bar icon."
        }
    }
}

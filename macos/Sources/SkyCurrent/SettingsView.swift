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
            } header: {
                Text("Appearance")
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
            } header: {
                Text("Browser")
            } footer: {
                Text("Shown on the primary Launch button. Use the menu next to the Launch button to open a PoP in another browser without changing your default.")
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
        .frame(width: 460)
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
            return "Shows in both the Dock and the menu bar for quick PoP switching."
        case .dockOnly:
            return "Shows only in the Dock with no menu bar icon."
        }
    }
}

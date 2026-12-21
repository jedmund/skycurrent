import AppKit
import SwiftUI

@main
struct SkyCurrentApp: App {
    @State private var store = SkyCurrentStore()

    var body: some Scene {
        WindowGroup("SkyCurrent") {
            ContentView(store: store)
                .frame(minWidth: 820, minHeight: 520)
        }
        .defaultSize(width: 1060, height: 640)
        .commands {
            CommandGroup(after: .toolbar) {
                Button(store.isInspectorPresented ? "Hide Inspector" : "Show Inspector") {
                    store.isInspectorPresented.toggle()
                }
                .keyboardShortcut("i", modifiers: [.control, .command])
            }

            CommandMenu("Route") {
                Button("Scan Akamai PoPs") {
                    store.startScan()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store.isScanning)

                Button(store.isLiveActive ? "Stop Live Monitor" : "Start Live Monitor") {
                    store.toggleLiveMonitor()
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(store.selectedIP == nil)

                Divider()

                Button("Test Custom IP…") {
                    store.customIPError = nil
                    store.showCustomIPSheet = true
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button("Copy Launch Flag") {
                    store.copyLaunchFlag()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(store.selectedIP == nil)

                Divider()

                Button("Remove /etc/hosts Pin") {
                    store.unpinHosts()
                }
                .disabled(store.pinnedIP == nil || store.isPinBusy)
            }
        }

        Settings {
            SettingsView(store: store)
        }
    }
}

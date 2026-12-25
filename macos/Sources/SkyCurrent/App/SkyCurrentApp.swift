import AppKit
import SwiftUI

@MainActor
final class SkyCurrentAppDelegate: NSObject, NSApplicationDelegate {
    let store = SkyCurrentStore()
    private var menuBarController: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let mode = store.displayMode
        NSApp.setActivationPolicy(mode.activationPolicy)

        let controller = MenuBarController(store: store)
        menuBarController = controller
        store.onDisplayModeChanged = { [weak controller] in
            controller?.syncVisibility()
        }
        store.onMenuBarIconNeedsUpdate = { [weak controller] in
            controller?.updateStatusIcon()
        }

        if mode == .menuBarOnly {
            // In menu-bar-only mode, don't pop open the main window on cold start
            DispatchQueue.main.async {
                for window in NSApp.windows where window.identifier?.rawValue == "main" {
                    window.close()
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct SkyCurrentApp: App {
    @NSApplicationDelegateAdaptor(SkyCurrentAppDelegate.self) private var appDelegate

    private var store: SkyCurrentStore { appDelegate.store }

    var body: some Scene {
        Window("SkyCurrent", id: "main") {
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
                Button("Scan Akamai Nodes") {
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

                Toggle("Hide Similar Nodes", isOn: Binding(
                    get: { store.hideSimilarNodes },
                    set: { store.hideSimilarNodes = $0 }
                ))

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

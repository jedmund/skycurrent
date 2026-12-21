import AppKit
import SwiftUI

final class SkyCurrentAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let mode = AppDisplayMode.loadSaved()
        NSApp.setActivationPolicy(mode.activationPolicy)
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
    @State private var store = SkyCurrentStore()

    private var isMenuBarInserted: Binding<Bool> {
        Binding(
            get: { store.displayMode.showsMenuBar },
            set: { inserted in
                if !inserted && store.displayMode.showsMenuBar {
                    // Guard against the user dragging the icon off the menu bar in menu-bar-only mode
                    store.displayMode = .dockOnly
                }
            }
        )
    }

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

        MenuBarExtra(isInserted: isMenuBarInserted) {
            MenuBarView(store: store)
        } label: {
            Label("SkyCurrent", systemImage: "wind")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store)
        }
    }
}

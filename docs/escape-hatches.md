# AppKit escape hatches

The macOS app (`macos/`) is SwiftUI first. Every place we drop down to AppKit is
listed here so we can revisit it as SwiftUI adds native support. Add a row in the
same change that introduces an escape hatch, and remove it when dropped.

| Where | API used | Why SwiftUI isn't enough | Drop when |
|---|---|---|---|
| `macos/Sources/SkyCurrent/Views/RightClickMenus.swift` | `NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown)`, `NSMenu.popUpContextMenu`, `NSTableHeaderView`, `NSToolbarItem` | Right-clicking the Scan toolbar button needs an Auto-Refresh interval menu instead of `NSToolbar`'s generic customization menu, and right-clicking the table header row needs a clean checkmarked column list without `TableColumnCustomization`'s redundant `Hide "<Column>"` entry. | SwiftUI lets a `ToolbarItem` `Button` override toolbar right-click menus and lets `TableColumnCustomization` omit the redundant `Hide` action. |
| `macos/Sources/SkyCurrent/System/MenuBarController.swift` | `NSStatusBar`, `NSStatusItem`, `NSMenu`, `NSHostingView` | SwiftUI `MenuBarExtra(.window)` lacks native `NSMenu` Liquid Glass hover highlights and cascading submenus per node, and `MenuBarExtra(.menu)` cannot host a custom live status header view. | SwiftUI `MenuBarExtra` supports native menu hover states, cascading submenus, and custom header views together. |
| `macos/Sources/SkyCurrent/App/SkyCurrentApp.swift` & `Store/SkyCurrentStore.swift` | `NSApplicationDelegateAdaptor`, `NSApp.setActivationPolicy`, `NSApp.windows`, `NSAlert` | Switching live between **Menu bar only**, **Dock and menu bar**, and **Dock only** requires changing `NSApplication.ActivationPolicy` at runtime and suppressing cold-start window presentation in menu-bar-only mode. | SwiftUI provides a native scene/app modifier for runtime Dock visibility and menu-bar-only cold launch. |
| `macos/Sources/SkyCurrent/System/SystemIntegration.swift` | `NSWorkspace`, `NSRunningApplication`, `NSAppleScript`, `NSPasteboard`, `Process` | Discovering installed Chromium browsers and their app icons, inspecting active `--host-resolver-rules` flags on running browser processes, gracefully restarting browsers with their default profile, and prompting for admin privileges to update `/etc/hosts` + flush `mDNSResponder` have no SwiftUI equivalents. | Permanent system-integration layer (not a UI workaround). |

import AppKit
import SwiftUI

/// Right-click menus for the Scan button and the table header, which SwiftUI has no equivalent for.
struct RightClickMenus: NSViewRepresentable {
    let onBuildScanContextMenu: () -> NSMenu
    let onBuildColumnsContextMenu: () -> NSMenu

    func makeNSView(context: Context) -> RightClickMenusView {
        RightClickMenusView()
    }

    func updateNSView(_ view: RightClickMenusView, context: Context) {
        view.onBuildScanContextMenu = onBuildScanContextMenu
        view.onBuildColumnsContextMenu = onBuildColumnsContextMenu
    }
}

final class RightClickMenusView: NSView {
    var onBuildScanContextMenu: (() -> NSMenu)?
    var onBuildColumnsContextMenu: (() -> NSMenu)?
    private var rightClickMonitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor = rightClickMonitor {
            NSEvent.removeMonitor(monitor)
            rightClickMonitor = nil
        }
        guard window != nil else { return }
        rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            if let hitView = self.findScanToolbarButtonView(atWindowPoint: event.locationInWindow),
               let menu = self.onBuildScanContextMenu?() {
                NSMenu.popUpContextMenu(menu, with: event, for: hitView)
                return nil
            }
            if let headerView = self.findTableHeaderView(atWindowPoint: event.locationInWindow),
               let menu = self.onBuildColumnsContextMenu?() {
                NSMenu.popUpContextMenu(menu, with: event, for: headerView)
                return nil
            }
            return event
        }
    }

    private func findTableHeaderView(atWindowPoint pt: NSPoint) -> NSView? {
        guard let contentView = window?.contentView else { return nil }
        var current = contentView.hitTest(contentView.superview?.convert(pt, from: nil) ?? pt)
        while let v = current {
            if v is NSTableHeaderView {
                return v
            }
            current = v.superview
        }
        return nil
    }

    private func findScanToolbarButtonView(atWindowPoint pt: NSPoint) -> NSView? {
        guard let toolbar = window?.toolbar else { return nil }

        func matchesScan(_ view: NSView) -> Bool {
            if let tip = view.toolTip, tip.localizedCaseInsensitiveContains("Scan") {
                return true
            }
            if let title = view.accessibilityTitle(), title.localizedCaseInsensitiveContains("Scan") {
                return true
            }
            if let label = view.accessibilityLabel(), label.localizedCaseInsensitiveContains("Scan") {
                return true
            }
            return false
        }

        func searchView(_ v: NSView) -> NSView? {
            let localPt = v.convert(pt, from: nil)
            guard v.bounds.contains(localPt), !v.isHidden else { return nil }
            for sub in v.subviews.reversed() {
                if let found = searchView(sub) {
                    return found
                }
            }
            return matchesScan(v) ? v : nil
        }

        for item in toolbar.items {
            if let group = item as? NSToolbarItemGroup {
                for sub in group.subitems {
                    if let subView = sub.view, let hit = searchView(subView) {
                        return hit
                    }
                }
            }
            if let itemView = item.view {
                if let subHit = searchView(itemView) {
                    return subHit
                }
                let localPt = itemView.convert(pt, from: nil)
                if itemView.bounds.contains(localPt),
                   (item.label.localizedCaseInsensitiveContains("Scan")
                    || (item.toolTip?.localizedCaseInsensitiveContains("Scan") ?? false))
                {
                    return itemView
                }
            }
        }

        // Fallback: inspect titlebar/toolbar view directly under cursor via NSThemeFrame hitTest
        if let frameView = window?.contentView?.superview {
            var current: NSView? = frameView.hitTest(pt)
            for _ in 0..<6 {
                guard let v = current else { break }
                if matchesScan(v) {
                    return v
                }
                current = v.superview
            }
        }
        return nil
    }
}

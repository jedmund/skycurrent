import AppKit
import SwiftUI

/// Right-click menu for the table header, which SwiftUI has no equivalent for.
struct HeaderContextMenu: NSViewRepresentable {
    let onBuildColumnsContextMenu: () -> NSMenu

    func makeNSView(context: Context) -> HeaderContextMenuView {
        HeaderContextMenuView()
    }

    func updateNSView(_ view: HeaderContextMenuView, context: Context) {
        view.onBuildColumnsContextMenu = onBuildColumnsContextMenu
    }
}

final class HeaderContextMenuView: NSView {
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
}

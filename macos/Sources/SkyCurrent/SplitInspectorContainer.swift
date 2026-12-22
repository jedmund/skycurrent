import AppKit
import SwiftUI

/// Hosts a main SwiftUI pane alongside a true full-height AppKit `NSSplitViewItem` inspector.
///
/// Instead of letting `NSToolbar` step `[+ | Scan]` horizontally at discrete layout ticks during
/// the split animation, this quickly fades `[+ | Scan]` (and inspector actions) out before the
/// slide, animates the split pane smoothly while `[Sidebar]` stays anchored at the far right edge,
/// positions `.inspectorTrackingSeparator` at the destination, and fades the toolbar items back in.
struct SplitInspectorContainer<Main: View, Inspector: View>: NSViewControllerRepresentable {
    @Binding var isInspectorPresented: Bool
    @Binding var isCenterToolbarVisible: Bool
    @Binding var isInspectorToolbarVisible: Bool
    @Binding var centerToolbarOpacity: Double
    @Binding var inspectorToolbarOpacity: Double
    let minInspectorWidth: CGFloat
    let idealInspectorWidth: CGFloat
    let maxInspectorWidth: CGFloat
    let onBuildScanContextMenu: () -> NSMenu
    let onBuildColumnsContextMenu: () -> NSMenu
    @ViewBuilder let main: () -> Main
    @ViewBuilder let inspector: () -> Inspector

    func makeNSViewController(context: Context) -> SplitHostController<Main, Inspector> {
        SplitHostController(
            mainRoot: main(),
            inspectorRoot: inspector(),
            initiallyPresented: isInspectorPresented,
            minInspectorWidth: minInspectorWidth,
            idealInspectorWidth: idealInspectorWidth,
            maxInspectorWidth: maxInspectorWidth,
            onBuildScanContextMenu: onBuildScanContextMenu,
            onBuildColumnsContextMenu: onBuildColumnsContextMenu,
            onCollapseChanged: { collapsed in
                DispatchQueue.main.async {
                    if self.isInspectorPresented == collapsed {
                        self.isInspectorPresented = !collapsed
                    }
                    self.isCenterToolbarVisible = true
                    self.centerToolbarOpacity = 1.0
                    self.isInspectorToolbarVisible = !collapsed
                    self.inspectorToolbarOpacity = collapsed ? 0.0 : 1.0
                }
            },
            onSetToolbarState: { centerVisible, inspectorVisible, centerAlpha, inspectorAlpha, animated in
                DispatchQueue.main.async {
                    if animated {
                        withAnimation(.easeOut(duration: centerAlpha > 0 ? 0.06 : 0.03)) {
                            self.isCenterToolbarVisible = centerVisible
                            self.isInspectorToolbarVisible = inspectorVisible
                            self.centerToolbarOpacity = centerAlpha
                            self.inspectorToolbarOpacity = inspectorAlpha
                        }
                    } else {
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            self.isCenterToolbarVisible = centerVisible
                            self.isInspectorToolbarVisible = inspectorVisible
                            self.centerToolbarOpacity = centerAlpha
                            self.inspectorToolbarOpacity = inspectorAlpha
                        }
                    }
                }
            }
        )
    }

    func updateNSViewController(_ controller: SplitHostController<Main, Inspector>, context: Context) {
        controller.update(
            mainRoot: main(),
            inspectorRoot: inspector(),
            isPresented: isInspectorPresented
        )
    }
}

final class SplitHostController<Main: View, Inspector: View>: NSSplitViewController {
    private let mainHosting: NSHostingController<Main>
    private let inspectorHosting: NSHostingController<Inspector>
    private let mainItem: NSSplitViewItem
    private let inspectorItem: NSSplitViewItem
    private let idealInspectorWidth: CGFloat
    private let onBuildScanContextMenu: () -> NSMenu
    private let onBuildColumnsContextMenu: () -> NSMenu
    private let onCollapseChanged: (Bool) -> Void
    private let onSetToolbarState: (Bool, Bool, Double, Double, Bool) -> Void

    private var didInitialLayout = false
    private var lastAppliedPresented: Bool
    private var isAnimatingToggle = false
    private var pendingWorkItems: [DispatchWorkItem] = []
    private var rightClickMonitor: Any?

    init(
        mainRoot: Main,
        inspectorRoot: Inspector,
        initiallyPresented: Bool,
        minInspectorWidth: CGFloat,
        idealInspectorWidth: CGFloat,
        maxInspectorWidth: CGFloat,
        onBuildScanContextMenu: @escaping () -> NSMenu,
        onBuildColumnsContextMenu: @escaping () -> NSMenu,
        onCollapseChanged: @escaping (Bool) -> Void,
        onSetToolbarState: @escaping (Bool, Bool, Double, Double, Bool) -> Void
    ) {
        self.mainHosting = NSHostingController(rootView: mainRoot)
        self.inspectorHosting = NSHostingController(rootView: inspectorRoot)
        self.idealInspectorWidth = idealInspectorWidth
        self.onBuildScanContextMenu = onBuildScanContextMenu
        self.onBuildColumnsContextMenu = onBuildColumnsContextMenu
        self.onCollapseChanged = onCollapseChanged
        self.onSetToolbarState = onSetToolbarState
        self.lastAppliedPresented = initiallyPresented

        self.mainItem = NSSplitViewItem(viewController: mainHosting)
        self.mainItem.minimumThickness = 460
        self.mainItem.holdingPriority = .defaultLow
        self.mainItem.canCollapse = false

        self.inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorHosting)
        self.inspectorItem.allowsFullHeightLayout = true
        self.inspectorItem.canCollapse = true
        self.inspectorItem.canCollapseFromWindowResize = false
        self.inspectorItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        self.inspectorItem.minimumThickness = minInspectorWidth
        self.inspectorItem.maximumThickness = maxInspectorWidth
        self.inspectorItem.holdingPriority = .defaultHigh
        self.inspectorItem.isCollapsed = !initiallyPresented

        super.init(nibName: nil, bundle: nil)

        mainHosting.safeAreaRegions = .all
        inspectorHosting.safeAreaRegions = .all

        addSplitViewItem(mainItem)
        addSplitViewItem(inspectorItem)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if !didInitialLayout {
            didInitialLayout = true
            inspectorItem.isCollapsed = !lastAppliedPresented
            if lastAppliedPresented && splitView.bounds.width > idealInspectorWidth + 460 {
                splitView.setPosition(splitView.bounds.width - idealInspectorWidth, ofDividerAt: 0)
            }
        }
        if lastAppliedPresented {
            ensureInspectorTrackingSeparatorPositioned()
        } else {
            removeInspectorTrackingSeparator()
        }
        installRightClickMonitorIfNeeded()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if let monitor = rightClickMonitor {
            NSEvent.removeMonitor(monitor)
            rightClickMonitor = nil
        }
    }

    private func installRightClickMonitorIfNeeded() {
        guard rightClickMonitor == nil else { return }
        rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self,
                  let window = self.view.window,
                  event.window === window
            else {
                return event
            }
            if let hitView = self.findScanToolbarButtonView(atWindowPoint: event.locationInWindow) {
                let menu = self.onBuildScanContextMenu()
                NSMenu.popUpContextMenu(menu, with: event, for: hitView)
                return nil
            }
            if let headerView = self.findTableHeaderView(atWindowPoint: event.locationInWindow) {
                let menu = self.onBuildColumnsContextMenu()
                NSMenu.popUpContextMenu(menu, with: event, for: headerView)
                return nil
            }
            return event
        }
    }

    private func findTableHeaderView(atWindowPoint pt: NSPoint) -> NSView? {
        let localPt = mainHosting.view.convert(pt, from: nil)
        guard mainHosting.view.bounds.contains(localPt) else { return nil }
        var current: NSView? = mainHosting.view.hitTest(localPt)
        while let v = current {
            if v is NSTableHeaderView {
                return v
            }
            if v === mainHosting.view { break }
            current = v.superview
        }
        return nil
    }

    private func findScanToolbarButtonView(atWindowPoint pt: NSPoint) -> NSView? {
        guard let toolbar = view.window?.toolbar else { return nil }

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
        if let frameView = view.window?.contentView?.superview {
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

    private func cancelPendingWork() {
        for item in pendingWorkItems {
            item.cancel()
        }
        pendingWorkItems.removeAll()
    }

    private func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) {
        let item = DispatchWorkItem(block: block)
        pendingWorkItems.append(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func update(mainRoot: Main, inspectorRoot: Inspector, isPresented: Bool) {
        mainHosting.rootView = mainRoot
        inspectorHosting.rootView = inspectorRoot

        guard didInitialLayout else {
            lastAppliedPresented = isPresented
            return
        }

        if isPresented != lastAppliedPresented {
            lastAppliedPresented = isPresented
            cancelPendingWork()

            let shouldCollapse = !isPresented
            if inspectorItem.isCollapsed != shouldCollapse {
                isAnimatingToggle = true

                // Step 1: Immediately remove moving toolbar items & separator so the split slides on frame 0
                removeInspectorTrackingSeparator()
                onSetToolbarState(false, false, 0.0, 0.0, false)

                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    ctx.allowsImplicitAnimation = true
                    self.inspectorItem.animator().isCollapsed = shouldCollapse
                }, completionHandler: { [weak self] in
                    DispatchQueue.main.async {
                        guard let self, self.lastAppliedPresented == isPresented else { return }
                        self.isAnimatingToggle = false

                        if shouldCollapse {
                            self.removeInspectorTrackingSeparator()
                            self.onSetToolbarState(true, false, 0.0, 0.0, false)
                            self.schedule(after: 0.01) { [weak self] in
                                guard let self, !self.lastAppliedPresented else { return }
                                self.onSetToolbarState(true, false, 1.0, 0.0, true)
                            }
                        } else {
                            self.onSetToolbarState(true, true, 0.0, 0.0, false)
                            self.schedule(after: 0.01) { [weak self] in
                                guard let self, self.lastAppliedPresented else { return }
                                self.ensureInspectorTrackingSeparatorPositioned()
                                self.onSetToolbarState(true, true, 1.0, 1.0, true)
                            }
                        }
                    }
                })
            }
        }
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard didInitialLayout, !isAnimatingToggle else { return }
        let collapsed = inspectorItem.isCollapsed
        if collapsed == lastAppliedPresented {
            lastAppliedPresented = !collapsed
            if collapsed {
                removeInspectorTrackingSeparator()
            } else {
                ensureInspectorTrackingSeparatorPositioned()
            }
            onCollapseChanged(collapsed)
        }
    }

    private func removeInspectorTrackingSeparator() {
        guard let toolbar = view.window?.toolbar else { return }
        if let idx = toolbar.items.firstIndex(where: { $0.itemIdentifier == .inspectorTrackingSeparator }) {
            toolbar.removeItem(at: idx)
        }
    }

    private func ensureInspectorTrackingSeparatorPositioned() {
        guard let toolbar = view.window?.toolbar else { return }

        // Place .inspectorTrackingSeparator strictly after the center pane's [+ | Scan] group
        let anchorIdx = toolbar.items.lastIndex { item in
            item.label.localizedCaseInsensitiveContains("Scan")
                || (item.toolTip?.localizedCaseInsensitiveContains("Scan") ?? false)
                || item.label.localizedCaseInsensitiveContains("Test IP")
        }
        guard let anchorIdx else { return }

        let desiredIdx = anchorIdx + 1
        if let existingIdx = toolbar.items.firstIndex(where: { $0.itemIdentifier == .inspectorTrackingSeparator }) {
            if existingIdx != desiredIdx {
                toolbar.removeItem(at: existingIdx)
                let adjustedIdx = existingIdx < desiredIdx ? desiredIdx - 1 : desiredIdx
                toolbar.insertItem(withItemIdentifier: .inspectorTrackingSeparator, at: min(adjustedIdx, toolbar.items.count))
            }
        } else {
            toolbar.insertItem(withItemIdentifier: .inspectorTrackingSeparator, at: min(desiredIdx, toolbar.items.count))
        }

        for item in toolbar.items {
            if let tracking = item as? NSTrackingSeparatorToolbarItem {
                if tracking.splitView !== splitView {
                    tracking.splitView = splitView
                }
                tracking.dividerIndex = 0
            }
        }
    }
}

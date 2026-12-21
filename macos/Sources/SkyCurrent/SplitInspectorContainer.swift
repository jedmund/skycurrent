import AppKit
import SwiftUI

/// Hosts a main SwiftUI pane alongside a true full-height AppKit `NSSplitViewItem` inspector.
///
/// Coordinates `isInspectorToolbarVisible` with `NSAnimationContext` so the inspector's built-in
/// `NSToolbar` `ToolbarItemGroup` never appears while the column is narrower than its items
/// (preventing `NSToolbar`'s `>>` overflow chevron and titlebar reflow), while keeping the
/// main table pinned cleanly at `x = 0` during collapse/expand.
struct SplitInspectorContainer<Main: View, Inspector: View>: NSViewControllerRepresentable {
    @Binding var isInspectorPresented: Bool
    @Binding var isInspectorToolbarVisible: Bool
    let minInspectorWidth: CGFloat
    let idealInspectorWidth: CGFloat
    let maxInspectorWidth: CGFloat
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
            onCollapseChanged: { collapsed in
                DispatchQueue.main.async {
                    if self.isInspectorPresented == collapsed {
                        self.isInspectorPresented = !collapsed
                    }
                    self.isInspectorToolbarVisible = !collapsed
                }
            },
            onToolbarVisibilityChanged: { visible in
                DispatchQueue.main.async {
                    if self.isInspectorToolbarVisible != visible {
                        self.isInspectorToolbarVisible = visible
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
    private let onCollapseChanged: (Bool) -> Void
    private let onToolbarVisibilityChanged: (Bool) -> Void

    private var didInitialLayout = false
    private var lastAppliedPresented: Bool
    private var isAnimatingToggle = false

    init(
        mainRoot: Main,
        inspectorRoot: Inspector,
        initiallyPresented: Bool,
        minInspectorWidth: CGFloat,
        idealInspectorWidth: CGFloat,
        maxInspectorWidth: CGFloat,
        onCollapseChanged: @escaping (Bool) -> Void,
        onToolbarVisibilityChanged: @escaping (Bool) -> Void
    ) {
        self.mainHosting = NSHostingController(rootView: mainRoot)
        self.inspectorHosting = NSHostingController(rootView: inspectorRoot)
        self.idealInspectorWidth = idealInspectorWidth
        self.onCollapseChanged = onCollapseChanged
        self.onToolbarVisibilityChanged = onToolbarVisibilityChanged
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

        // Both panes respect the native macOS toolbar safe area so built-in NSToolbar items sit cleanly above scrolled content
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
            let shouldCollapse = !isPresented
            if inspectorItem.isCollapsed != shouldCollapse {
                isAnimatingToggle = true
                if shouldCollapse {
                    // Hide inspector toolbar items & remove tracking separator before collapsing
                    // so NSToolbar never overflows to >> or leaves empty trailing space
                    onToolbarVisibilityChanged(false)
                    removeInspectorTrackingSeparator()
                }

                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    ctx.allowsImplicitAnimation = true
                    inspectorItem.animator().isCollapsed = shouldCollapse
                }, completionHandler: { [weak self] in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.isAnimatingToggle = false
                        if !shouldCollapse && self.lastAppliedPresented {
                            self.onToolbarVisibilityChanged(true)
                            DispatchQueue.main.async {
                                self.ensureInspectorTrackingSeparatorPositioned()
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

        // Place .inspectorTrackingSeparator right after the center pane's [+ | Scan] group,
        // so [Live | Retest | …] and the right-most [Sidebar] toggle sit on the inspector side of divider 0.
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

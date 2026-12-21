import AppKit
import SwiftUI

/// Hosts a main SwiftUI pane alongside a true full-height AppKit `NSSplitViewItem` inspector.
///
/// Keeps `.inspectorTrackingSeparator` and the trailing flexible spacer active across the
/// full expand/collapse animation so `[+ | Scan]` glides smoothly in lockstep with the
/// split divider while `[Sidebar]` stays anchored at the far right edge, and reveals the
/// inspector's `[Live | Retest | …]` button well mid-slide once the pane is wide enough
/// to avoid `NSToolbar`'s `>>` overflow chevron.
struct SplitInspectorContainer<Main: View, Inspector: View>: NSViewControllerRepresentable {
    @Binding var isInspectorPresented: Bool
    @Binding var isInspectorTrackActive: Bool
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
                    self.isInspectorTrackActive = !collapsed
                    self.isInspectorToolbarVisible = !collapsed
                }
            },
            onTrackActiveChanged: { active in
                DispatchQueue.main.async {
                    if self.isInspectorTrackActive != active {
                        self.isInspectorTrackActive = active
                    }
                }
            },
            onToolbarVisibilityChanged: { visible in
                DispatchQueue.main.async {
                    if self.isInspectorToolbarVisible != visible {
                        withAnimation(.easeOut(duration: 0.14)) {
                            self.isInspectorToolbarVisible = visible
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
    private let onCollapseChanged: (Bool) -> Void
    private let onTrackActiveChanged: (Bool) -> Void
    private let onToolbarVisibilityChanged: (Bool) -> Void

    private var didInitialLayout = false
    private var lastAppliedPresented: Bool
    private var isAnimatingToggle = false
    private var revealWorkItem: DispatchWorkItem?

    init(
        mainRoot: Main,
        inspectorRoot: Inspector,
        initiallyPresented: Bool,
        minInspectorWidth: CGFloat,
        idealInspectorWidth: CGFloat,
        maxInspectorWidth: CGFloat,
        onCollapseChanged: @escaping (Bool) -> Void,
        onTrackActiveChanged: @escaping (Bool) -> Void,
        onToolbarVisibilityChanged: @escaping (Bool) -> Void
    ) {
        self.mainHosting = NSHostingController(rootView: mainRoot)
        self.inspectorHosting = NSHostingController(rootView: inspectorRoot)
        self.idealInspectorWidth = idealInspectorWidth
        self.onCollapseChanged = onCollapseChanged
        self.onTrackActiveChanged = onTrackActiveChanged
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
            revealWorkItem?.cancel()
            revealWorkItem = nil

            let shouldCollapse = !isPresented
            if inspectorItem.isCollapsed != shouldCollapse {
                isAnimatingToggle = true
                let duration: TimeInterval = 0.24

                if shouldCollapse {
                    // Hide inspector actions immediately, but keep .inspectorTrackingSeparator
                    // + flexible spacer alive during collapse so [+ | Scan] glides smoothly right
                    onToolbarVisibilityChanged(false)
                    ensureInspectorTrackingSeparatorPositioned()
                } else {
                    // Engage tracking separator + flexible spacer BEFORE the expand animation starts
                    // so [+ | Scan] glides smoothly leftward with the split divider from frame 0
                    onTrackActiveChanged(true)
                    ensureInspectorTrackingSeparatorPositioned()

                    // Reveal [Live | Retest | …] midway through the slide once the pane is >190pt wide
                    // so NSToolbar never overflows to >> and the icons arrive smoothly with the pane
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, self.lastAppliedPresented else { return }
                        self.onToolbarVisibilityChanged(true)
                        DispatchQueue.main.async {
                            self.ensureInspectorTrackingSeparatorPositioned()
                        }
                    }
                    revealWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + duration * 0.55, execute: work)
                }

                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = duration
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    ctx.allowsImplicitAnimation = true
                    inspectorItem.animator().isCollapsed = shouldCollapse
                }, completionHandler: { [weak self] in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.isAnimatingToggle = false
                        if shouldCollapse && !self.lastAppliedPresented {
                            // Now that divider 0 is flush at the trailing edge, clean up separator & spacer
                            self.removeInspectorTrackingSeparator()
                            self.onTrackActiveChanged(false)
                        } else if !shouldCollapse && self.lastAppliedPresented {
                            self.onToolbarVisibilityChanged(true)
                            self.ensureInspectorTrackingSeparatorPositioned()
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

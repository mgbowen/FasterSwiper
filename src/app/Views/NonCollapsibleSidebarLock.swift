import AppKit
import SwiftUI

/// Locks the enclosing `NavigationSplitView`'s AppKit sidebar item to a fixed
/// width and prevents collapsing while preserving the native floating sidebar
/// appearance.
///
/// SwiftUI's `SplitViewCoordinator.updateSidebarItem` re-enables `canCollapse`
/// and resets thickness properties during runloop flushes even when
/// `columnVisibility` is `.constant(.all)`, so this observes the underlying
/// `NSSplitViewItem` and re-applies the lock whenever SwiftUI attempts to reset it.
@MainActor
struct NonCollapsibleSidebarLock: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> NSView {
        NonCollapsibleSidebarLockView(lockedWidth: width)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let lockView = nsView as? NonCollapsibleSidebarLockView else { return }
        lockView.lockedWidth = width
        lockView.attachIfNeeded()
    }
}

@MainActor
private final class NonCollapsibleSidebarLockView: NSView {
    var lockedWidth: CGFloat
    private weak var observedSplitViewController: NSSplitViewController?
    private weak var observedSidebarItem: NSSplitViewItem?
    private var observations: [NSKeyValueObservation] = []
    private var isEnforcingLock = false
    private var isPositionSyncScheduled = false

    init(lockedWidth: CGFloat) {
        self.lockedWidth = lockedWidth
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        attachIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            observations.removeAll()
            observedSidebarItem = nil
            observedSplitViewController = nil
            isPositionSyncScheduled = false
            return
        }
        attachIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.attachIfNeeded()
        }
    }

    func attachIfNeeded() {
        guard let (controller, sidebarItem) = findSidebar() else { return }
        observedSplitViewController = controller
        if observedSidebarItem !== sidebarItem {
            observations.removeAll()
            observedSidebarItem = sidebarItem
            installObservers(on: sidebarItem)
        }
        enforceLock(on: sidebarItem)
    }

    private func findSidebar() -> (NSSplitViewController, NSSplitViewItem)? {
        var currentView: NSView? = self
        while let candidate = currentView {
            if let splitView = candidate as? NSSplitView,
               let controller = splitView.delegate as? NSSplitViewController,
               let sidebarItem = controller.splitViewItems.first(where: { $0.behavior == .sidebar })
            {
                return (controller, sidebarItem)
            }
            currentView = candidate.superview
        }

        var responder: NSResponder? = self
        while let candidate = responder {
            if let controller = candidate as? NSSplitViewController,
               let sidebarItem = controller.splitViewItems.first(where: { $0.behavior == .sidebar })
            {
                return (controller, sidebarItem)
            }
            responder = candidate.nextResponder
        }

        return nil
    }

    private func installObservers(on item: NSSplitViewItem) {
        observations = [
            observe(item, \.canCollapse),
            observe(item, \.canCollapseFromWindowResize),
            observe(item, \.minimumThickness),
            observe(item, \.maximumThickness),
            observe(item, \.automaticMaximumThickness),
            observe(item, \.isCollapsed),
        ]
    }

    private func observe<Value>(
        _ item: NSSplitViewItem,
        _ keyPath: KeyPath<NSSplitViewItem, Value>
    ) -> NSKeyValueObservation {
        item.observe(keyPath, options: [.new]) { [weak self] item, _ in
            MainActor.assumeIsolated {
                self?.enforceLock(on: item)
            }
        }
    }

    private func enforceLock(on item: NSSplitViewItem) {
        guard !isEnforcingLock else { return }
        isEnforcingLock = true
        defer { isEnforcingLock = false }

        if item.isCollapsed {
            item.isCollapsed = false
        }
        if item.canCollapse {
            item.canCollapse = false
        }
        if item.canCollapseFromWindowResize {
            item.canCollapseFromWindowResize = false
        }

        if item.minimumThickness != lockedWidth {
            item.minimumThickness = lockedWidth
        }
        if item.maximumThickness != lockedWidth {
            item.maximumThickness = lockedWidth
        }
        if item.automaticMaximumThickness != lockedWidth {
            item.automaticMaximumThickness = lockedWidth
        }
        schedulePositionSync()
    }

    private func schedulePositionSync() {
        guard !isPositionSyncScheduled else { return }
        isPositionSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.isPositionSyncScheduled = false }
            guard self.window != nil,
                  let controller = self.observedSplitViewController,
                  let item = self.observedSidebarItem,
                  controller.splitViewItems.count > 1,
                  controller.splitViewItems.first === item,
                  controller.splitView.bounds.width > 0,
                  abs(item.viewController.view.frame.width - self.lockedWidth) > 0.5
            else { return }
            controller.splitView.setPosition(self.lockedWidth, ofDividerAt: 0)
        }
    }
}

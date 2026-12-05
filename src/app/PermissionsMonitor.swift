import ApplicationServices
import Foundation

public enum AccessibilityPermissionStatus: Equatable, Sendable {
    case granted
    case perAppOnly
    case denied
}

@MainActor
public final class PermissionsMonitor {
    public typealias StatusCheck = @MainActor () -> AccessibilityPermissionStatus
    public typealias StatusChangeCallback = @MainActor (AccessibilityPermissionStatus) -> Void

    nonisolated public static let accessibilityNotificationName = Notification.Name(
        "com.apple.accessibility.api"
    )
    nonisolated public static let defaultSettleDelay: Duration = .milliseconds(150)

    private let notificationCenter: NotificationCenter
    private let settleDelay: Duration
    private let checkPermissions: StatusCheck
    public var onStatusChange: StatusChangeCallback?

    nonisolated(unsafe) private var observer: (any NSObjectProtocol)?
    nonisolated(unsafe) private var debounceTask: Task<Void, Never>?
    private var needsRefreshOnStart = false

    public private(set) var currentStatus: AccessibilityPermissionStatus

    public init(
        notificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        settleDelay: Duration = PermissionsMonitor.defaultSettleDelay,
        checkPermissions: @escaping StatusCheck = PermissionsMonitor.checkAccessibilityPermissions,
        onStatusChange: StatusChangeCallback? = nil
    ) {
        self.notificationCenter = notificationCenter
        self.settleDelay = settleDelay
        self.checkPermissions = checkPermissions
        self.onStatusChange = onStatusChange
        self.currentStatus = checkPermissions()
    }

    public var isMonitoring: Bool {
        observer != nil
    }

    public func start() {
        guard observer == nil else { return }

        if needsRefreshOnStart {
            currentStatus = checkPermissions()
            needsRefreshOnStart = false
        }
        observer = notificationCenter.addObserver(
            forName: Self.accessibilityNotificationName,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.scheduleEvaluation()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.scheduleEvaluation()
                }
            }
        }
    }

    public func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        needsRefreshOnStart = true

        if let observer {
            notificationCenter.removeObserver(observer)
            self.observer = nil
        }
    }

    deinit {
        debounceTask?.cancel()
        if let observer {
            notificationCenter.removeObserver(observer)
        }
    }

    @discardableResult
    public func refreshCurrentStatus() -> AccessibilityPermissionStatus {
        let status = checkPermissions()
        currentStatus = status
        return status
    }

    public func updateCurrentStatus(_ status: AccessibilityPermissionStatus) {
        currentStatus = status
    }

    public static func checkAccessibilityPermissions() -> AccessibilityPermissionStatus {
        let options =
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): false]
            as CFDictionary
        return AXIsProcessTrustedWithOptions(options) ? .granted : .denied
    }

    private func scheduleEvaluation() {
        guard isMonitoring else { return }

        debounceTask?.cancel()
        let delay = settleDelay
        debounceTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled, let self, self.isMonitoring else { return }
            self.debounceTask = nil
            self.evaluateStatus()
        }
    }

    private func evaluateStatus() {
        let newStatus = checkPermissions()
        guard newStatus != currentStatus else { return }
        currentStatus = newStatus
        onStatusChange?(newStatus)
    }
}

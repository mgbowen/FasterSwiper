import FasterSwiper_Daemon
import Foundation
import notify
import os

@MainActor
public final class PermissionsMonitor {
    public typealias StatusCheck = @MainActor () -> SapoPermissionStatus
    public typealias StatusChangeCallback = @MainActor (SapoPermissionStatus) -> Void
    public typealias DarwinNotificationCancellation = @Sendable () -> Void
    public typealias DarwinNotificationObserverRegistrar = (
        _ name: String,
        _ handler: @escaping @Sendable () -> Void
    ) -> DarwinNotificationCancellation?

    /// Distributed notification posted when global `kTCCServiceAccessibility` authorization changes.
    nonisolated public static let sapoNotificationName = Notification.Name(
        "com.apple.accessibility.api"
    )
    /// Darwin notification posted when per-app `kTCCServiceAccessibilityPerTarget` authorization
    /// changes on macOS 27.3+. Observed alongside `sapoNotificationName` because per-app
    /// grants and revocations do not post `com.apple.accessibility.api`.
    nonisolated public static let perTargetSapoDarwinNotificationName =
        "com.apple.TCC.kTCCServiceAccessibilityPerTarget.authorization.changed"
    nonisolated public static let defaultSettleDelay: Duration = .milliseconds(150)

    private let notificationCenter: NotificationCenter
    private let registerDarwinObserver: DarwinNotificationObserverRegistrar
    private let settleDelay: Duration
    private let checkPermissions: StatusCheck
    public var onStatusChange: StatusChangeCallback?

    nonisolated(unsafe) private var observer: (any NSObjectProtocol)?
    nonisolated(unsafe) private var cancelDarwinObserver: DarwinNotificationCancellation?
    nonisolated(unsafe) private var debounceTask: Task<Void, Never>?
    private var needsRefreshOnStart = false

    public private(set) var currentStatus: SapoPermissionStatus

    public init(
        notificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        registerDarwinObserver: DarwinNotificationObserverRegistrar? = nil,
        settleDelay: Duration = PermissionsMonitor.defaultSettleDelay,
        checkPermissions: @escaping StatusCheck = {
            SapoPermissions.currentStatus(prompt: false)
        },
        onStatusChange: StatusChangeCallback? = nil
    ) {
        self.notificationCenter = notificationCenter
        self.registerDarwinObserver =
            registerDarwinObserver ?? PermissionsMonitor.registerDarwinNotificationObserver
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
            forName: Self.sapoNotificationName,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Self.enqueueEvaluation(on: self)
        }
        cancelDarwinObserver = registerDarwinObserver(
            Self.perTargetSapoDarwinNotificationName
        ) { [weak self] in
            Self.enqueueEvaluation(on: self)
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

        if let cancelDarwinObserver {
            cancelDarwinObserver()
            self.cancelDarwinObserver = nil
        }
    }

    deinit {
        debounceTask?.cancel()
        if let observer {
            notificationCenter.removeObserver(observer)
        }
        cancelDarwinObserver?()
    }

    @discardableResult
    public func refreshCurrentStatus() -> SapoPermissionStatus {
        let status = checkPermissions()
        currentStatus = status
        return status
    }

    public func updateCurrentStatus(_ status: SapoPermissionStatus) {
        currentStatus = status
    }

    nonisolated internal static func registerDarwinNotificationObserver(
        named name: String,
        handler: @escaping @Sendable () -> Void
    ) -> DarwinNotificationCancellation? {
        var token: Int32 = NOTIFY_TOKEN_INVALID
        let status = notify_register_dispatch(
            name,
            &token,
            DispatchQueue.main
        ) { _ in
            handler()
        }
        guard status == NOTIFY_STATUS_OK, token != NOTIFY_TOKEN_INVALID else {
            return nil
        }
        let registeredToken = token
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return {
            let shouldCancel = cancelled.withLock { alreadyCancelled -> Bool in
                guard !alreadyCancelled else { return false }
                alreadyCancelled = true
                return true
            }
            if shouldCancel {
                notify_cancel(registeredToken)
            }
        }
    }

    nonisolated private static func enqueueEvaluation(on monitor: PermissionsMonitor?) {
        guard let monitor else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                monitor.scheduleEvaluation()
            }
        } else {
            Task { @MainActor [weak monitor] in
                monitor?.scheduleEvaluation()
            }
        }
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

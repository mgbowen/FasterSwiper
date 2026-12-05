import FasterSwiper_Daemon
import Foundation
import XCTest
import notify
@testable import FasterSwiper_Core

@MainActor
final class PermissionsMonitorTests: XCTestCase {
    private func waitUntil(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(10),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: pollInterval)
        }
        return condition()
    }

    func testInitialStatusAndStartStopState() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var status: SapoPermissionStatus = .denied
        var received: [SapoPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
            settleDelay: .zero,
            checkPermissions: { status },
            onStatusChange: { received.append($0) }
        )

        XCTAssertEqual(monitor.currentStatus, .denied)
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertTrue(darwin.registeredNames.isEmpty)

        monitor.start()
        XCTAssertTrue(monitor.isMonitoring)
        XCTAssertEqual(
            darwin.registeredNames,
            [PermissionsMonitor.perTargetSapoDarwinNotificationName]
        )
        XCTAssertEqual(darwin.activeObserverCount, 1)

        // Starting twice should be idempotent.
        monitor.start()
        XCTAssertTrue(monitor.isMonitoring)
        XCTAssertEqual(darwin.registeredNames.count, 1)
        XCTAssertEqual(darwin.activeObserverCount, 1)

        status = .granted
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let delivered = await waitUntil { received.count == 1 }
        XCTAssertTrue(delivered)
        XCTAssertEqual(received, [.granted])
        XCTAssertEqual(monitor.currentStatus, .granted)

        monitor.stop()
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertEqual(darwin.activeObserverCount, 0)
        XCTAssertEqual(darwin.cancelCount, 1)
    }

    func testDeniedToGrantedAndGrantedToDeniedTransitions() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var status: SapoPermissionStatus = .denied
        var received: [SapoPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
            settleDelay: .zero,
            checkPermissions: { status },
            onStatusChange: { received.append($0) }
        )
        monitor.start()
        defer { monitor.stop() }

        status = .granted
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        let grantedDelivered = await waitUntil { received == [.granted] }
        XCTAssertTrue(grantedDelivered)
        XCTAssertEqual(monitor.currentStatus, .granted)

        status = .denied
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        let deniedDelivered = await waitUntil { received == [.granted, .denied] }
        XCTAssertTrue(deniedDelivered)
        XCTAssertEqual(monitor.currentStatus, .denied)
    }

    func testPerAppOnlyTransitionsViaPerTargetDarwinNotification() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var status: SapoPermissionStatus = .denied
        var received: [SapoPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
            settleDelay: .zero,
            checkPermissions: { status },
            onStatusChange: { received.append($0) }
        )
        monitor.start()
        defer { monitor.stop() }

        status = .perAppOnly
        darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)
        let toPerApp = await waitUntil { received == [.perAppOnly] }
        XCTAssertTrue(toPerApp)
        XCTAssertEqual(monitor.currentStatus, .perAppOnly)

        status = .denied
        darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)
        let backToDenied = await waitUntil { received == [.perAppOnly, .denied] }
        XCTAssertTrue(backToDenied)
        XCTAssertEqual(monitor.currentStatus, .denied)

        status = .perAppOnly
        darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)
        let toPerAppAgain = await waitUntil {
            received == [.perAppOnly, .denied, .perAppOnly]
        }
        XCTAssertTrue(toPerAppAgain)

        status = .granted
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        let toGranted = await waitUntil {
            received == [.perAppOnly, .denied, .perAppOnly, .granted]
        }
        XCTAssertTrue(toGranted)
        XCTAssertEqual(monitor.currentStatus, .granted)

        status = .perAppOnly
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        let backToPerApp = await waitUntil {
            received == [.perAppOnly, .denied, .perAppOnly, .granted, .perAppOnly]
        }
        XCTAssertTrue(backToPerApp)
        XCTAssertEqual(monitor.currentStatus, .perAppOnly)
    }

    func testRapidNotificationBurstCoalescesAcrossDistributedAndDarwinObservers() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var status: SapoPermissionStatus = .denied
        var checkCount = 0
        var received: [SapoPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
            settleDelay: .milliseconds(250),
            checkPermissions: {
                checkCount += 1
                return status
            },
            onStatusChange: { received.append($0) }
        )
        monitor.start()
        defer { monitor.stop() }

        // Reset counter after init baseline check.
        checkCount = 0
        status = .granted

        for index in 0..<6 {
            if index.isMultiple(of: 2) {
                center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
            } else {
                darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)
            }
            try? await Task.sleep(for: .milliseconds(5))
        }

        let delivered = await waitUntil { received.count == 1 }
        XCTAssertTrue(delivered)
        // Allow extra time to verify no duplicate debounced checks fire.
        try? await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(checkCount, 1)
        XCTAssertEqual(received, [.granted])
    }

    func testSynchronousBurstCoalescesWithZeroSettleDelay() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var status: SapoPermissionStatus = .denied
        var checkCount = 0
        var received: [SapoPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
            settleDelay: .zero,
            checkPermissions: {
                checkCount += 1
                return status
            },
            onStatusChange: { received.append($0) }
        )
        monitor.start()
        defer { monitor.stop() }

        checkCount = 0
        status = .perAppOnly

        for _ in 0..<3 {
            center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
            darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)
        }

        let delivered = await waitUntil { received.count == 1 }
        XCTAssertTrue(delivered)
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(checkCount, 1)
        XCTAssertEqual(received, [.perAppOnly])
    }

    func testUnchangedStatusDoesNotFireCallback() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var checkCount = 0
        var received: [SapoPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
            settleDelay: .zero,
            checkPermissions: {
                checkCount += 1
                return .granted
            },
            onStatusChange: { received.append($0) }
        )
        monitor.start()
        defer { monitor.stop() }

        checkCount = 0
        darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)

        let checked = await waitUntil { checkCount == 1 }
        XCTAssertTrue(checked)
        XCTAssertTrue(received.isEmpty)
        XCTAssertEqual(monitor.currentStatus, .granted)
    }

    func testStopCancelsPendingDebounceAndUnregistersBothObservers() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var status: SapoPermissionStatus = .denied
        var checkCount = 0
        var received: [SapoPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
            settleDelay: .milliseconds(80),
            checkPermissions: {
                checkCount += 1
                return status
            },
            onStatusChange: { received.append($0) }
        )
        monitor.start()

        checkCount = 0
        status = .perAppOnly
        darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)
        // Stop before the settle debounce completes.
        monitor.stop()

        XCTAssertEqual(darwin.activeObserverCount, 0)
        XCTAssertEqual(darwin.cancelCount, 1)

        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(checkCount, 0)
        XCTAssertTrue(received.isEmpty)
        XCTAssertEqual(monitor.currentStatus, .denied)
        XCTAssertFalse(monitor.isMonitoring)

        // Post again after stop to confirm both observers were unregistered.
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(checkCount, 0)
        XCTAssertTrue(received.isEmpty)
        XCTAssertEqual(darwin.cancelCount, 1)
    }

    func testDeinitCancelsPendingDebounceAndDarwinObserverWithoutRetainCycle() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var status: SapoPermissionStatus = .denied
        var checkCount = 0
        var received: [SapoPermissionStatus] = []
        weak var weakMonitor: PermissionsMonitor?

        do {
            let monitor = PermissionsMonitor(
                notificationCenter: center,
                registerDarwinObserver: darwin.register,
                settleDelay: .milliseconds(80),
                checkPermissions: {
                    checkCount += 1
                    return status
                },
                onStatusChange: { received.append($0) }
            )
            weakMonitor = monitor
            monitor.start()
            XCTAssertEqual(darwin.activeObserverCount, 1)
            checkCount = 0
            status = .perAppOnly
            darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)
        }

        XCTAssertNil(weakMonitor, "PermissionsMonitor should deallocate without retain cycles")
        XCTAssertEqual(darwin.activeObserverCount, 0)
        XCTAssertEqual(darwin.cancelCount, 1)

        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(checkCount, 0)
        XCTAssertTrue(received.isEmpty)

        // Subsequent posts after deinit must not crash or trigger checks.
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(checkCount, 0)
        XCTAssertTrue(received.isEmpty)
    }

    func testBackgroundThreadNotificationsDeliverOnMainActor() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var status: SapoPermissionStatus = .denied
        var received: [SapoPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
            settleDelay: .zero,
            checkPermissions: { status },
            onStatusChange: { newStatus in
                XCTAssertTrue(Thread.isMainThread)
                received.append(newStatus)
            }
        )
        monitor.start()
        defer { monitor.stop() }

        status = .perAppOnly
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                darwin.post(
                    name: PermissionsMonitor.perTargetSapoDarwinNotificationName
                )
                continuation.resume()
            }
        }

        let perAppDelivered = await waitUntil { received == [.perAppOnly] }
        XCTAssertTrue(perAppDelivered)

        status = .granted
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                center.post(
                    name: PermissionsMonitor.sapoNotificationName,
                    object: nil
                )
                continuation.resume()
            }
        }

        let grantedDelivered = await waitUntil { received == [.perAppOnly, .granted] }
        XCTAssertTrue(grantedDelivered)
    }

    func testInitialStartChecksOnceAndRestartAfterStopRefreshes() {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        var status: SapoPermissionStatus = .denied
        var checkCount = 0
        var received: [SapoPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
            settleDelay: .zero,
            checkPermissions: {
                checkCount += 1
                return status
            },
            onStatusChange: { received.append($0) }
        )
        defer { monitor.stop() }

        XCTAssertEqual(checkCount, 1)
        XCTAssertEqual(monitor.currentStatus, .denied)
        XCTAssertEqual(darwin.activeObserverCount, 0)

        // Initial start should reuse the init status check rather than querying again.
        monitor.start()
        XCTAssertEqual(checkCount, 1)
        XCTAssertEqual(monitor.currentStatus, .denied)
        XCTAssertEqual(darwin.activeObserverCount, 1)

        // Idempotent start while already monitoring should not re-query.
        monitor.start()
        XCTAssertEqual(checkCount, 1)
        XCTAssertEqual(darwin.activeObserverCount, 1)

        // Stopping and restarting should refresh any permission change made while stopped.
        monitor.stop()
        XCTAssertEqual(darwin.activeObserverCount, 0)
        XCTAssertEqual(darwin.cancelCount, 1)
        status = .granted
        monitor.start()
        XCTAssertEqual(checkCount, 2)
        XCTAssertEqual(monitor.currentStatus, .granted)
        XCTAssertEqual(darwin.activeObserverCount, 1)
        XCTAssertTrue(received.isEmpty)
    }

    func testLiveDarwinNotificationObserverReceivesAndCancels() async {
        let notificationName = "com.mgbowen.FasterSwiper.tests.\(UUID().uuidString)"
        var deliveryCount = 0
        var deliveredOnMainThread = false

        let cancel = PermissionsMonitor.registerDarwinNotificationObserver(
            named: notificationName
        ) {
            let isMain = Thread.isMainThread
            MainActor.assumeIsolated {
                deliveryCount += 1
                deliveredOnMainThread = isMain
            }
        }
        XCTAssertNotNil(cancel)

        notify_post(notificationName)
        let delivered = await waitUntil { deliveryCount == 1 }
        XCTAssertTrue(delivered)
        XCTAssertTrue(deliveredOnMainThread)

        cancel?()
        // Calling cancel a second time must be safe and idempotent.
        cancel?()
        notify_post(notificationName)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(deliveryCount, 1)
    }
}

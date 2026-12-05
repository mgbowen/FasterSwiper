import Foundation
import XCTest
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
        var status: AccessibilityPermissionStatus = .denied
        var received: [AccessibilityPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { status },
            onStatusChange: { received.append($0) }
        )

        XCTAssertEqual(monitor.currentStatus, .denied)
        XCTAssertFalse(monitor.isMonitoring)

        monitor.start()
        XCTAssertTrue(monitor.isMonitoring)
        // Starting twice should be idempotent.
        monitor.start()
        XCTAssertTrue(monitor.isMonitoring)

        status = .granted
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)

        let delivered = await waitUntil { received.count == 1 }
        XCTAssertTrue(delivered)
        XCTAssertEqual(received, [.granted])
        XCTAssertEqual(monitor.currentStatus, .granted)

        monitor.stop()
        XCTAssertFalse(monitor.isMonitoring)
    }

    func testDeniedToGrantedAndGrantedToDeniedTransitions() async {
        let center = NotificationCenter()
        var status: AccessibilityPermissionStatus = .denied
        var received: [AccessibilityPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { status },
            onStatusChange: { received.append($0) }
        )
        monitor.start()
        defer { monitor.stop() }

        status = .granted
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let grantedDelivered = await waitUntil { received == [.granted] }
        XCTAssertTrue(grantedDelivered)
        XCTAssertEqual(monitor.currentStatus, .granted)

        status = .denied
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let deniedDelivered = await waitUntil { received == [.granted, .denied] }
        XCTAssertTrue(deniedDelivered)
        XCTAssertEqual(monitor.currentStatus, .denied)
    }

    func testPerAppOnlyTransitions() async {
        let center = NotificationCenter()
        var status: AccessibilityPermissionStatus = .denied
        var received: [AccessibilityPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { status },
            onStatusChange: { received.append($0) }
        )
        monitor.start()
        defer { monitor.stop() }

        status = .perAppOnly
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let toPerApp = await waitUntil { received == [.perAppOnly] }
        XCTAssertTrue(toPerApp)
        XCTAssertEqual(monitor.currentStatus, .perAppOnly)

        status = .granted
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let toGranted = await waitUntil { received == [.perAppOnly, .granted] }
        XCTAssertTrue(toGranted)
        XCTAssertEqual(monitor.currentStatus, .granted)

        status = .perAppOnly
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let backToPerApp = await waitUntil { received == [.perAppOnly, .granted, .perAppOnly] }
        XCTAssertTrue(backToPerApp)
        XCTAssertEqual(monitor.currentStatus, .perAppOnly)
    }

    func testRapidNotificationBurstCoalescesWithSettleDelay() async {
        let center = NotificationCenter()
        var status: AccessibilityPermissionStatus = .denied
        var checkCount = 0
        var received: [AccessibilityPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .milliseconds(250),
            checkPermissions: {
                checkCount += 1
                return status
            },
            onStatusChange: { received.append($0) }
        )
        monitor.start()
        defer { monitor.stop() }

        // Reset counter after init + start baseline check.
        checkCount = 0
        status = .granted

        for _ in 0..<5 {
            center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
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
        var status: AccessibilityPermissionStatus = .denied
        var checkCount = 0
        var received: [AccessibilityPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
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
        status = .granted

        for _ in 0..<5 {
            center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        }

        let delivered = await waitUntil { received.count == 1 }
        XCTAssertTrue(delivered)
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(checkCount, 1)
        XCTAssertEqual(received, [.granted])
    }

    func testUnchangedStatusDoesNotFireCallback() async {
        let center = NotificationCenter()
        var checkCount = 0
        var received: [AccessibilityPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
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
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)

        let checked = await waitUntil { checkCount == 1 }
        XCTAssertTrue(checked)
        XCTAssertTrue(received.isEmpty)
        XCTAssertEqual(monitor.currentStatus, .granted)
    }

    func testStopCancelsPendingDebounceAndUnregistersObserver() async {
        let center = NotificationCenter()
        var status: AccessibilityPermissionStatus = .denied
        var checkCount = 0
        var received: [AccessibilityPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .milliseconds(80),
            checkPermissions: {
                checkCount += 1
                return status
            },
            onStatusChange: { received.append($0) }
        )
        monitor.start()

        checkCount = 0
        status = .granted
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        // Stop before the settle debounce completes.
        monitor.stop()

        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(checkCount, 0)
        XCTAssertTrue(received.isEmpty)
        XCTAssertEqual(monitor.currentStatus, .denied)
        XCTAssertFalse(monitor.isMonitoring)

        // Post again after stop to confirm the observer was unregistered.
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(checkCount, 0)
        XCTAssertTrue(received.isEmpty)
    }

    func testDeinitCancelsPendingDebounceAndHasNoRetainCycle() async {
        let center = NotificationCenter()
        var status: AccessibilityPermissionStatus = .denied
        var checkCount = 0
        var received: [AccessibilityPermissionStatus] = []
        weak var weakMonitor: PermissionsMonitor?

        do {
            let monitor = PermissionsMonitor(
                notificationCenter: center,
                settleDelay: .milliseconds(80),
                checkPermissions: {
                    checkCount += 1
                    return status
                },
                onStatusChange: { received.append($0) }
            )
            weakMonitor = monitor
            monitor.start()
            checkCount = 0
            status = .granted
            center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        }

        XCTAssertNil(weakMonitor, "PermissionsMonitor should deallocate without retain cycles")

        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(checkCount, 0)
        XCTAssertTrue(received.isEmpty)

        // Subsequent posts after deinit must not crash or trigger checks.
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(checkCount, 0)
        XCTAssertTrue(received.isEmpty)
    }

    func testBackgroundThreadNotificationDeliversOnMainActor() async {
        let center = NotificationCenter()
        var status: AccessibilityPermissionStatus = .denied
        var received: [AccessibilityPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { status },
            onStatusChange: { newStatus in
                XCTAssertTrue(Thread.isMainThread)
                received.append(newStatus)
            }
        )
        monitor.start()
        defer { monitor.stop() }

        status = .granted
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                center.post(
                    name: PermissionsMonitor.accessibilityNotificationName,
                    object: nil
                )
                continuation.resume()
            }
        }

        let delivered = await waitUntil { received == [.granted] }
        XCTAssertTrue(delivered)
    }

    func testInitialStartChecksOnceAndRestartAfterStopRefreshes() {
        let center = NotificationCenter()
        var status: AccessibilityPermissionStatus = .denied
        var checkCount = 0
        var received: [AccessibilityPermissionStatus] = []

        let monitor = PermissionsMonitor(
            notificationCenter: center,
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

        // Initial start should reuse the init status check rather than querying again.
        monitor.start()
        XCTAssertEqual(checkCount, 1)
        XCTAssertEqual(monitor.currentStatus, .denied)

        // Idempotent start while already monitoring should not re-query.
        monitor.start()
        XCTAssertEqual(checkCount, 1)

        // Stopping and restarting should refresh any permission change made while stopped.
        monitor.stop()
        status = .granted
        monitor.start()
        XCTAssertEqual(checkCount, 2)
        XCTAssertEqual(monitor.currentStatus, .granted)
        XCTAssertTrue(received.isEmpty)
    }
}

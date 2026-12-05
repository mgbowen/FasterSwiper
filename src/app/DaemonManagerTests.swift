import Foundation
import Observation
import XCTest
@testable import FasterSwiper_Core
@testable import FasterSwiper_Daemon

@Observable
private final class MockDaemon: DaemonProtocol {
    var version = VersionInfo(version: "1.0.0", gitHash: "abcdef0", isDirty: false)
    var isRunning = false
    var startCallCount = 0
    var stopCallCount = 0
    var startError: Error?

    func start(options: DaemonOptions) throws {
        startCallCount += 1
        if let startError {
            isRunning = false
            throw startError
        }
        isRunning = true
    }

    func stop() {
        stopCallCount += 1
        isRunning = false
    }
}

@MainActor
final class DaemonManagerTests: XCTestCase {
    private var testSuiteNames: [String] = []

    override func tearDown() {
        for suiteName in testSuiteNames {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        testSuiteNames.removeAll()
        super.tearDown()
    }

    private func makeSettingsStore() -> SettingsStore {
        let suiteName = "com.mgbowen.FasterSwiper.tests.\(UUID().uuidString)"
        testSuiteNames.append(suiteName)
        let defaults = UserDefaults(suiteName: suiteName)!
        return SettingsStore(userDefaults: defaults, environment: [:])
    }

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

    func testPermissionsMonitorStaysActiveAcrossAllStates() {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .denied
        daemon.startError = DaemonError.accessibilityPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        XCTAssertEqual(manager.status, .stopped)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertTrue(monitor.isMonitoring)

        // Enter .accessibilityPermissionDenied
        manager.start()
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertTrue(monitor.isMonitoring)

        // Enter .genericError
        daemon.startError = DaemonError.genericError
        manager.start()
        XCTAssertEqual(manager.status, .genericError)
        XCTAssertTrue(monitor.isMonitoring)

        // Enter .running
        currentPermission = .granted
        daemon.startError = nil
        manager.start()
        XCTAssertEqual(manager.status, .running)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertTrue(monitor.isMonitoring)

        // Enter .stopped
        manager.stop()
        XCTAssertEqual(manager.status, .stopped)
        XCTAssertTrue(monitor.isMonitoring)
    }

    func testDeniedToGrantedAutoRecoversFromPermissionDenied() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .denied
        daemon.startError = DaemonError.accessibilityPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertFalse(daemon.isRunning)

        // Grant permissions and deliver push notification.
        currentPermission = .granted
        daemon.startError = nil
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)

        let recovered = await waitUntil { manager.status == .running }
        XCTAssertTrue(recovered)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertTrue(daemon.isRunning)
        XCTAssertEqual(daemon.startCallCount, 2)
    }

    func testPerAppOnlyToGrantedAutoRecoversFromPermissionDenied() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .perAppOnly
        daemon.startError = DaemonError.accessibilityPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)

        currentPermission = .granted
        daemon.startError = nil
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)

        let recovered = await waitUntil { manager.status == .running }
        XCTAssertTrue(recovered)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertTrue(daemon.isRunning)
    }

    func testGrantedToDeniedStopsRunningDaemonAndEntersPermissionDenied() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .running)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertTrue(daemon.isRunning)

        currentPermission = .denied
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)

        let revoked = await waitUntil { manager.status == .accessibilityPermissionDenied }
        XCTAssertTrue(revoked)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertFalse(daemon.isRunning)
        XCTAssertEqual(daemon.stopCallCount, 1)
    }

    func testGrantedToPerAppOnlyStopsRunningDaemonAndEntersPermissionDenied() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .running)

        currentPermission = .perAppOnly
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)

        let revoked = await waitUntil { manager.status == .accessibilityPermissionDenied }
        XCTAssertTrue(revoked)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertFalse(daemon.isRunning)
        XCTAssertEqual(daemon.stopCallCount, 1)
    }

    func testGrantedToDeniedStopsDaemonInGenericErrorState() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .granted
        daemon.startError = DaemonError.genericError

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .genericError)
        XCTAssertEqual(manager.permissionStatus, .granted)

        currentPermission = .denied
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)

        let revoked = await waitUntil { manager.status == .accessibilityPermissionDenied }
        XCTAssertTrue(revoked)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(daemon.stopCallCount, 1)
    }

    func testGrantedToDeniedCancelsPendingScheduledRestart() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .running)
        XCTAssertEqual(daemon.startCallCount, 1)

        // Schedule a 250ms debounced restart, then immediately revoke permissions.
        manager.scheduleRestart()
        currentPermission = .denied
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)

        let revoked = await waitUntil { manager.status == .accessibilityPermissionDenied }
        XCTAssertTrue(revoked)

        // Wait past the 250ms restart debounce window to confirm it was cancelled.
        try? await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertFalse(daemon.isRunning)
    }

    func testStoppedDoesNotAutoStartOnGrant() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .denied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        XCTAssertEqual(manager.status, .stopped)
        XCTAssertEqual(manager.permissionStatus, .denied)

        currentPermission = .granted
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)

        let updated = await waitUntil { manager.permissionStatus == .granted }
        XCTAssertTrue(updated)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(manager.status, .stopped)
        XCTAssertEqual(daemon.startCallCount, 0)
        XCTAssertFalse(daemon.isRunning)
    }

    func testExplicitlyStoppedAfterRunningDoesNotAutoStartAfterRevokeAndRegrant() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .running)
        XCTAssertEqual(daemon.startCallCount, 1)

        // User explicitly stops the daemon.
        manager.stop()
        XCTAssertEqual(manager.status, .stopped)

        // Permissions are revoked while stopped: status must remain .stopped.
        currentPermission = .denied
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let revoked = await waitUntil { manager.permissionStatus == .denied }
        XCTAssertTrue(revoked)
        XCTAssertEqual(manager.status, .stopped)

        // Permissions are re-granted while stopped: must NOT auto-start.
        currentPermission = .granted
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let regranted = await waitUntil { manager.permissionStatus == .granted }
        XCTAssertTrue(regranted)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(manager.status, .stopped)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertFalse(daemon.isRunning)
    }

    func testToggleRetriesWhenPermissionDenied() {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .denied
        daemon.startError = DaemonError.accessibilityPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)

        // Toggle while still denied should keep permissionDenied.
        manager.toggle()
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(daemon.startCallCount, 1)

        // Grant permission and toggle: should start immediately.
        currentPermission = .granted
        daemon.startError = nil
        manager.toggle()
        XCTAssertEqual(manager.status, .running)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertEqual(daemon.startCallCount, 2)
    }

    func testStartCancelsPendingScheduledRestart() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        let currentPermission: AccessibilityPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .running)
        XCTAssertEqual(daemon.startCallCount, 1)

        // Schedule a 250ms debounced restart, then explicitly start right away.
        manager.scheduleRestart()
        manager.start()
        XCTAssertEqual(manager.status, .running)
        XCTAssertEqual(daemon.startCallCount, 2)

        // Wait past the 250ms debounce window to confirm the pending restart was cancelled.
        try? await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(manager.status, .running)
        XCTAssertEqual(daemon.startCallCount, 2)
        XCTAssertTrue(daemon.isRunning)
    }

    func testDeniedAndPerAppOnlyTransitionsWhilePermissionDeniedDoNotRestartOrStop() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .denied
        daemon.startError = DaemonError.accessibilityPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        manager.start()
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertEqual(daemon.stopCallCount, 0)

        currentPermission = .perAppOnly
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let toPerApp = await waitUntil { manager.permissionStatus == .perAppOnly }
        XCTAssertTrue(toPerApp)
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertEqual(daemon.stopCallCount, 0)

        currentPermission = .denied
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let backToDenied = await waitUntil { manager.permissionStatus == .denied }
        XCTAssertTrue(backToDenied)
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertEqual(daemon.stopCallCount, 0)
    }

    func testToggleWhenRequestPermissionsReturnsPerAppOnlyDoesNotRecheckPermissions() {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        let currentPermission: AccessibilityPermissionStatus = .denied
        var checkCount = 0
        var requestCount = 0
        daemon.startError = DaemonError.accessibilityPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: {
                checkCount += 1
                return currentPermission
            }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: {
                requestCount += 1
                return .perAppOnly
            }
        )

        manager.start()
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        let checksBeforeToggle = checkCount

        manager.toggle()

        XCTAssertEqual(requestCount, 1)
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertEqual(monitor.currentStatus, .perAppOnly)
        XCTAssertEqual(checkCount, checksBeforeToggle)
        XCTAssertEqual(daemon.startCallCount, 1)
    }

    func testPerformStartPermissionDeniedCoercesGrantedPermissionStatusToDenied() async {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        let currentPermission: AccessibilityPermissionStatus = .granted
        daemon.startError = DaemonError.accessibilityPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertEqual(monitor.currentStatus, .granted)

        manager.start()
        XCTAssertEqual(manager.status, .accessibilityPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(monitor.currentStatus, .denied)

        // Because permissionsMonitor.currentStatus was coerced to .denied, a later
        // notification while checkPermissions() reports .granted still triggers recovery.
        daemon.startError = nil
        center.post(name: PermissionsMonitor.accessibilityNotificationName, object: nil)
        let recovered = await waitUntil { manager.status == .running }
        XCTAssertTrue(recovered)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertEqual(monitor.currentStatus, .granted)
        XCTAssertTrue(daemon.isRunning)
    }

    func testInitRefreshesStoppedMonitorStatus() {
        let center = NotificationCenter()
        let daemon = MockDaemon()
        var currentPermission: AccessibilityPermissionStatus = .denied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            settleDelay: .zero,
            checkPermissions: { currentPermission }
        )
        monitor.start()
        monitor.stop()

        currentPermission = .granted
        let manager = DaemonManager(
            daemon: daemon,
            permissionsMonitor: monitor,
            settingsStore: makeSettingsStore(),
            requestPermissions: { currentPermission }
        )

        XCTAssertTrue(monitor.isMonitoring)
        XCTAssertEqual(monitor.currentStatus, .granted)
        XCTAssertEqual(manager.permissionStatus, .granted)
    }
}

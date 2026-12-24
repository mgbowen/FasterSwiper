import Foundation
import Observation
import SwiftUI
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

    func testDaemonStatusColorFlagsAndVersionAwareText() {
        XCTAssertEqual(DaemonStatus.running.color, .green)
        XCTAssertEqual(DaemonStatus.stopped.color, .gray)
        XCTAssertEqual(DaemonStatus.sapoPermissionDenied.color, .red)
        XCTAssertEqual(DaemonStatus.sapoPermissionPerAppOnly.color, .red)
        XCTAssertEqual(DaemonStatus.genericError.color, .red)

        XCTAssertFalse(DaemonStatus.running.isError)
        XCTAssertFalse(DaemonStatus.running.isPermissionError)
        XCTAssertFalse(DaemonStatus.stopped.isError)
        XCTAssertFalse(DaemonStatus.stopped.isPermissionError)
        XCTAssertTrue(DaemonStatus.genericError.isError)
        XCTAssertFalse(DaemonStatus.genericError.isPermissionError)
        XCTAssertTrue(DaemonStatus.sapoPermissionDenied.isError)
        XCTAssertTrue(DaemonStatus.sapoPermissionDenied.isPermissionError)
        XCTAssertTrue(DaemonStatus.sapoPermissionPerAppOnly.isError)
        XCTAssertTrue(DaemonStatus.sapoPermissionPerAppOnly.isPermissionError)

        XCTAssertEqual(
            DaemonStatus.sapoPermissionPerAppOnly.text,
            "Full System & App Protection Override required"
        )

        if #available(macOS 27.3, *) {
            XCTAssertEqual(
                DaemonStatus.sapoPermissionDenied.text,
                "System & App Protection Override denied"
            )
            return
        }
        if #available(macOS 27, *) {
            XCTAssertEqual(
                DaemonStatus.sapoPermissionDenied.text,
                "Device Control and Data Access permissions denied"
            )
            return
        }
        XCTAssertEqual(
            DaemonStatus.sapoPermissionDenied.text,
            "Accessibility permissions denied"
        )
    }

    func testPermissionsMonitorStaysActiveAcrossAllStates() {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .denied
        daemon.startError = DaemonError.sapoPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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

        // Enter .sapoPermissionDenied
        manager.start()
        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertTrue(monitor.isMonitoring)

        // Enter .sapoPermissionPerAppOnly
        currentPermission = .perAppOnly
        daemon.startError = DaemonError.sapoPermissionPerAppOnly
        manager.start()
        XCTAssertEqual(manager.status, .sapoPermissionPerAppOnly)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertTrue(monitor.isMonitoring)

        // Enter .genericError
        daemon.startError = DaemonError.genericError("test error")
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
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .denied
        daemon.startError = DaemonError.sapoPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertFalse(daemon.isRunning)

        // Grant permissions and deliver push notification.
        currentPermission = .granted
        daemon.startError = nil
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let recovered = await waitUntil { manager.status == .running }
        XCTAssertTrue(recovered)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertTrue(daemon.isRunning)
        XCTAssertEqual(daemon.startCallCount, 2)
    }

    func testPerAppOnlyStartErrorAndAutoRecoveryToGranted() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .perAppOnly
        daemon.startError = DaemonError.sapoPermissionPerAppOnly

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        XCTAssertEqual(manager.status, .sapoPermissionPerAppOnly)
        XCTAssertEqual(manager.status.color, .red)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertFalse(daemon.isRunning)

        currentPermission = .granted
        daemon.startError = nil
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let recovered = await waitUntil { manager.status == .running }
        XCTAssertTrue(recovered)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertTrue(daemon.isRunning)
        XCTAssertEqual(daemon.startCallCount, 2)
    }

    func testDeniedAndPerAppOnlyTransitionsViaDarwinNotificationStayInPermissionError() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .denied
        daemon.startError = DaemonError.sapoPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertEqual(daemon.stopCallCount, 0)

        // Transition denied -> perAppOnly via per-target Darwin notification.
        currentPermission = .perAppOnly
        daemon.startError = DaemonError.sapoPermissionPerAppOnly
        darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)

        let toPerApp = await waitUntil {
            manager.status == .sapoPermissionPerAppOnly
        }
        XCTAssertTrue(toPerApp)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertEqual(manager.status.color, .red)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertEqual(daemon.stopCallCount, 0)

        // Transition perAppOnly -> denied via per-target Darwin notification.
        currentPermission = .denied
        daemon.startError = DaemonError.sapoPermissionDenied
        darwin.post(name: PermissionsMonitor.perTargetSapoDarwinNotificationName)

        let backToDenied = await waitUntil {
            manager.status == .sapoPermissionDenied
        }
        XCTAssertTrue(backToDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(manager.status.color, .red)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertEqual(daemon.stopCallCount, 0)

        // Upgrade to full override -> auto-starts daemon.
        currentPermission = .granted
        daemon.startError = nil
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let recovered = await waitUntil { manager.status == .running }
        XCTAssertTrue(recovered)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertTrue(daemon.isRunning)
        XCTAssertEqual(daemon.startCallCount, 2)
    }

    func testGrantedToDeniedStopsRunningDaemonAndEntersPermissionDenied() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let revoked = await waitUntil { manager.status == .sapoPermissionDenied }
        XCTAssertTrue(revoked)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertFalse(daemon.isRunning)
        XCTAssertEqual(daemon.stopCallCount, 1)
    }

    func testGrantedToPerAppOnlyStopsRunningDaemonAndEntersPerAppOnlyStatus() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let revoked = await waitUntil {
            manager.status == .sapoPermissionPerAppOnly
        }
        XCTAssertTrue(revoked)
        XCTAssertEqual(manager.status.color, .red)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertFalse(daemon.isRunning)
        XCTAssertEqual(daemon.stopCallCount, 1)
    }

    func testGrantedToPerAppOnlyStopsDaemonInGenericErrorState() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .granted
        daemon.startError = DaemonError.genericError("test error")

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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

        currentPermission = .perAppOnly
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let revoked = await waitUntil {
            manager.status == .sapoPermissionPerAppOnly
        }
        XCTAssertTrue(revoked)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertEqual(daemon.stopCallCount, 1)
    }

    func testGrantedToDeniedStopsDaemonInGenericErrorState() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .granted
        daemon.startError = DaemonError.genericError("test error")

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let revoked = await waitUntil { manager.status == .sapoPermissionDenied }
        XCTAssertTrue(revoked)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(daemon.stopCallCount, 1)
    }

    func testGrantedToDeniedCancelsPendingScheduledRestart() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let revoked = await waitUntil { manager.status == .sapoPermissionDenied }
        XCTAssertTrue(revoked)

        // Wait past the 250ms restart debounce window to confirm it was cancelled.
        try? await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertFalse(daemon.isRunning)
    }

    func testStoppedDoesNotAutoStartOnGrant() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .denied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)

        let updated = await waitUntil { manager.permissionStatus == .granted }
        XCTAssertTrue(updated)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(manager.status, .stopped)
        XCTAssertEqual(daemon.startCallCount, 0)
        XCTAssertFalse(daemon.isRunning)
    }

    func testExplicitlyStoppedAfterRunningDoesNotAutoStartAfterRevokeAndRegrant() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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

        // Permissions downgrade to perAppOnly while stopped: status must remain .stopped.
        currentPermission = .perAppOnly
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        let downgraded = await waitUntil { manager.permissionStatus == .perAppOnly }
        XCTAssertTrue(downgraded)
        XCTAssertEqual(manager.status, .stopped)

        // Permissions are revoked to denied while stopped: status must remain .stopped.
        currentPermission = .denied
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        let revoked = await waitUntil { manager.permissionStatus == .denied }
        XCTAssertTrue(revoked)
        XCTAssertEqual(manager.status, .stopped)

        // Permissions are re-granted while stopped: must NOT auto-start.
        currentPermission = .granted
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        let regranted = await waitUntil { manager.permissionStatus == .granted }
        XCTAssertTrue(regranted)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(manager.status, .stopped)
        XCTAssertEqual(daemon.startCallCount, 1)
        XCTAssertFalse(daemon.isRunning)
    }

    func testToggleRetriesAcrossDeniedPerAppOnlyAndGrantedStates() {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .denied
        daemon.startError = DaemonError.sapoPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)

        // Toggle while still denied keeps permissionDenied.
        manager.toggle()
        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(daemon.startCallCount, 1)

        // Toggle when request returns perAppOnly updates to perAppOnly without starting.
        currentPermission = .perAppOnly
        manager.toggle()
        XCTAssertEqual(manager.status, .sapoPermissionPerAppOnly)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertEqual(daemon.startCallCount, 1)

        // Toggle when request returns denied transitions back to denied without starting.
        currentPermission = .denied
        manager.toggle()
        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(daemon.startCallCount, 1)

        // Grant permission and toggle: starts immediately.
        currentPermission = .granted
        daemon.startError = nil
        manager.toggle()
        XCTAssertEqual(manager.status, .running)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertEqual(daemon.startCallCount, 2)
    }

    func testStartCancelsPendingScheduledRestart() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        let currentPermission: SapoPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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

    func testToggleWhenRequestPermissionsReturnsPerAppOnlyDoesNotRecheckPermissions() {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        let currentPermission: SapoPermissionStatus = .denied
        var checkCount = 0
        var requestCount = 0
        daemon.startError = DaemonError.sapoPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        let checksBeforeToggle = checkCount

        manager.toggle()

        XCTAssertEqual(requestCount, 1)
        XCTAssertEqual(manager.status, .sapoPermissionPerAppOnly)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertEqual(monitor.currentStatus, .perAppOnly)
        XCTAssertEqual(checkCount, checksBeforeToggle)
        XCTAssertEqual(daemon.startCallCount, 1)
    }

    func testPerformStartPermissionDeniedCoercesGrantedPermissionStatusToDenied() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        let currentPermission: SapoPermissionStatus = .granted
        daemon.startError = DaemonError.sapoPermissionDenied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(monitor.currentStatus, .denied)

        // Because permissionsMonitor.currentStatus was coerced to .denied, a later
        // notification while checkPermissions() reports .granted still triggers recovery.
        daemon.startError = nil
        center.post(name: PermissionsMonitor.sapoNotificationName, object: nil)
        let recovered = await waitUntil { manager.status == .running }
        XCTAssertTrue(recovered)
        XCTAssertEqual(manager.permissionStatus, .granted)
        XCTAssertEqual(monitor.currentStatus, .granted)
        XCTAssertTrue(daemon.isRunning)
    }

    func testInitRefreshesStoppedMonitorStatus() {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .denied

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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

    func testScheduledRestartStopsRunningDaemonOnPerAppOnlyError() async {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        XCTAssertTrue(daemon.isRunning)
        XCTAssertEqual(daemon.stopCallCount, 0)

        // Simulate permission downgrade observed on restart before any push notification fires.
        currentPermission = .perAppOnly
        daemon.startError = DaemonError.sapoPermissionPerAppOnly
        manager.scheduleRestart()

        let transitioned = await waitUntil {
            manager.status == .sapoPermissionPerAppOnly
        }
        XCTAssertTrue(transitioned)
        XCTAssertEqual(daemon.stopCallCount, 1)
        XCTAssertFalse(daemon.isRunning)
        XCTAssertEqual(manager.permissionStatus, .perAppOnly)
        XCTAssertEqual(monitor.currentStatus, .perAppOnly)
    }

    func testStartWhileRunningStopsDaemonOnPermissionDeniedError() {
        let center = NotificationCenter()
        let darwin = FakeDarwinNotificationRegistrar()
        let daemon = MockDaemon()
        var currentPermission: SapoPermissionStatus = .granted

        let monitor = PermissionsMonitor(
            notificationCenter: center,
            registerDarwinObserver: darwin.register,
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
        XCTAssertTrue(daemon.isRunning)
        XCTAssertEqual(daemon.stopCallCount, 0)

        currentPermission = .denied
        daemon.startError = DaemonError.sapoPermissionDenied
        manager.start()

        XCTAssertEqual(manager.status, .sapoPermissionDenied)
        XCTAssertEqual(daemon.stopCallCount, 1)
        XCTAssertFalse(daemon.isRunning)
        XCTAssertEqual(manager.permissionStatus, .denied)
        XCTAssertEqual(monitor.currentStatus, .denied)
    }
}

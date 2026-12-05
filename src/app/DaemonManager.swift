import AppKit
import FasterSwiper_Daemon
import Foundation
import Observation
import SwiftUI

public enum DaemonStatus: Sendable {
    case running
    case stopped
    case accessibilityPermissionDenied
    case genericError

    public var text: String {
        switch self {
        case .running: "Running"
        case .stopped: "Stopped"
        case .accessibilityPermissionDenied:
            if #available(macOS 27, *) {
                "Device Control and Data Access permissions denied"
            } else {
                "Accessibility permissions denied"
            }
        case .genericError: "Failed to start"
        }
    }

    public var color: Color {
        switch self {
        case .running: .green
        case .stopped: .gray
        case .accessibilityPermissionDenied: .red
        case .genericError: .red
        }
    }
}

@MainActor
@Observable
public final class DaemonManager {
    public private(set) var status: DaemonStatus = .stopped
    public private(set) var permissionStatus: AccessibilityPermissionStatus

    @ObservationIgnored @Environment(\.settingsStore) private var defaultSettingsStore
    @ObservationIgnored private let settingsStoreOverride: SettingsStore?

    private let daemon: DaemonProtocol
    private let requestPermissions: @MainActor () -> AccessibilityPermissionStatus
    private var restartTask: Task<Void, Never>?
    @ObservationIgnored private let permissionsMonitor: PermissionsMonitor

    private var settingsStore: SettingsStore {
        settingsStoreOverride ?? defaultSettingsStore
    }

    public var version: VersionInfo { daemon.version }

    public init(
        daemon: DaemonProtocol,
        permissionsMonitor: PermissionsMonitor? = nil,
        settingsStore: SettingsStore? = nil,
        requestPermissions: @escaping @MainActor () -> AccessibilityPermissionStatus =
            DaemonManager.requestAccessibilityPermissions
    ) {
        let monitor = permissionsMonitor ?? PermissionsMonitor()
        self.daemon = daemon
        self.settingsStoreOverride = settingsStore
        self.requestPermissions = requestPermissions
        self.permissionsMonitor = monitor
        monitor.start()
        self.permissionStatus = monitor.currentStatus
        monitor.onStatusChange = { [weak self] newStatus in
            self?.handlePermissionStatusChange(newStatus)
        }
    }

    public func start() {
        restartTask?.cancel()
        restartTask = nil
        performStart(with: settingsStore.daemonOptions)
    }

    public func stop() {
        restartTask?.cancel()
        restartTask = nil
        daemon.stop()
        status = .stopped
    }

    public func toggle() {
        switch status {
        case .running:
            stop()
        case .stopped, .genericError:
            start()
        case .accessibilityPermissionDenied:
            let requested = requestPermissions()
            if requested == .granted {
                start()
            } else {
                syncDeniedPermissionStatus(requested)
            }
        }
    }

    /// Schedules a debounced restart of the daemon.
    /// This should be called whenever daemon options change.
    public func scheduleRestart() {
        // Only restart if it's currently running or in an error state that a restart might fix.
        guard status == .running || status == .genericError else { return }

        restartTask?.cancel()
        restartTask = Task { [weak self] in
            // Debounce for 250ms to avoid rapid restarts while typing/sliding.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.restartTask = nil
            self.performStart(with: self.settingsStore.daemonOptions)
        }
    }

    private func performStart(with options: DaemonOptions) {
        do {
            try daemon.start(options: options)
            status = .running
            permissionStatus = .granted
            permissionsMonitor.updateCurrentStatus(.granted)
        } catch DaemonError.accessibilityPermissionDenied {
            status = .accessibilityPermissionDenied
            syncDeniedPermissionStatus()
        } catch {
            status = .genericError
            permissionStatus = permissionsMonitor.refreshCurrentStatus()
        }
    }

    private func syncDeniedPermissionStatus(
        _ checked: AccessibilityPermissionStatus? = nil
    ) {
        let resolved = checked ?? permissionsMonitor.refreshCurrentStatus()
        let effectiveStatus: AccessibilityPermissionStatus =
            resolved == .granted ? .denied : resolved
        permissionStatus = effectiveStatus
        permissionsMonitor.updateCurrentStatus(effectiveStatus)
    }

    public static func requestAccessibilityPermissions() -> AccessibilityPermissionStatus {
        let options =
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true]
            as CFDictionary
        return AXIsProcessTrustedWithOptions(options) ? .granted : .denied
    }

    private func handlePermissionStatusChange(
        _ newStatus: AccessibilityPermissionStatus
    ) {
        permissionStatus = newStatus

        if newStatus == .granted {
            if status == .accessibilityPermissionDenied {
                start()
            }
        } else {
            restartTask?.cancel()
            restartTask = nil

            guard status == .running || status == .genericError else { return }

            daemon.stop()
            status = .accessibilityPermissionDenied
        }
    }
}

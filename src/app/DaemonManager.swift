import AppKit
import FasterSwiper_Daemon
import Foundation
import Observation
import SwiftUI

public enum DaemonStatus: Equatable, Sendable {
    case running
    case stopped
    case sapoPermissionDenied
    case sapoPermissionPerAppOnly
    case genericError

    public var text: String {
        switch self {
        case .running:
            return "Running"
        case .stopped:
            return "Stopped"
        case .sapoPermissionPerAppOnly:
            return "Full System & App Protection Override required"
        case .sapoPermissionDenied:
            if #available(macOS 27.3, *) {
                return "System & App Protection Override denied"
            }
            if #available(macOS 27, *) {
                return "Device Control and Data Access permissions denied"
            }
            return "Accessibility permissions denied"
        case .genericError:
            return "Failed to start"
        }
    }

    public var color: Color {
        switch self {
        case .running: .green
        case .stopped: .gray
        case .sapoPermissionDenied, .sapoPermissionPerAppOnly: .red
        case .genericError: .red
        }
    }

    public var isPermissionError: Bool {
        switch self {
        case .sapoPermissionDenied, .sapoPermissionPerAppOnly:
            true
        case .running, .stopped, .genericError:
            false
        }
    }

    public var isError: Bool {
        switch self {
        case .sapoPermissionDenied, .sapoPermissionPerAppOnly, .genericError:
            true
        case .running, .stopped:
            false
        }
    }
}

@MainActor
@Observable
public final class DaemonManager {
    public private(set) var status: DaemonStatus = .stopped
    public private(set) var permissionStatus: SapoPermissionStatus

    @ObservationIgnored @Environment(\.settingsStore) private var defaultSettingsStore
    @ObservationIgnored private let settingsStoreOverride: SettingsStore?

    private let daemon: DaemonProtocol
    private let requestPermissions: @MainActor () -> SapoPermissionStatus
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
        requestPermissions: @escaping @MainActor () -> SapoPermissionStatus =
            DaemonManager.requestSapoPermissions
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
        case .sapoPermissionDenied, .sapoPermissionPerAppOnly:
            let requested = requestPermissions()
            if requested == .granted {
                start()
            } else {
                applyPermissionErrorStatus(requested)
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
        } catch DaemonError.sapoPermissionPerAppOnly {
            applyPermissionErrorStatus(.perAppOnly)
        } catch DaemonError.sapoPermissionDenied {
            applyPermissionErrorStatus(.denied)
        } catch {
            status = .genericError
            permissionStatus = permissionsMonitor.refreshCurrentStatus()
        }
    }

    private func applyPermissionErrorStatus(
        _ permission: SapoPermissionStatus
    ) {
        if status == .running || status == .genericError {
            daemon.stop()
        }
        let effectiveStatus: SapoPermissionStatus =
            permission == .perAppOnly ? .perAppOnly : .denied
        status =
            effectiveStatus == .perAppOnly
            ? .sapoPermissionPerAppOnly
            : .sapoPermissionDenied
        permissionStatus = effectiveStatus
        permissionsMonitor.updateCurrentStatus(effectiveStatus)
    }

    @discardableResult
    public static func requestSapoPermissions() -> SapoPermissionStatus {
        SapoPermissions.requestFullOverride()
    }

    private func handlePermissionStatusChange(
        _ newStatus: SapoPermissionStatus
    ) {
        permissionStatus = newStatus

        switch newStatus {
        case .granted:
            if status.isPermissionError {
                start()
            }
        case .perAppOnly, .denied:
            let targetStatus: DaemonStatus =
                newStatus == .perAppOnly
                ? .sapoPermissionPerAppOnly
                : .sapoPermissionDenied

            switch status {
            case .running, .genericError:
                restartTask?.cancel()
                restartTask = nil
                daemon.stop()
                status = targetStatus
            case .sapoPermissionDenied, .sapoPermissionPerAppOnly:
                restartTask?.cancel()
                restartTask = nil
                status = targetStatus
            case .stopped:
                break
            }
        }
    }
}

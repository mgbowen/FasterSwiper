import Observation
import SwiftUI

@MainActor
@Observable
public final class MockSettingsViewModel: SettingsViewModelProtocol {
    public init(
        selectedTab: SettingsViewTab = .general,
        permissionStatus: SettingsPermissionStatus = .granted
    ) {
        self.selectedTab = selectedTab
        self.permissionStatus = permissionStatus
    }

    public var selectedTab: SettingsViewTab = .general
    public var permissionStatus: SettingsPermissionStatus = .granted

    public var statusColor: Color {
        switch permissionStatus {
        case .granted: .green
        case .perAppOnly, .denied: .red
        }
    }

    public var statusText: String {
        switch permissionStatus {
        case .granted:
            return "Running"
        case .perAppOnly:
            return "Full System & App Protection Override required"
        case .denied:
            if #available(macOS 27.3, *) {
                return "System & App Protection Override denied"
            }
            if #available(macOS 27, *) {
                return "Device Control and Data Access permissions denied"
            }
            return "Accessibility permissions denied"
        }
    }

    // Horizontal animation settings
    public var horizontalEnabled: Bool = true
    public var horizontalAnimationDurationMs: Double = 350
    public var horizontalSelectedEasingFunctionTag: Int = 3
    public var horizontalShowCubicBezierField: Bool { horizontalSelectedEasingFunctionTag == 3 }
    public var horizontalCubicBezierCurveText: String = "0.22, 1.00, 0.36, 1.00"

    // Vertical animation settings
    public var verticalEnabled: Bool = false
    public var verticalSpringCompensationEnabled: Bool = true
    public var verticalAnimationDurationMs: Double = 350
    public var verticalSelectedEasingFunctionTag: Int = 3
    public var verticalShowCubicBezierField: Bool { verticalSelectedEasingFunctionTag == 3 }
    public var verticalCubicBezierCurveText: String = "0.22, 1.00, 0.36, 1.00"

    public var easingFunctionOptions: [PickerOption] {
        [
            PickerOption(label: "Linear", tag: 0),
            PickerOption(label: "Quadratic ease out", tag: 1),
            PickerOption(label: "Quintic ease out", tag: 2),
            PickerOption(label: "Cubic Bezier curve", tag: 3),
        ]
    }
    public var syncToDisplayRefreshRate: Bool = true
    public var framesPerSecond: Int = 240
    public var interceptMissionControlShortcuts: Bool = true
    public var enableJumpToSpaceShortcuts: Bool = true

    public var launchAtLogin: Bool = true
    public var showMenuBarIcon: Bool = true
    public var menuBarIconStyle: MenuBarIconStyle = .appIcon
    public var showMenuBarStatusGlyph: Bool = true
    public var showStatusIndicatorOverride: Bool = false
    public var statusIndicatorOverride: MenuBarStatusIndicatorOverride = .automatic

    public var automaticallyChecksForUpdates: Bool = true
    public var automaticallyDownloadsUpdates: Bool = false
    public var canCheckForUpdates: Bool = true

    public var versionText: String = "Version v99.99.99 (1234abc, dirty)"

    // Diagnostic logging settings
    public var diagnosticLoggingEnabled: Bool = false
    public var diagnosticVModuleMode: VModuleMode = .default
    public var customVModuleText: String =
        "space-state=2,physical-event-handler=1"
    public var hasUnappliedCustomVModule: Bool = false
    public var vmoduleError: String? = nil
    public var diagnosticBufferSummary: String = "1.4 MB"
    public var diagnosticLogsTrimmed: Bool = false
    public var saveLogError: String? = nil
    public var isSavingDiagnosticLogs: Bool = false

    public func refreshLaunchAtLogin() {}
    public func toggleDaemon() {}
    public func openPermissionsSettings() {}
    public func checkForUpdates() {}
    public func quitApplication() {}
    public func applyCustomVModule() {}
    public func refreshDiagnosticLogStats() {}
    public func saveDiagnosticLogs() {}
}

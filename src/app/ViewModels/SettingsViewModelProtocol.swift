import SwiftUI

public struct PickerOption: Identifiable, Hashable {
    public let label: String
    public let tag: Int

    public var id: Int { tag }

    public init(label: String, tag: Int) {
        self.label = label
        self.tag = tag
    }
}

public enum MenuBarIconStyle: String, CaseIterable, Identifiable, Hashable, Sendable {
    case appIcon
    case sfSymbol

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .appIcon: "Default"
        case .sfSymbol: "Classic"
        }
    }
}

public enum MenuBarStatusIndicatorOverride: String, CaseIterable, Identifiable, Hashable, Sendable {
    case automatic
    case normal
    case updateAvailable
    case error
    case stopped

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .automatic: "Automatic"
        case .normal: "Normal"
        case .updateAvailable: "Update Available"
        case .error: "Error"
        case .stopped: "Stopped"
        }
    }
}

public enum SettingsPermissionStatus: Equatable, Hashable, Sendable {
    case granted
    case perAppOnly
    case denied
}

public enum VModuleMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case `default`
    case custom

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .default: "Default"
        case .custom: "Custom"
        }
    }
}

public enum SettingsViewTab: String, CaseIterable, Identifiable, Hashable {
    case general
    case animation
    case keyboard
    case advanced
    case about

    public var id: String { rawValue }

    public static var settings: SettingsViewTab { .general }

    public var title: String {
        switch self {
        case .general: "General"
        case .animation: "Animation"
        case .keyboard: "Keyboard"
        case .advanced: "Advanced"
        case .about: "About"
        }
    }

    public var systemImage: String {
        switch self {
        case .general: "gear"
        case .animation: "slider.horizontal.3"
        case .keyboard: "keyboard"
        case .advanced: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }
}

@MainActor
public protocol SettingsViewModelProtocol: AnyObject, Observable {
    var selectedTab: SettingsViewTab { get set }

    var statusColor: Color { get }
    var statusText: String { get }
    var permissionStatus: SettingsPermissionStatus { get }

    // Horizontal animation settings
    var horizontalEnabled: Bool { get set }
    var horizontalAnimationDurationMs: Double { get set }
    var horizontalSelectedEasingFunctionTag: Int { get set }
    var horizontalShowCubicBezierField: Bool { get }
    var horizontalCubicBezierCurveText: String { get set }

    // Vertical animation settings
    var verticalEnabled: Bool { get set }
    var verticalSpringCompensationEnabled: Bool { get set }
    var verticalAnimationDurationMs: Double { get set }
    var verticalSelectedEasingFunctionTag: Int { get set }
    var verticalShowCubicBezierField: Bool { get }
    var verticalCubicBezierCurveText: String { get set }

    var easingFunctionOptions: [PickerOption] { get }
    var syncToDisplayRefreshRate: Bool { get set }
    var framesPerSecond: Int { get set }
    var interceptMissionControlShortcuts: Bool { get set }
    var enableJumpToSpaceShortcuts: Bool { get set }

    var launchAtLogin: Bool { get set }
    var showMenuBarIcon: Bool { get set }
    var menuBarIconStyle: MenuBarIconStyle { get set }
    var showMenuBarStatusGlyph: Bool { get set }
    var showStatusIndicatorOverride: Bool { get }
    var statusIndicatorOverride: MenuBarStatusIndicatorOverride { get set }

    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var canCheckForUpdates: Bool { get }

    var versionText: String { get }

    // Diagnostic logging settings
    var diagnosticLoggingEnabled: Bool { get set }
    var diagnosticVModuleMode: VModuleMode { get set }
    var customVModuleText: String { get set }
    var hasUnappliedCustomVModule: Bool { get }
    var vmoduleError: String? { get }
    var diagnosticBufferSummary: String { get }
    var diagnosticLogsTrimmed: Bool { get }
    var saveLogError: String? { get }
    var isSavingDiagnosticLogs: Bool { get }

    func refreshLaunchAtLogin()
    func toggleDaemon()
    func openPermissionsSettings()
    func checkForUpdates()
    func quitApplication()
    func applyCustomVModule()
    func refreshDiagnosticLogStats()
    func saveDiagnosticLogs()
}

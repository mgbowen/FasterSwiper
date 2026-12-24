import AppKit
import FasterSwiper_Core
import FasterSwiper_Daemon
import FasterSwiper_Views
import Observation
import ServiceManagement
import SwiftProtobuf
import SwiftUI
import UniformTypeIdentifiers

private func toProtoDuration(fromNanoseconds totalNanos: Int64)
    -> Google_Protobuf_Duration
{
    let nanosPerSecond: Int64 = 1_000_000_000

    var duration = Google_Protobuf_Duration()
    duration.seconds = totalNanos / nanosPerSecond
    duration.nanos = Int32(totalNanos % nanosPerSecond)

    return duration
}

private func toNanoseconds(duration: Google_Protobuf_Duration) -> Int64 {
    return duration.seconds * 1_000_000_000 + Int64(duration.nanos)
}

private func toInt64Milliseconds(duration: Google_Protobuf_Duration) -> Int64 {
    return Int64(toNanoseconds(duration: duration) / 1_000_000)
}

@MainActor
@Observable
final class SettingsViewModel: SettingsViewModelProtocol {
    @ObservationIgnored @Environment(\.settingsStore) private var settingsStore

    private let daemonManager: DaemonManager
    private let updaterManager: UpdaterManager
    private let loggingManager: LoggingManager
    private var cachedLaunchAtLogin: Bool = false

    init(
        daemonManager: DaemonManager,
        updaterManager: UpdaterManager,
        loggingManager: LoggingManager
    ) {
        self.daemonManager = daemonManager
        self.updaterManager = updaterManager
        self.loggingManager = loggingManager
    }

    var selectedTab: SettingsViewTab = .general

    public var statusColor: Color { daemonManager.status.color }
    public var statusText: String { daemonManager.status.text }
    public var permissionStatus: SettingsPermissionStatus {
        switch daemonManager.permissionStatus {
        case .granted: .granted
        case .perAppOnly: .perAppOnly
        case .denied: .denied
        }
    }

    // MARK: - Horizontal animation settings

    var horizontalEnabled: Bool {
        get { settingsStore.daemonOptions.horizontalSettings.enabled }
        set {
            settingsStore.daemonOptions.horizontalSettings.enabled = newValue
            scheduleRestart()
        }
    }

    var horizontalAnimationDurationMs: Double {
        get {
            Double(
                toInt64Milliseconds(
                    duration: settingsStore.daemonOptions
                        .horizontalSettings.duration
                )
            )
        }
        set {
            settingsStore.daemonOptions.horizontalSettings.duration =
                toProtoDuration(
                    fromNanoseconds: Int64(newValue * 1_000_000)
                )
            scheduleRestart()
        }
    }

    var horizontalSelectedEasingFunctionTag: Int {
        get { settingsStore.daemonOptions.horizontalSettings.easingFunction.rawValue }
        set {
            settingsStore.daemonOptions.horizontalSettings.easingFunction =
                EasingFunction(rawValue: newValue) ?? .linear
            scheduleRestart()
        }
    }

    var horizontalShowCubicBezierField: Bool {
        settingsStore.daemonOptions.horizontalSettings.easingFunction == .cubicBezierCurve
    }

    var horizontalCubicBezierCurveText: String {
        get {
            BezierFormatStyle().format(
                settingsStore.daemonOptions.horizontalSettings.cubicBezierCurve
            )
        }
        set {
            if let parsed = try? BezierParseStrategy().parse(newValue) {
                settingsStore.daemonOptions.horizontalSettings.cubicBezierCurve = parsed
                scheduleRestart()
            }
        }
    }

    // MARK: - Vertical animation settings

    var verticalEnabled: Bool {
        get { settingsStore.daemonOptions.verticalSettings.enabled }
        set {
            settingsStore.daemonOptions.verticalSettings.enabled = newValue
            scheduleRestart()
        }
    }

    var verticalSpringCompensationEnabled: Bool {
        get { settingsStore.daemonOptions.enableVerticalSpringCompensation }
        set {
            settingsStore.daemonOptions.enableVerticalSpringCompensation = newValue
            scheduleRestart()
        }
    }

    var verticalAnimationDurationMs: Double {
        get {
            Double(
                toInt64Milliseconds(
                    duration: settingsStore.daemonOptions
                        .verticalSettings.duration
                )
            )
        }
        set {
            settingsStore.daemonOptions.verticalSettings.duration =
                toProtoDuration(
                    fromNanoseconds: Int64(newValue * 1_000_000)
                )
            scheduleRestart()
        }
    }

    var verticalSelectedEasingFunctionTag: Int {
        get { settingsStore.daemonOptions.verticalSettings.easingFunction.rawValue }
        set {
            settingsStore.daemonOptions.verticalSettings.easingFunction =
                EasingFunction(rawValue: newValue) ?? .linear
            scheduleRestart()
        }
    }

    var verticalShowCubicBezierField: Bool {
        settingsStore.daemonOptions.verticalSettings.easingFunction == .cubicBezierCurve
    }

    var verticalCubicBezierCurveText: String {
        get {
            BezierFormatStyle().format(
                settingsStore.daemonOptions.verticalSettings.cubicBezierCurve
            )
        }
        set {
            if let parsed = try? BezierParseStrategy().parse(newValue) {
                settingsStore.daemonOptions.verticalSettings.cubicBezierCurve = parsed
                scheduleRestart()
            }
        }
    }

    var easingFunctionOptions: [PickerOption] {
        EasingFunction.allCases.map {
            PickerOption(label: $0.description, tag: $0.rawValue)
        }
    }

    var syncToDisplayRefreshRate: Bool {
        get { settingsStore.daemonOptions.syncToDisplayRefreshRate }
        set {
            settingsStore.daemonOptions.syncToDisplayRefreshRate = newValue
            scheduleRestart()
        }
    }

    var framesPerSecond: Int {
        get { Int(settingsStore.daemonOptions.framesPerSecond) }
        set {
            settingsStore.daemonOptions.framesPerSecond = Int64(newValue)
            scheduleRestart()
        }
    }

    var interceptMissionControlShortcuts: Bool {
        get { settingsStore.daemonOptions.interceptMissionControlShortcuts }
        set {
            settingsStore.daemonOptions.interceptMissionControlShortcuts =
                newValue
            scheduleRestart()
        }
    }

    var enableJumpToSpaceShortcuts: Bool {
        get { settingsStore.daemonOptions.enableJumpToSpaceShortcuts }
        set {
            settingsStore.daemonOptions.enableJumpToSpaceShortcuts = newValue
            scheduleRestart()
        }
    }

    var launchAtLogin: Bool {
        get { self.cachedLaunchAtLogin }
        set {
            let service = SMAppService.mainApp
            if newValue {
                try? service.register()
                self.cachedLaunchAtLogin = true
            } else {
                try? service.unregister()
                self.cachedLaunchAtLogin = false
            }
        }
    }

    var showMenuBarIcon: Bool {
        get { settingsStore.showMenuBarIcon }
        set { settingsStore.showMenuBarIcon = newValue }
    }

    var menuBarIconStyle: MenuBarIconStyle {
        get { settingsStore.menuBarIconStyle }
        set { settingsStore.menuBarIconStyle = newValue }
    }

    var showMenuBarStatusGlyph: Bool {
        get { settingsStore.showMenuBarStatusGlyph }
        set { settingsStore.showMenuBarStatusGlyph = newValue }
    }

    var showStatusIndicatorOverride: Bool {
        settingsStore.showStatusIndicatorOverride
    }

    var statusIndicatorOverride: MenuBarStatusIndicatorOverride {
        get { settingsStore.statusIndicatorOverride }
        set { settingsStore.statusIndicatorOverride = newValue }
    }

    var automaticallyChecksForUpdates: Bool {
        get { updaterManager.automaticallyChecksForUpdates }
        set { updaterManager.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { updaterManager.automaticallyDownloadsUpdates }
        set { updaterManager.automaticallyDownloadsUpdates = newValue }
    }

    var canCheckForUpdates: Bool { updaterManager.canCheckForUpdates }

    var versionText: String {
        let versionInfo = daemonManager.version
        let appVersion = "Version " + (versionInfo.version ?? "HEAD")
        let version =
            String(versionInfo.gitHash.prefix(7))
            + (versionInfo.isDirty ? ", dirty" : "")
        return "\(appVersion) (\(version))"
    }

    // MARK: - Diagnostic logging settings

    var diagnosticLoggingEnabled: Bool {
        get { loggingManager.isEnabled }
        set { loggingManager.setEnabled(newValue) }
    }

    var diagnosticVModuleMode: VModuleMode {
        get { loggingManager.vmoduleMode }
        set { loggingManager.setVModuleMode(newValue) }
    }

    var customVModuleText: String {
        get { loggingManager.customVModuleText }
        set { loggingManager.customVModuleText = newValue }
    }

    var hasUnappliedCustomVModule: Bool {
        loggingManager.hasUnappliedCustomVModule
    }

    var vmoduleError: String? { loggingManager.vmoduleError }

    var diagnosticBufferSummary: String { loggingManager.bufferSummary }

    var diagnosticLogsTrimmed: Bool { loggingManager.logsTrimmed }

    var saveLogError: String? { loggingManager.saveError }

    var isSavingDiagnosticLogs: Bool { loggingManager.isSaving }

    public func refreshLaunchAtLogin() {
        self.cachedLaunchAtLogin =
            switch SMAppService.mainApp.status {
            case .enabled: true
            case .requiresApproval: true
            case .notRegistered: false
            case .notFound: false
            @unknown default: false
            }
    }

    public func toggleDaemon() { daemonManager.toggle() }

    public func openPermissionsSettings() {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) {
            NSWorkspace.shared.open(url)
        }
    }

    public func checkForUpdates() { updaterManager.checkForUpdates() }

    public func quitApplication() { NSApplication.shared.terminate(nil) }

    public func applyCustomVModule() { loggingManager.applyCustomVModule() }

    public func refreshDiagnosticLogStats() { loggingManager.refreshStats() }

    public func saveDiagnosticLogs() {
        guard !loggingManager.isSaving else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.defaultLogFilename()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.gzip]

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            if await loggingManager.saveLogs(to: url) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    private func scheduleRestart() { daemonManager.scheduleRestart() }

    private static func defaultLogFilename(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "FasterSwiper-\(formatter.string(from: now)).log.gz"
    }
}

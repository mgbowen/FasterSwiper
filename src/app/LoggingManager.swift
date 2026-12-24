import FasterSwiper_Daemon
import FasterSwiper_Views
import Foundation
import Observation

@MainActor
@Observable
public final class LoggingManager {
    @ObservationIgnored private let loggingService: LoggingServiceProtocol
    @ObservationIgnored private let settingsStore: SettingsStore

    public private(set) var isEnabled: Bool = false
    public private(set) var vmoduleMode: VModuleMode
    public var customVModuleText: String
    public private(set) var appliedVModule: String = ""
    public let defaultVModule: String
    public private(set) var vmoduleError: String?
    public private(set) var stats: DiagnosticLogStats = DiagnosticLogStats()
    public private(set) var saveError: String?
    public private(set) var isSaving: Bool = false

    public var hasUnappliedCustomVModule: Bool {
        guard vmoduleMode == .custom else { return false }
        let candidate = Self.canonicalSpacing(customVModuleText)
        if isEnabled {
            return candidate != Self.canonicalSpacing(appliedVModule)
        }
        return candidate != Self.canonicalSpacing(settingsStore.diagnosticCustomVModule)
    }

    public var bufferSummary: String {
        guard stats.bufferedBytes > 0 else {
            return "None"
        }
        return Self.formatByteCount(stats.bufferedBytes)
    }

    public var logsTrimmed: Bool {
        stats.droppedBytes > 0
    }

    public init(
        loggingService: LoggingServiceProtocol,
        settingsStore: SettingsStore = .shared
    ) {
        self.loggingService = loggingService
        self.settingsStore = settingsStore
        let cliVModule = loggingService.currentVModule
        let defaultVModule = loggingService.defaultVModule
        self.defaultVModule = defaultVModule
        self.vmoduleMode = settingsStore.diagnosticVModuleMode
        self.customVModuleText = settingsStore.diagnosticCustomVModule

        if settingsStore.diagnosticLoggingEnabled {
            if !cliVModule.isEmpty {
                // Honor CLI --vmodule for this session without overwriting persisted prefs.
                if cliVModule == defaultVModule {
                    self.vmoduleMode = .default
                } else {
                    self.vmoduleMode = .custom
                    self.customVModuleText = cliVModule
                }
                self.enableWithFallback(
                    primary: cliVModule,
                    persistEnabledState: false,
                    syncCustomVModule: false
                )
            } else {
                if self.vmoduleMode == .custom
                    && self.customVModuleText
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty
                {
                    self.customVModuleText = defaultVModule
                    settingsStore.diagnosticCustomVModule = defaultVModule
                }
                let target =
                    self.vmoduleMode == .default
                    ? defaultVModule
                    : self.customVModuleText
                self.enableWithFallback(
                    primary: target,
                    persistEnabledState: false,
                    syncCustomVModule: true
                )
            }
        } else {
            // Do not touch setVModule/setDiagnosticLogging when disabled on launch
            // so any CLI --vmodule flag passed from Terminal is preserved.
            self.isEnabled = false
            self.appliedVModule = cliVModule
        }

        refreshStats()
    }

    public func setEnabled(_ enabled: Bool) {
        if enabled {
            if vmoduleMode == .custom
                && customVModuleText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty
            {
                customVModuleText = defaultVModule
            }
            let target =
                vmoduleMode == .default ? defaultVModule : customVModuleText
            enableWithFallback(
                primary: target,
                persistEnabledState: true,
                syncCustomVModule: true
            )
            refreshStats()
        } else {
            try? loggingService.setDiagnosticLogging(enabled: false, vmodule: "")
            isEnabled = false
            settingsStore.diagnosticLoggingEnabled = false
            appliedVModule = ""
            vmoduleError = nil
            saveError = nil
            refreshStats()
        }
    }

    public func setVModuleMode(_ mode: VModuleMode) {
        vmoduleMode = mode
        settingsStore.diagnosticVModuleMode = mode
        if mode == .custom
            && customVModuleText
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        {
            customVModuleText = defaultVModule
            settingsStore.diagnosticCustomVModule = defaultVModule
        }
        guard isEnabled else {
            vmoduleError = nil
            return
        }
        let target = mode == .default ? defaultVModule : customVModuleText
        do {
            try loggingService.setVModule(target)
            appliedVModule = loggingService.currentVModule
            if mode == .custom {
                customVModuleText = appliedVModule
                settingsStore.diagnosticCustomVModule = appliedVModule
            }
            vmoduleError = nil
        } catch {
            vmoduleError = error.localizedDescription
        }
    }

    public func applyCustomVModule() {
        guard isEnabled else {
            settingsStore.diagnosticCustomVModule = customVModuleText
            vmoduleError = nil
            return
        }
        do {
            try loggingService.setVModule(customVModuleText)
            appliedVModule = loggingService.currentVModule
            customVModuleText = appliedVModule
            settingsStore.diagnosticCustomVModule = appliedVModule
            vmoduleError = nil
        } catch {
            vmoduleError = error.localizedDescription
        }
    }

    public func refreshStats() {
        stats = loggingService.diagnosticLogStats()
    }

    @discardableResult
    public func saveLogs(to url: URL) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }

        let service = loggingService
        let path = url.path
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try service.saveDiagnosticLogs(to: path)
            }.value
            saveError = nil
            refreshStats()
            return true
        } catch {
            saveError = error.localizedDescription
            refreshStats()
            return false
        }
    }

    public static func formatByteCount(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter.string(fromByteCount: Int64(max(0, bytes)))
    }

    private func enableWithFallback(
        primary: String,
        persistEnabledState: Bool,
        syncCustomVModule: Bool
    ) {
        do {
            try loggingService.setDiagnosticLogging(
                enabled: true,
                vmodule: primary
            )
            isEnabled = true
            if persistEnabledState {
                settingsStore.diagnosticLoggingEnabled = true
            }
            appliedVModule = loggingService.currentVModule
            vmoduleError = nil
            if syncCustomVModule && vmoduleMode == .custom {
                customVModuleText = appliedVModule
                settingsStore.diagnosticCustomVModule = appliedVModule
            }
        } catch {
            vmoduleError = error.localizedDescription
            guard primary != defaultVModule else {
                isEnabled = false
                if persistEnabledState {
                    settingsStore.diagnosticLoggingEnabled = false
                }
                return
            }
            do {
                try loggingService.setDiagnosticLogging(
                    enabled: true,
                    vmodule: defaultVModule
                )
                isEnabled = true
                if persistEnabledState {
                    settingsStore.diagnosticLoggingEnabled = true
                }
                appliedVModule = loggingService.currentVModule
            } catch {
                isEnabled = false
                if persistEnabledState {
                    settingsStore.diagnosticLoggingEnabled = false
                }
            }
        }
    }

    private static func canonicalSpacing(_ text: String) -> String {
        text.split(separator: ",", omittingEmptySubsequences: false)
            .map { segment -> String in
                let trimmed = segment.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                guard let equalsIndex = trimmed.lastIndex(of: "=") else {
                    return trimmed
                }
                let pattern = trimmed[..<equalsIndex]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let level = trimmed[trimmed.index(after: equalsIndex)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return "\(pattern)=\(level)"
            }
            .joined(separator: ",")
    }
}

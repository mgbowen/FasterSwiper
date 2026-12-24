import FasterSwiper_Daemon
import FasterSwiper_Views
import Foundation
import XCTest
@testable import FasterSwiper_Core

private final class FakeLoggingService: LoggingServiceProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _defaultVModule: String
    private var _currentVModule: String
    private var _stats: DiagnosticLogStats
    private var _setDiagnosticLoggingCalls: [(enabled: Bool, vmodule: String)] = []
    private var _setVModuleCalls: [String] = []
    private var _saveCalls: [String] = []
    private var _setDiagnosticLoggingError: Error?
    private var _setVModuleError: Error?
    private var _saveError: Error?
    private var _saveBytesWritten: Int = 18_432
    private var _setDiagnosticLoggingHandler: ((Bool, String) throws -> String?)?
    private var _setVModuleHandler: ((String) throws -> String?)?
    private var _saveHandler: ((String) throws -> Void)?

    init(
        defaultVModule: String = "space-state=1,physical-event-handler=1",
        currentVModule: String = "",
        stats: DiagnosticLogStats = DiagnosticLogStats()
    ) {
        self._defaultVModule = defaultVModule
        self._currentVModule = currentVModule
        self._stats = stats
    }

    var defaultVModule: String {
        lock.withLock { _defaultVModule }
    }

    var currentVModule: String {
        lock.withLock { _currentVModule }
    }

    var setDiagnosticLoggingCalls: [(enabled: Bool, vmodule: String)] {
        lock.withLock { _setDiagnosticLoggingCalls }
    }

    var setVModuleCalls: [String] {
        lock.withLock { _setVModuleCalls }
    }

    var saveCalls: [String] {
        lock.withLock { _saveCalls }
    }

    func setStats(_ stats: DiagnosticLogStats) {
        lock.withLock { _stats = stats }
    }

    func setDiagnosticLoggingError(_ error: Error?) {
        lock.withLock { _setDiagnosticLoggingError = error }
    }

    func setVModuleError(_ error: Error?) {
        lock.withLock { _setVModuleError = error }
    }

    func setSaveError(_ error: Error?) {
        lock.withLock { _saveError = error }
    }

    func setSaveBytesWritten(_ bytes: Int) {
        lock.withLock { _saveBytesWritten = bytes }
    }

    func setDiagnosticLoggingHandler(_ handler: ((Bool, String) throws -> String?)?) {
        lock.withLock { _setDiagnosticLoggingHandler = handler }
    }

    func setVModuleHandler(_ handler: ((String) throws -> String?)?) {
        lock.withLock { _setVModuleHandler = handler }
    }

    func setSaveHandler(_ handler: ((String) throws -> Void)?) {
        lock.withLock { _saveHandler = handler }
    }

    func setDiagnosticLogging(enabled: Bool, vmodule: String) throws {
        try lock.withLock {
            _setDiagnosticLoggingCalls.append((enabled: enabled, vmodule: vmodule))
            if let handler = _setDiagnosticLoggingHandler {
                if let normalized = try handler(enabled, vmodule) {
                    _currentVModule = normalized
                    _stats.enabled = enabled
                    return
                }
            }
            if enabled, let error = _setDiagnosticLoggingError {
                throw error
            }
            if enabled {
                _currentVModule = vmodule
                _stats.enabled = true
            } else {
                _currentVModule = ""
                _stats = DiagnosticLogStats()
            }
        }
    }

    func setVModule(_ vmodule: String) throws {
        try lock.withLock {
            _setVModuleCalls.append(vmodule)
            if let handler = _setVModuleHandler {
                if let normalized = try handler(vmodule) {
                    _currentVModule = normalized
                    return
                }
            }
            if let error = _setVModuleError {
                throw error
            }
            _currentVModule = vmodule
        }
    }

    func diagnosticLogStats() -> DiagnosticLogStats {
        lock.withLock { _stats }
    }

    func saveDiagnosticLogs(to path: String) throws -> Int {
        let handler = lock.withLock { () -> ((String) throws -> Void)? in
            _saveCalls.append(path)
            return _saveHandler
        }
        if let handler {
            try handler(path)
        }
        return try lock.withLock {
            if let error = _saveError {
                throw error
            }
            _stats = DiagnosticLogStats(enabled: _stats.enabled)
            return _saveBytesWritten
        }
    }
}

@MainActor
final class LoggingManagerTests: XCTestCase {
    private var testSuiteNames: [String] = []

    override func tearDown() {
        for suiteName in testSuiteNames {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        testSuiteNames.removeAll()
        super.tearDown()
    }

    private func makeSettingsStore() -> SettingsStore {
        let suiteName = "com.mgbowen.FasterSwiper.loggingTests.\(UUID().uuidString)"
        testSuiteNames.append(suiteName)
        let defaults = UserDefaults(suiteName: suiteName)!
        return SettingsStore(userDefaults: defaults, environment: [:])
    }

    func testDefaultOffStatePreservesCLIVModule() {
        let store = makeSettingsStore()
        let service = FakeLoggingService(currentVModule: "axis-adapter=2")

        let manager = LoggingManager(loggingService: service, settingsStore: store)

        XCTAssertFalse(manager.isEnabled)
        XCTAssertFalse(store.diagnosticLoggingEnabled)
        XCTAssertTrue(service.setDiagnosticLoggingCalls.isEmpty)
        XCTAssertTrue(service.setVModuleCalls.isEmpty)
        XCTAssertEqual(service.currentVModule, "axis-adapter=2")
    }

    func testToggleOnPersistsAndEnablesWithDefaultVModule() {
        let store = makeSettingsStore()
        let service = FakeLoggingService()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(30)
        service.setStats(
            DiagnosticLogStats(
                enabled: false,
                bufferedBytes: 2048,
                droppedBytes: 0,
                earliestTimestamp: start,
                latestTimestamp: end
            )
        )

        let manager = LoggingManager(loggingService: service, settingsStore: store)
        manager.setEnabled(true)

        XCTAssertTrue(manager.isEnabled)
        XCTAssertTrue(store.diagnosticLoggingEnabled)
        XCTAssertEqual(service.setDiagnosticLoggingCalls.count, 1)
        XCTAssertEqual(service.setDiagnosticLoggingCalls[0].enabled, true)
        XCTAssertEqual(
            service.setDiagnosticLoggingCalls[0].vmodule,
            service.defaultVModule
        )
        XCTAssertEqual(manager.appliedVModule, service.defaultVModule)
        XCTAssertEqual(manager.stats.bufferedBytes, 2048)
        XCTAssertNil(manager.vmoduleError)
    }

    func testRelaunchRestoresOnStateAndCLIVModuleTakesPrecedence() {
        // Case 1: No CLI --vmodule, persisted custom mode restored.
        let store1 = makeSettingsStore()
        store1.diagnosticLoggingEnabled = true
        store1.diagnosticVModuleMode = .custom
        store1.diagnosticCustomVModule = "space-state=2"
        let service1 = FakeLoggingService(currentVModule: "")

        let manager1 = LoggingManager(loggingService: service1, settingsStore: store1)

        XCTAssertTrue(manager1.isEnabled)
        XCTAssertEqual(manager1.vmoduleMode, .custom)
        XCTAssertEqual(manager1.customVModuleText, "space-state=2")
        XCTAssertEqual(manager1.appliedVModule, "space-state=2")
        XCTAssertEqual(service1.setDiagnosticLoggingCalls.count, 1)
        XCTAssertEqual(service1.setDiagnosticLoggingCalls[0].vmodule, "space-state=2")

        // Case 2: CLI --vmodule overrides persisted preference for this session.
        let store2 = makeSettingsStore()
        store2.diagnosticLoggingEnabled = true
        store2.diagnosticVModuleMode = .default
        let service2 = FakeLoggingService(currentVModule: "swipe-animator=3")

        let manager2 = LoggingManager(loggingService: service2, settingsStore: store2)

        XCTAssertTrue(manager2.isEnabled)
        XCTAssertEqual(manager2.vmoduleMode, .custom)
        XCTAssertEqual(manager2.customVModuleText, "swipe-animator=3")
        XCTAssertEqual(manager2.appliedVModule, "swipe-animator=3")
        XCTAssertEqual(service2.setDiagnosticLoggingCalls[0].vmodule, "swipe-animator=3")
        // Persisted prefs remain untouched for future launches without CLI flag.
        XCTAssertEqual(store2.diagnosticVModuleMode, .default)

        // Case 3: CLI --vmodule matching default reflects .default mode.
        let store3 = makeSettingsStore()
        store3.diagnosticLoggingEnabled = true
        store3.diagnosticVModuleMode = .custom
        store3.diagnosticCustomVModule = "old=1"
        let defaultVM = "space-state=1,physical-event-handler=1"
        let service3 = FakeLoggingService(
            defaultVModule: defaultVM,
            currentVModule: defaultVM
        )

        let manager3 = LoggingManager(loggingService: service3, settingsStore: store3)

        XCTAssertTrue(manager3.isEnabled)
        XCTAssertEqual(manager3.vmoduleMode, .default)
        XCTAssertEqual(manager3.appliedVModule, defaultVM)
    }

    func testRelaunchWithInvalidPersistedCustomFallsBackToDefault() {
        final class SelectiveLoggingService: LoggingServiceProtocol, @unchecked Sendable {
            private let lock = NSLock()
            let defaultVModule = "space-state=1"
            private var _currentVModule = ""
            private var _calls: [(Bool, String)] = []

            var currentVModule: String { lock.withLock { _currentVModule } }
            var calls: [(Bool, String)] { lock.withLock { _calls } }

            func setDiagnosticLogging(enabled: Bool, vmodule: String) throws {
                try lock.withLock {
                    _calls.append((enabled, vmodule))
                    if vmodule == "invalid-syntax" {
                        throw LoggingError.invalidVModule("Invalid vmodule entry")
                    }
                    _currentVModule = vmodule
                }
            }
            func setVModule(_ vmodule: String) throws {}
            func diagnosticLogStats() -> DiagnosticLogStats {
                DiagnosticLogStats(enabled: true)
            }
            func saveDiagnosticLogs(to path: String) throws -> Int { 0 }
        }

        let store = makeSettingsStore()
        store.diagnosticLoggingEnabled = true
        store.diagnosticVModuleMode = .custom
        store.diagnosticCustomVModule = "invalid-syntax"
        let selective = SelectiveLoggingService()

        let manager = LoggingManager(loggingService: selective, settingsStore: store)

        XCTAssertTrue(manager.isEnabled)
        XCTAssertEqual(manager.appliedVModule, selective.defaultVModule)
        XCTAssertNotNil(manager.vmoduleError)
        XCTAssertEqual(selective.calls.count, 2)
        XCTAssertEqual(selective.calls[0].1, "invalid-syntax")
        XCTAssertEqual(selective.calls[1].1, selective.defaultVModule)
    }

    func testToggleOffPersistsFalseDisablesAndClearsTransientState() async {
        let store = makeSettingsStore()
        let service = FakeLoggingService()
        let manager = LoggingManager(loggingService: service, settingsStore: store)

        manager.setEnabled(true)
        service.setSaveError(LoggingError.saveFailed("Disk full"))
        let saved = await manager.saveLogs(to: URL(fileURLWithPath: "/tmp/test.log.gz"))
        XCTAssertFalse(saved)
        XCTAssertNotNil(manager.saveError)

        manager.setEnabled(false)

        XCTAssertFalse(manager.isEnabled)
        XCTAssertFalse(store.diagnosticLoggingEnabled)
        XCTAssertNil(manager.saveError)
        XCTAssertNil(manager.vmoduleError)
        XCTAssertEqual(service.setDiagnosticLoggingCalls.last?.enabled, false)
        XCTAssertEqual(manager.stats.bufferedBytes, 0)
    }

    func testSwitchingModesAndApplyingCustomPreservesBufferWithoutDisabling() {
        let store = makeSettingsStore()
        let service = FakeLoggingService()
        let manager = LoggingManager(loggingService: service, settingsStore: store)

        manager.setEnabled(true)
        XCTAssertEqual(service.setDiagnosticLoggingCalls.count, 1)

        // Switching to custom seeds empty custom text with defaultVModule.
        manager.setVModuleMode(.custom)
        XCTAssertEqual(store.diagnosticVModuleMode, .custom)
        XCTAssertEqual(manager.customVModuleText, service.defaultVModule)
        XCTAssertFalse(manager.hasUnappliedCustomVModule)
        XCTAssertEqual(service.setVModuleCalls.last, service.defaultVModule)

        // Editing custom text marks it unapplied.
        manager.customVModuleText = "space-state=2,axis-adapter=1"
        XCTAssertTrue(manager.hasUnappliedCustomVModule)

        // Failing apply surfaces error and does not persist invalid string.
        service.setVModuleError(LoggingError.invalidVModule("Invalid level"))
        manager.applyCustomVModule()
        XCTAssertEqual(manager.vmoduleError, "Invalid level")
        XCTAssertEqual(store.diagnosticCustomVModule, service.defaultVModule)
        XCTAssertTrue(manager.hasUnappliedCustomVModule)

        // Succeeding apply clears error, updates appliedVModule, and persists.
        service.setVModuleError(nil)
        manager.applyCustomVModule()
        XCTAssertNil(manager.vmoduleError)
        XCTAssertEqual(manager.appliedVModule, "space-state=2,axis-adapter=1")
        XCTAssertEqual(store.diagnosticCustomVModule, "space-state=2,axis-adapter=1")
        XCTAssertFalse(manager.hasUnappliedCustomVModule)

        // Switch back to default.
        manager.setVModuleMode(.default)
        XCTAssertEqual(store.diagnosticVModuleMode, .default)
        XCTAssertEqual(manager.appliedVModule, service.defaultVModule)

        // Never called setDiagnosticLogging(enabled: false, ...).
        XCTAssertFalse(service.setDiagnosticLoggingCalls.contains { !$0.enabled })
    }

    func testSaveLogsClearsBufferAndSurfacesErrors() async {
        let store = makeSettingsStore()
        let service = FakeLoggingService()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(120)
        service.setStats(
            DiagnosticLogStats(
                enabled: true,
                bufferedBytes: 18_432,
                droppedBytes: 1024,
                earliestTimestamp: start,
                latestTimestamp: end
            )
        )
        service.setSaveBytesWritten(18_432)

        let manager = LoggingManager(loggingService: service, settingsStore: store)
        manager.setEnabled(true)

        // Failed save preserves buffered logs and surfaces error.
        service.setSaveError(LoggingError.saveFailed("Disk full"))
        let failedSave = await manager.saveLogs(
            to: URL(fileURLWithPath: "/tmp/fail.log.gz")
        )
        XCTAssertFalse(failedSave)
        XCTAssertEqual(manager.saveError, "Disk full")
        XCTAssertEqual(manager.stats.bufferedBytes, 18_432)

        // Successful save clears error and refreshes cleared buffer stats.
        service.setSaveError(nil)
        let gzURL = URL(fileURLWithPath: "/tmp/FasterSwiper-test.log.gz")
        let succeededSave = await manager.saveLogs(to: gzURL)
        XCTAssertTrue(succeededSave)

        XCTAssertEqual(service.saveCalls.last, gzURL.path)
        XCTAssertNil(manager.saveError)
        XCTAssertTrue(manager.isEnabled)
        XCTAssertEqual(manager.stats.bufferedBytes, 0)
        XCTAssertEqual(manager.stats.droppedBytes, 0)
        XCTAssertNil(manager.stats.earliestTimestamp)
        XCTAssertNil(manager.stats.latestTimestamp)
        XCTAssertEqual(manager.bufferSummary, "None")
    }

    func testBufferSummaryFormatting() {
        let store = makeSettingsStore()
        let service = FakeLoggingService()
        let manager = LoggingManager(loggingService: service, settingsStore: store)

        XCTAssertEqual(manager.bufferSummary, "None")
        XCTAssertFalse(manager.logsTrimmed)

        service.setStats(
            DiagnosticLogStats(
                enabled: true,
                bufferedBytes: 2048,
                droppedBytes: 0
            )
        )
        manager.refreshStats()
        XCTAssertEqual(
            manager.bufferSummary,
            LoggingManager.formatByteCount(2048)
        )
        XCTAssertFalse(manager.bufferSummary.contains("buffered"))
    }

    func testCustomModeSeedPersistsAcrossRelaunch() {
        let store = makeSettingsStore()
        let service = FakeLoggingService()
        let manager = LoggingManager(loggingService: service, settingsStore: store)

        manager.setEnabled(true)
        manager.setVModuleMode(.custom)
        XCTAssertEqual(store.diagnosticCustomVModule, service.defaultVModule)

        let relaunchService = FakeLoggingService(currentVModule: "")
        let relaunched = LoggingManager(
            loggingService: relaunchService,
            settingsStore: store
        )

        XCTAssertTrue(relaunched.isEnabled)
        XCTAssertEqual(relaunched.vmoduleMode, .custom)
        XCTAssertEqual(relaunched.appliedVModule, relaunchService.defaultVModule)
        XCTAssertEqual(relaunched.customVModuleText, relaunchService.defaultVModule)
    }

    func testInvalidCustomToggleOffThenOnFallsBackWithoutLockout() {
        let store = makeSettingsStore()
        let service = FakeLoggingService()
        service.setDiagnosticLoggingHandler { enabled, vmodule in
            if enabled && vmodule == "invalid-syntax" {
                throw LoggingError.invalidVModule("Invalid vmodule entry")
            }
            return nil
        }

        let manager = LoggingManager(loggingService: service, settingsStore: store)
        manager.setEnabled(true)
        manager.setVModuleMode(.custom)
        manager.customVModuleText = "invalid-syntax"

        manager.setEnabled(false)
        XCTAssertFalse(manager.isEnabled)

        manager.setEnabled(true)
        XCTAssertTrue(manager.isEnabled)
        XCTAssertTrue(store.diagnosticLoggingEnabled)
        XCTAssertEqual(manager.appliedVModule, service.defaultVModule)
        XCTAssertNotNil(manager.vmoduleError)
        XCTAssertEqual(manager.customVModuleText, "invalid-syntax")
        XCTAssertTrue(manager.hasUnappliedCustomVModule)

        // User can recover by fixing the custom string and applying.
        manager.customVModuleText = "space-state=2"
        manager.applyCustomVModule()
        XCTAssertNil(manager.vmoduleError)
        XCTAssertEqual(manager.appliedVModule, "space-state=2")
        XCTAssertEqual(store.diagnosticCustomVModule, "space-state=2")
        XCTAssertFalse(manager.hasUnappliedCustomVModule)
    }

    func testApplyCustomNormalizesNonCanonicalInteger() {
        let store = makeSettingsStore()
        let service = FakeLoggingService()
        service.setVModuleHandler { vmodule in
            if vmodule == "space-state=+1" {
                return "space-state=1"
            }
            return nil
        }

        let manager = LoggingManager(loggingService: service, settingsStore: store)
        manager.setEnabled(true)
        manager.setVModuleMode(.custom)
        manager.customVModuleText = "space-state=+1"
        XCTAssertTrue(manager.hasUnappliedCustomVModule)

        manager.applyCustomVModule()

        XCTAssertNil(manager.vmoduleError)
        XCTAssertEqual(manager.appliedVModule, "space-state=1")
        XCTAssertEqual(manager.customVModuleText, "space-state=1")
        XCTAssertEqual(store.diagnosticCustomVModule, "space-state=1")
        XCTAssertFalse(manager.hasUnappliedCustomVModule)
    }

    func testFormatByteCountUsesBinaryMemoryUnits() {
        XCTAssertEqual(LoggingManager.formatByteCount(10 * 1024 * 1024), "10 MB")
    }

    func testSaveLogsRunsOffMainThreadAndGuardsReentrancy() async {
        final class SaveProbe: @unchecked Sendable {
            private let lock = NSLock()
            let releaseSemaphore = DispatchSemaphore(value: 0)
            private var ranOnMainThread: Bool?
            private var enteredContinuation: CheckedContinuation<Void, Never>?

            func setContinuation(_ continuation: CheckedContinuation<Void, Never>) {
                lock.withLock { enteredContinuation = continuation }
            }

            func recordEntryAndWait() {
                let isMain = Thread.isMainThread
                let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    ranOnMainThread = isMain
                    let cont = enteredContinuation
                    enteredContinuation = nil
                    return cont
                }
                continuation?.resume()
                releaseSemaphore.wait()
            }

            var didRunOnMainThread: Bool? {
                lock.withLock { ranOnMainThread }
            }
        }

        let store = makeSettingsStore()
        let service = FakeLoggingService()
        let manager = LoggingManager(loggingService: service, settingsStore: store)
        manager.setEnabled(true)

        let probe = SaveProbe()
        service.setSaveHandler { _ in
            probe.recordEntryAndWait()
        }

        var firstTask: Task<Bool, Never>?
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            probe.setContinuation(continuation)
            firstTask = Task { @MainActor in
                await manager.saveLogs(to: URL(fileURLWithPath: "/tmp/first.log.gz"))
            }
        }

        XCTAssertTrue(manager.isSaving)
        XCTAssertEqual(probe.didRunOnMainThread, false)

        // Concurrent second save must be rejected immediately.
        let secondResult = await manager.saveLogs(
            to: URL(fileURLWithPath: "/tmp/second.log.gz")
        )
        XCTAssertFalse(secondResult)

        probe.releaseSemaphore.signal()
        let firstResult = await firstTask?.value

        XCTAssertEqual(firstResult, true)
        XCTAssertFalse(manager.isSaving)
        XCTAssertNil(manager.saveError)
        XCTAssertEqual(service.saveCalls, ["/tmp/first.log.gz"])
    }
}

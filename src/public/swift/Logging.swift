import FasterSwiper_CApi
import Foundation

public struct DiagnosticLogStats: Equatable, Sendable {
    public var enabled: Bool
    public var bufferedBytes: Int
    public var droppedBytes: Int
    public var earliestTimestamp: Date?
    public var latestTimestamp: Date?

    public init(
        enabled: Bool = false,
        bufferedBytes: Int = 0,
        droppedBytes: Int = 0,
        earliestTimestamp: Date? = nil,
        latestTimestamp: Date? = nil
    ) {
        self.enabled = enabled
        self.bufferedBytes = bufferedBytes
        self.droppedBytes = droppedBytes
        self.earliestTimestamp = earliestTimestamp
        self.latestTimestamp = latestTimestamp
    }
}

public enum LoggingError: LocalizedError, Equatable, Sendable {
    case invalidVModule(String)
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidVModule(let message), .saveFailed(let message):
            return message
        }
    }
}

public protocol LoggingServiceProtocol: Sendable {
    var defaultVModule: String { get }
    var currentVModule: String { get }
    func setDiagnosticLogging(enabled: Bool, vmodule: String) throws
    func setVModule(_ vmodule: String) throws
    func diagnosticLogStats() -> DiagnosticLogStats
    func saveDiagnosticLogs(to path: String) throws -> Int
}

public final class LoggingService: LoggingServiceProtocol {
    public init() {}

    public var defaultVModule: String {
        guard let ptr = FS_GetDefaultVModule() else {
            return ""
        }
        return String(cString: ptr)
    }

    public var currentVModule: String {
        readFSStringBuffer { buffer, length in
            FS_GetVModule(buffer, length)
        } ?? ""
    }

    public func setDiagnosticLogging(enabled: Bool, vmodule: String) throws {
        let ok = vmodule.withCString { cVModule in
            FS_SetDiagnosticLogging(enabled, cVModule)
        }
        if !ok {
            let message = fsLastErrorMessage()
            throw LoggingError.invalidVModule(
                message.isEmpty
                    ? "Failed to update diagnostic logging." : message
            )
        }
    }

    public func setVModule(_ vmodule: String) throws {
        let ok = vmodule.withCString { cVModule in
            FS_SetVModule(cVModule)
        }
        if !ok {
            let message = fsLastErrorMessage()
            throw LoggingError.invalidVModule(
                message.isEmpty ? "Failed to update vmodule." : message
            )
        }
    }

    public func diagnosticLogStats() -> DiagnosticLogStats {
        var raw = FS_DiagnosticLogStats()
        FS_GetDiagnosticLogStats(&raw)

        let earliest: Date? =
            raw.has_timestamps
            ? Date(
                timeIntervalSince1970: Double(raw.earliest_unix_nanos)
                    / 1_000_000_000.0
            )
            : nil
        let latest: Date? =
            raw.has_timestamps
            ? Date(
                timeIntervalSince1970: Double(raw.latest_unix_nanos)
                    / 1_000_000_000.0
            )
            : nil

        return DiagnosticLogStats(
            enabled: raw.enabled,
            bufferedBytes: Int(raw.buffered_bytes),
            droppedBytes: Int(raw.dropped_bytes),
            earliestTimestamp: earliest,
            latestTimestamp: latest
        )
    }

    public func saveDiagnosticLogs(to path: String) throws -> Int {
        var bytesWritten: Int = 0
        let ok = path.withCString { cPath in
            FS_SaveDiagnosticLogs(cPath, &bytesWritten)
        }
        if !ok {
            let message = fsLastErrorMessage()
            throw LoggingError.saveFailed(
                message.isEmpty
                    ? "Failed to save diagnostic logs." : message
            )
        }
        return bytesWritten
    }
}

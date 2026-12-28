import CxxStdlib
import FasterSwiper_LoggingConfig
import FasterSwiper_SwiftInterop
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
        String(fasterswiper.kDefaultVModule)
    }

    public var currentVModule: String {
        String(fasterswiper.GetVModule())
    }

    public func setDiagnosticLogging(enabled: Bool, vmodule: String) throws {
        let status = withCppStringView(vmodule) { sv in
            fasterswiper.SetDiagnosticLogging(enabled, sv)
        }
        guard status.ok() else {
            let message = String(status.message())
            throw LoggingError.invalidVModule(
                message.isEmpty
                    ? "Failed to update diagnostic logging." : message
            )
        }
    }

    public func setVModule(_ vmodule: String) throws {
        let status = withCppStringView(vmodule) { sv in
            fasterswiper.SetVModule(sv)
        }
        guard status.ok() else {
            let message = String(status.message())
            throw LoggingError.invalidVModule(
                message.isEmpty ? "Failed to update vmodule." : message
            )
        }
    }

    public func diagnosticLogStats() -> DiagnosticLogStats {
        let raw = fasterswiper.GetDiagnosticLogStats()

        let earliest: Date? = raw.earliest_timestamp.value.map {
            Date(
                timeIntervalSince1970: Double(absl.ToUnixNanos($0))
                    / 1_000_000_000.0
            )
        }
        let latest: Date? = raw.latest_timestamp.value.map {
            Date(
                timeIntervalSince1970: Double(absl.ToUnixNanos($0))
                    / 1_000_000_000.0
            )
        }

        return DiagnosticLogStats(
            enabled: raw.enabled,
            bufferedBytes: Int(raw.buffered_bytes),
            droppedBytes: Int(raw.dropped_bytes),
            earliestTimestamp: earliest,
            latestTimestamp: latest
        )
    }

    public func saveDiagnosticLogs(to path: String) throws -> Int {
        let result = withCppStringView(path) { sv in
            fasterswiper.SaveDiagnosticLogs(sv)
        }
        guard result.ok() else {
            let message = String(fasterswiper.GetStatus(result).message())
            throw LoggingError.saveFailed(
                message.isEmpty
                    ? "Failed to save diagnostic logs." : message
            )
        }
        return Int(result.value().pointee)
    }
}

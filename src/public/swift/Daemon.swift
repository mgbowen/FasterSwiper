import CxxStdlib
import FasterSwiper_Cpp
import FasterSwiper_Proto
import FasterSwiper_SwiftInterop
import FasterSwiper_Version
import Foundation
import Observation

public enum DaemonError: LocalizedError, Equatable, Sendable {
    case genericError(String)
    case sapoPermissionDenied
    case sapoPermissionPerAppOnly

    public var errorDescription: String? {
        switch self {
        case .genericError(let message):
            return message.isEmpty ? "Failed to start FasterSwiper." : message
        case .sapoPermissionDenied:
            return "Required permissions denied."
        case .sapoPermissionPerAppOnly:
            return "Full System & App Protection Override required."
        }
    }
}

public protocol DaemonProtocol: AnyObject, Observable {
    var version: VersionInfo { get }
    var isRunning: Bool { get }

    func start(options: DaemonOptions) throws
    func stop()
}

public struct VersionInfo {
    public var version: String?
    public var gitHash: String
    public var isDirty: Bool
}

@Observable
public class Daemon: DaemonProtocol {
    public var version: VersionInfo

    public var isRunning: Bool {
        return nativeDaemon != nil
    }

    private var nativeDaemon: fasterswiper.Daemon?

    public init() {
        fasterswiper.Init(CommandLine.argc, CommandLine.unsafeArgv)

        version = VersionInfo(
            version: fasterswiper.kVersion.value.map { String($0) },
            gitHash: String(fasterswiper.kGitCommitHash),
            isDirty: fasterswiper.kGitIsDirty
        )
    }

    public func start(options: DaemonOptions) throws {
        stop()

        try ensureSapoPermissions(
            SapoPermissions.currentStatus(prompt: true)
        )

        let serialized = try options.serializedData()
        let created = withCppStringView(serialized) { sv in
            fasterswiper.Daemon.Create(sv)
        }

        guard created.ok() else {
            let createError = String(fasterswiper.GetStatus(created).message())
            try ensureSapoPermissions(
                SapoPermissions.currentStatus(prompt: false)
            )
            throw DaemonError.genericError(createError)
        }

        var pending = created.value().pointee
        let startStatus = pending.Start()
        guard startStatus.ok() else {
            throw DaemonError.genericError(String(startStatus.message()))
        }

        nativeDaemon = pending
    }

    public func stop() {
        guard var daemon = nativeDaemon else { return }
        _ = daemon.Stop()
        nativeDaemon = nil
    }

    deinit {
        stop()
    }

    private func ensureSapoPermissions(
        _ status: SapoPermissionStatus
    ) throws {
        switch status {
        case .granted:
            return
        case .perAppOnly:
            throw DaemonError.sapoPermissionPerAppOnly
        case .denied:
            throw DaemonError.sapoPermissionDenied
        }
    }
}

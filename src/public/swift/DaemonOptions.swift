import FasterSwiper_CApi
import FasterSwiper_Proto
import Foundation

public typealias DaemonOptions = Fasterswiper_Proto_DaemonOptions

enum DaemonOptionsError: LocalizedError {
    case loadFailed(String)
    case saveFailed(String)
    case noOwnedPointer
    case hydrateFailed(String)

    var errorDescription: String? {
        switch self {
        case .loadFailed(let message):
            return message.isEmpty
                ? "Failed to load DaemonOptions." : message
        case .saveFailed(let message):
            return message.isEmpty
                ? "Failed to save DaemonOptions." : message
        case .noOwnedPointer:
            return "DaemonOptions does not own a native pointer."
        case .hydrateFailed(let message):
            return message.isEmpty
                ? "Failed to hydrate DaemonOptions." : message
        }
    }
}

extension DaemonOptions {
    public static let `default`: DaemonOptions = {
        var opaquePtr: OpaquePointer? = nil
        guard FS_LoadDefaultDaemonOptions(&opaquePtr),
            let unwrappedOpaquePtr = opaquePtr
        else {
            let message = fsLastErrorMessage()
            preconditionFailure(
                message.isEmpty
                    ? "Failed to load default DaemonOptions"
                    : "Failed to load default DaemonOptions: \(message)"
            )
        }

        let wrapper = OpaqueDaemonOptions(borrowing: unwrappedOpaquePtr)
        return try! wrapper.toDaemonOptions()
    }()
}

public func hydrateDaemonOptions(from serializedData: Data?) throws
    -> DaemonOptions
{
    guard let serializedData else {
        return .default
    }

    let opaqueDaemonOptions = try OpaqueDaemonOptions(
        serializedData: serializedData
    )
    try opaqueDaemonOptions.hydrate()
    return try opaqueDaemonOptions.toDaemonOptions()
}

private func getDaemonOptions(from ptr: OpaquePointer) throws -> DaemonOptions {
    guard
        let optionsBinaryProto = readFSDataBuffer({ buffer, length in
            FS_SaveDaemonOptionsToBinaryProto(ptr, buffer, length)
        })
    else {
        throw DaemonOptionsError.saveFailed(fsLastErrorMessage())
    }

    return try DaemonOptions(serializedBytes: optionsBinaryProto)
}

class OpaqueDaemonOptions {
    private var ptr: OpaquePointer?

    init(serializedData: Data) throws {
        var maybePtr: OpaquePointer? = nil

        let loadSucceeded: Bool
        if serializedData.isEmpty {
            loadSucceeded = FS_LoadDaemonOptionsFromBinaryProto(
                nil,
                0,
                &maybePtr
            )
        } else {
            loadSucceeded = serializedData.withUnsafeBytes {
                guard let baseAddress = $0.baseAddress else { return false }
                return FS_LoadDaemonOptionsFromBinaryProto(
                    baseAddress.assumingMemoryBound(to: Int8.self),
                    Int($0.count),
                    &maybePtr
                )
            }
        }

        guard loadSucceeded, let unwrappedPtr = maybePtr else {
            throw DaemonOptionsError.loadFailed(fsLastErrorMessage())
        }

        self.ptr = unwrappedPtr
    }

    init(borrowing ptr: OpaquePointer) {
        self.ptr = ptr
    }

    deinit {
        if ptr != nil {
            FS_DestroyDaemonOptions(ptr)
        }
    }

    func get() throws -> OpaquePointer {
        guard let unwrappedPtr = ptr else {
            throw DaemonOptionsError.noOwnedPointer
        }

        return unwrappedPtr
    }

    func release() throws -> OpaquePointer {
        let releasedPtr = try get()
        ptr = nil
        return releasedPtr
    }

    func toDaemonOptions() throws -> DaemonOptions {
        return try getDaemonOptions(from: try get())
    }

    func hydrate() throws {
        guard FS_HydrateDaemonOptions(try get()) else {
            throw DaemonOptionsError.hydrateFailed(fsLastErrorMessage())
        }
    }
}

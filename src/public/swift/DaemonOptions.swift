import CxxStdlib
import FasterSwiper_Cpp
import FasterSwiper_Proto
import FasterSwiper_SwiftInterop
import Foundation

public typealias DaemonOptions = Fasterswiper_Proto_DaemonOptions

enum DaemonOptionsError: LocalizedError {
    case hydrateFailed(String)

    var errorDescription: String? {
        switch self {
        case .hydrateFailed(let message):
            return message.isEmpty
                ? "Failed to hydrate DaemonOptions." : message
        }
    }
}

extension DaemonOptions {
    public static let `default`: DaemonOptions = {
        let bytes = dataFromCppString(fasterswiper.DefaultDaemonOptionsProto())
        return try! DaemonOptions(serializedBytes: bytes)
    }()
}

public func hydrateDaemonOptions(from serializedData: Data?) throws
    -> DaemonOptions
{
    guard let serializedData else {
        return .default
    }

    let result = withCppStringView(serializedData) { sv in
        fasterswiper.HydrateDaemonOptionsProto(sv)
    }
    guard result.ok() else {
        throw DaemonOptionsError.hydrateFailed(
            String(fasterswiper.GetStatus(result).message())
        )
    }

    let hydratedBytes = dataFromCppString(result.value().pointee)
    return try DaemonOptions(serializedBytes: hydratedBytes)
}

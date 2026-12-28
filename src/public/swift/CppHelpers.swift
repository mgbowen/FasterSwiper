import CxxStdlib
import Foundation

internal func withCppStringView<R>(
    _ string: String,
    _ body: (std.string_view) throws -> R
) rethrows -> R {
    var copy = string
    return try copy.withUTF8 { buf in
        let ptr = UnsafeRawPointer(buf.baseAddress)?
            .assumingMemoryBound(to: CChar.self)
        return try body(std.string_view(ptr, buf.count))
    }
}

internal func withCppStringView<R>(
    _ data: Data,
    _ body: (std.string_view) throws -> R
) rethrows -> R {
    if data.isEmpty {
        return try body(std.string_view())
    }
    return try data.withUnsafeBytes { raw in
        let ptr = raw.baseAddress?.assumingMemoryBound(to: CChar.self)
        return try body(std.string_view(ptr, raw.count))
    }
}

internal func dataFromCppString(_ str: std.string) -> Data {
    guard str.size() > 0, let base = str.__dataUnsafe() else {
        return Data()
    }
    return Data(bytes: base, count: str.size())
}

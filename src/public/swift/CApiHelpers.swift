import FasterSwiper_CApi
import Foundation

internal func readFSDataBuffer(
    _ getter: (UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?) ->
        Bool
) -> Data? {
    var length = 0
    guard getter(nil, &length) else { return nil }

    for _ in 0..<3 {
        if length == 0 {
            return Data()
        }
        var buffer = Data(count: length)
        var actualLength = length
        let succeeded = buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress else {
                return false
            }
            return getter(
                baseAddress.assumingMemoryBound(to: CChar.self),
                &actualLength
            )
        }
        if succeeded {
            return buffer.prefix(actualLength)
        }
        if actualLength <= length {
            return nil
        }
        length = actualLength
    }

    return nil
}

internal func readFSStringBuffer(
    _ getter: (UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?) ->
        Bool
) -> String? {
    guard let data = readFSDataBuffer(getter) else { return nil }
    return String(decoding: data, as: UTF8.self)
}

internal func fsLastErrorMessage() -> String {
    readFSStringBuffer { buffer, length in
        FS_GetLastError(buffer, length)
    } ?? ""
}

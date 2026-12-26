import Foundation
import ProcessKit

extension Output {
    var lines: [String] { stdout.texts(endingWith: 0x0A) }
}

extension Data {
    /// Splits what git wrote with `-z`, where each text ends with a 0, or into lines. What's behind the last end counts as well, unless it's empty.
    /// `split` would look at every byte by itself, and there can be millions.
    func texts(endingWith end: UInt8 = 0) -> [String] {
        withUnsafeBytes { bytes in bytes.pieces(endingWith: end).map { String(decoding: $0, as: UTF8.self) } }
    }

    var lineCount: Int { breakCount + (last ?? 0x0A == 0x0A ? 0 : 1) }
    var breakCount: Int { withUnsafeBytes { bytes in bytes.count { $0 == 0x0A } } }
    /// The way git tells: text never has a 0.
    var isText: Bool { withUnsafeBytes { bytes in bytes.baseAddress.map { memchr($0, 0, bytes.count) == nil } ?? true } }
}

extension UnsafeRawBufferPointer {
    func pieces(endingWith end: UInt8) -> [UnsafeRawBufferPointer] {
        guard let base = baseAddress else { return [] }
        var pieces: [UnsafeRawBufferPointer] = [], start = 0
        while start < count {
            let next = memchr(base + start, Int32(end), count - start).map { base.distance(to: $0) } ?? count
            pieces.append(UnsafeRawBufferPointer(start: base + start, count: next - start))
            start = next + 1
        }
        return pieces
    }
}

import Foundation

/// A number made from everything that was read. It is the same in every launch, unlike Swift's own hashes.
struct Fingerprint {
    private var state: UInt64 = 0xcbf2_9ce4_8422_2325

    private mutating func add(byte: UInt8) { state = (state ^ UInt64(byte)) &* 0x100_0000_01b3 }

    mutating func add(_ text: String?) {
        guard let text else { return add(byte: 0xFE) }
        for byte in text.utf8 { add(byte: byte) }
        // Never part of a text, so "ab" and "c" isn't the same as "a" and "bc".
        add(byte: 0xFF)
    }
    mutating func add(_ number: Int) { withUnsafeBytes(of: number.littleEndian) { $0.forEach { add(byte: $0) } } }
    mutating func add(_ facts: FileFacts?) {
        add(facts?.size ?? -1)
        add(facts.map { Int(($0.modified.timeIntervalSince1970 * 1_000_000).rounded()) } ?? -1)
    }

    var number: Int { Int(bitPattern: UInt(state)) }
    var text: String { String(state, radix: 16) }
}

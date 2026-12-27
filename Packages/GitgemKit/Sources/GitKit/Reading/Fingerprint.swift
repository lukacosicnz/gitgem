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
        guard let facts else { return add(-1) }
        let micros = (facts.modified.timeIntervalSince1970 * 1_000_000).rounded()
        if micros.isFinite, micros >= -9e18, micros <= 9e18 {
            add(Int(micros))
        } else {
            add(Int(bitPattern: UInt(facts.modified.timeIntervalSince1970.bitPattern)))
        }
    }

    var number: Int { Int(bitPattern: UInt(state)) }
    var text: String { String(state, radix: 16) }
}

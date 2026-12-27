import Foundation

/// A line of a log, looked at as bytes. There are gigabytes of them, and decoding the JSON would take minutes.
///
/// Searching for a key with its quotes only ever finds a key: in text that was said, quotes have a backslash before them.
struct LogLine {
    private let start: UnsafeRawPointer
    let count: Int

    init(_ start: UnsafeRawPointer, count: Int) {
        self.start = start
        self.count = count
    }

    func has(_ text: StaticString, at offset: Int) -> Bool { offset >= 0 && offset + text.utf8CodeUnitCount <= count && memcmp(start + offset, text.utf8Start, text.utf8CodeUnitCount) == 0 }
    func hasPrefix(_ text: StaticString) -> Bool { has(text, at: 0) }

    /// Where the first `text` between two places ends. For `"cwd":"` that is where the value begins.
    func first(_ text: StaticString, from lower: Int = 0, to upper: Int = .max) -> Int? {
        let lower = max(lower, 0), upper = min(upper, count)
        guard lower < upper, let found = memmem(start + lower, upper - lower, text.utf8Start, text.utf8CodeUnitCount) else { return nil }
        return UnsafeRawPointer(found) - start + text.utf8CodeUnitCount
    }

    func last(_ text: StaticString, from lower: Int) -> Int? {
        var last: Int?, next = lower
        while let found = first(text, from: next) {
            last = found
            next = found
        }
        return last
    }

    /// The string that begins at this place, up to its closing quote.
    func string(at offset: Int) -> String? {
        guard offset >= 0, offset <= count else { return nil }
        var next = offset
        while let after = first("\"", from: next) {
            next = after
            let text = UnsafeRawBufferPointer(start: start + offset, count: after - 1 - offset)
            // A quote behind an odd number of backslashes is part of the text.
            guard text.reversed().prefix(while: { $0 == UInt8(ascii: "\\") }).count.isMultiple(of: 2) else { continue }
            let string = String(decoding: text, as: UTF8.self)
            return string.contains("\\") ? JSON.decode(String.self, "\"" + string + "\"") : string
        }
        return nil
    }

    /// The whole line. Only for the few that are short or come once.
    func decode<Value: Decodable>(_ type: Value.Type) -> Value? { try? JSONDecoder().decode(type, from: Data(bytes: start, count: count)) }

    /// Seconds since 1970 for "2026-12-26T14:50:36.102Z" (or with a numeric timezone offset). A formatter would take longer than everything else together.
    func time(at offset: Int) -> Double? {
        guard offset >= 0, offset + 20 <= count else { return nil }
        func byte(_ at: Int) -> UInt8 { start.load(fromByteOffset: offset + at, as: UInt8.self) }
        guard byte(4) == 0x2D, byte(7) == 0x2D, byte(10) == 0x54 || byte(10) == 0x74, byte(13) == 0x3A, byte(16) == 0x3A else { return nil }
        func number(_ from: Int, _ digits: Int) -> Int {
            var value = 0
            for index in from..<from + digits {
                let digit = Int(byte(index)) - 48
                guard 0...9 ~= digit else { return .min / 2 }
                value = value * 10 + digit
            }
            return value
        }
        let year = number(0, 4), month = number(5, 2), day = number(8, 2), hour = number(11, 2), minute = number(14, 2), second = number(17, 2)
        guard year > 0, 1...12 ~= month, 1...31 ~= day, 0...23 ~= hour, 0...59 ~= minute, 0...60 ~= second else { return nil }
        var cursor = 19
        if offset + cursor < count, byte(cursor) == 0x2E {
            cursor += 1
            let digitsStart = cursor
            while offset + cursor < count, 48...57 ~= byte(cursor) { cursor += 1 }
            guard cursor > digitsStart else { return nil }
        }
        guard offset + cursor < count else { return nil }
        let zone: Int
        switch byte(cursor) {
        case 0x5A, 0x7A:
            zone = 0
        case 0x2B, 0x2D:
            let sign = byte(cursor) == 0x2B ? 1 : -1
            let hasColon = offset + cursor + 5 < count && byte(cursor + 3) == 0x3A
            let needed = hasColon ? 6 : 5
            guard offset + cursor + needed <= count else { return nil }
            let tzHour = number(cursor + 1, 2), tzMinute = number(cursor + (hasColon ? 4 : 3), 2)
            guard 0...23 ~= tzHour, 0...59 ~= tzMinute else { return nil }
            zone = sign * (tzHour * 3600 + tzMinute * 60)
        default:
            return nil
        }
        // Days since 1970, with years that begin in March, so that the leap day comes last.
        let shifted = month > 2 ? year : year - 1, era = shifted / 400, yearOfEra = shifted - era * 400
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        return Double((era * 146_097 + dayOfEra - 719_468) * 86_400 + hour * 3600 + minute * 60 + second - zone)
    }
}

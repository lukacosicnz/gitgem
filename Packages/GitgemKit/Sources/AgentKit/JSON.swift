import Foundation

/// Finds JSON in what tools write.
enum JSON {
    static func decode<Value: Decodable>(_ type: Value.Type, _ text: some StringProtocol) -> Value? { try? JSONDecoder().decode(type, from: Data(text.utf8)) }

    /// The answer in what a model said, which may have put words or a code fence around it. The last one counts, because models think aloud first.
    static func answer<Value: Decodable>(_ type: Value.Type, in text: String) -> Value? {
        decode(type, text) ?? findAnswer(type, in: text[...], depth: 0)
    }

    private static func findAnswer<Value: Decodable>(_ type: Value.Type, in text: Substring, depth: Int) -> Value? {
        for object in objects(in: text).reversed() {
            if let value = decode(type, object) { return value }
            if depth < 4, let inner = findAnswer(type, in: object.dropFirst().dropLast(), depth: depth + 1) { return inner }
        }
        return nil
    }

    /// Every complete object that isn't inside of another one.
    static func objects(in text: some StringProtocol) -> [Substring] {
        let text = Substring(text)
        let bytes = text.utf8
        var found: [Substring] = [], start = bytes.startIndex, unclosed = 0
        // Braces in prose never close. Trying from each of them would take forever in a long text.
        while unclosed < 50, let open = bytes[start...].firstIndex(of: UInt8(ascii: "{")) {
            var depth = 0, isInString = false, isEscaped = false, sawClose = false, end: String.Index?
            for index in bytes[open...].indices {
                let byte = bytes[index]
                if byte == UInt8(ascii: "}") { sawClose = true }
                switch byte {
                case _ where isEscaped: isEscaped = false
                case UInt8(ascii: "\\") where isInString: isEscaped = true
                case UInt8(ascii: "\""): isInString.toggle()
                case UInt8(ascii: "{") where !isInString: depth += 1
                case UInt8(ascii: "}") where !isInString:
                    depth -= 1
                    if depth == 0 { end = bytes.index(after: index) }
                default: break
                }
                if end != nil { break }
            }
            if let end {
                found.append(text[open..<end])
                start = end
            } else {
                if !sawClose { break }
                unclosed += 1
                start = bytes.index(after: open)
            }
        }
        return found
    }

    /// One value of an object, as JSON again. For something that only the one who asked for it knows how to decode.
    static func value(_ key: String, of object: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(object.utf8)) as? [String: Any], let value = object[key], !(value is NSNull) else { return nil }
        return (try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// What an API's error says: `{"error":{"message":"…"}}` in its many forms.
    static func message(in text: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        for key in ["error", "message", "detail", "result"] {
            switch object[key] {
            case let text as String where !text.isEmpty: return text
            case let inner as [String: Any]: if let text = inner["message"] as? String, !text.isEmpty { return text }
            default: break
            }
        }
        return nil
    }
}

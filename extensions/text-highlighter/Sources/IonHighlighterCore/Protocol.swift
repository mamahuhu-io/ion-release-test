import Foundation

public enum ProtocolFailure: Error { case invalid }
public enum Limits {
    public static let text = 512 * 1024
    public static let request = 4 * 1024 * 1024
    public static let response = 8 * 1024 * 1024
    public static let spans = 40_000
}
public struct HighlightRequest: Decodable, Sendable {
    public let `protocol`: Int
    public let id: String
    public let operation: String
    public let language: String
    public let filename: String
    public let text: String
    public let budget_ms: Int

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= Limits.request else { throw ProtocolFailure.invalid }
        var scanner = StrictJSON(bytes: Array(data))
        try scanner.validate()
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(value.keys) == Set(["protocol", "id", "operation", "language", "filename", "text", "budget_ms"]) else { throw ProtocolFailure.invalid }
        let result = try JSONDecoder().decode(Self.self, from: data)
        guard result.protocol == 1, result.operation == "highlight", token(result.id, maximum: 128),
              token(result.language), basename(result.filename), (1...500).contains(result.budget_ms),
              !result.text.utf8.contains(13), result.text.utf8.count <= Limits.text else { throw ProtocolFailure.invalid }
        return result
    }
}
public func token(_ value: String, maximum: Int = 64) -> Bool {
    !value.isEmpty && value.utf8.count <= maximum && value.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
    }
}
public func basename(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 255 && value != "." && value != ".." &&
    !value.contains("/") && !value.contains("\\") && value.rangeOfCharacter(from: .controlCharacters) == nil
}
public struct Span: Encodable, Equatable, Sendable {
    public let start: Int
    public var end: Int
    public let role: String
}
public struct HighlightResponse: Encodable, Sendable {
    public let `protocol` = 1
    public let id: String
    public let status: String
    public let language: String?
    public let spans: [Span]
    public init(id: String, status: String, language: String? = nil, spans: [Span] = []) {
        self.id = id; self.status = status; self.language = language; self.spans = spans
    }
    enum CodingKeys: String, CodingKey { case `protocol`, id, status, language, spans }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(`protocol`, forKey: .protocol)
        try container.encode(id, forKey: .id)
        try container.encode(status, forKey: .status)
        // v1 requires the key even when there is no selected language.
        if let language { try container.encode(language, forKey: .language) } else { try container.encodeNil(forKey: .language) }
        try container.encode(spans, forKey: .spans)
    }
}
public func wire<T: Encodable>(_ value: T, limit: Int = Limits.response) throws -> Data {
    let data = try JSONEncoder().encode(value)
    guard data.count <= limit else { throw ProtocolFailure.invalid }
    return data + Data([10])
}

// Same defensive wire scanner as the Ion host: reject duplicates before Foundation decoding.
private struct StrictJSON {
    let bytes: [UInt8]
    var index = 0
    var nodes = 0
    mutating func validate() throws {
        guard String(bytes: bytes, encoding: .utf8) != nil else { throw ProtocolFailure.invalid }
        try value(depth: 0); space()
        guard index == bytes.count else { throw ProtocolFailure.invalid }
    }
    mutating func space() { while index < bytes.count && [9, 10, 13, 32].contains(bytes[index]) { index += 1 } }
    mutating func consume(_ byte: UInt8) throws { space(); guard index < bytes.count, bytes[index] == byte else { throw ProtocolFailure.invalid }; index += 1 }
    mutating func string() throws -> String {
        space(); let start = index; try consume(34)
        while index < bytes.count {
            let byte = bytes[index]; index += 1
            if byte == 34 { return try JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) }
            if byte == 92 { guard index < bytes.count else { throw ProtocolFailure.invalid }; index += 1 }
        }
        throw ProtocolFailure.invalid
    }
    mutating func value(depth: Int) throws {
        try Task.checkCancellation(); space()
        nodes += 1
        guard depth < 32, nodes <= 200_000, index < bytes.count else { throw ProtocolFailure.invalid }
        switch bytes[index] {
        case 123:
            index += 1; space(); var keys = Set<String>()
            if index < bytes.count && bytes[index] == 125 { index += 1; return }
            while true {
                let key = try string(); guard key.utf8.count <= 128, keys.count < 16, keys.insert(key).inserted else { throw ProtocolFailure.invalid }
                try consume(58); try value(depth: depth + 1); space()
                if index < bytes.count && bytes[index] == 125 { index += 1; return }; try consume(44)
            }
        case 91:
            index += 1; space(); var count = 0
            if index < bytes.count && bytes[index] == 93 { index += 1; return }
            while true { count += 1; guard count <= 40_000 else { throw ProtocolFailure.invalid }; try value(depth: depth + 1); space(); if index < bytes.count && bytes[index] == 93 { index += 1; return }; try consume(44) }
        case 34: _ = try string()
        default:
            let start = index
            while index < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[index]) { index += 1 }
            guard index > start else { throw ProtocolFailure.invalid }
            guard let raw = String(bytes: bytes[start..<index], encoding: .utf8) else { throw ProtocolFailure.invalid }
            guard ["true", "false", "null"].contains(raw) || (!raw.contains(".") && !raw.contains("e") && !raw.contains("E") && Int64(raw) != nil) else { throw ProtocolFailure.invalid }
        }
    }
}

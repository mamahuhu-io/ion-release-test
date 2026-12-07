import Foundation

enum ExtensionJSONError: Error { case invalid }

/// Reject ambiguous wire JSON before the caller decodes its business schema.
/// The caller retains its own byte, structural and semantic limits.
enum ExtensionJSON {
    struct Limits {
        let depth: Int
        let nodes: Int
        let arrayEntries: Int
        var fields = 16
        var keyBytes = 128
    }
    static func validate(_ data: Data, limits: Limits) throws {
        var scanner = ExtensionJSONScanner(bytes: Array(data), limits: limits)
        try scanner.validate()
    }
}

private struct ExtensionJSONScanner {
    let bytes: [UInt8]
    let limits: ExtensionJSON.Limits
    var index = 0
    var nodes = 0
    mutating func validate() throws {
        guard String(bytes: bytes, encoding: .utf8) != nil else { throw ExtensionJSONError.invalid }
        try value(depth: 0); space()
        guard index == bytes.count else { throw ExtensionJSONError.invalid }
    }
    mutating func space() { while index < bytes.count && [9, 10, 13, 32].contains(bytes[index]) { index += 1 } }
    mutating func consume(_ byte: UInt8) throws { space(); guard index < bytes.count, bytes[index] == byte else { throw ExtensionJSONError.invalid }; index += 1 }
    mutating func string() throws -> String {
        space(); let start = index; try consume(34)
        while index < bytes.count {
            let byte = bytes[index]; index += 1
            if byte == 34 { return try JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) }
            if byte == 92 { guard index < bytes.count else { throw ExtensionJSONError.invalid }; index += 1 }
        }
        throw ExtensionJSONError.invalid
    }
    mutating func value(depth: Int) throws {
        try Task.checkCancellation(); space(); nodes += 1
        guard depth < limits.depth, nodes <= limits.nodes, index < bytes.count else { throw ExtensionJSONError.invalid }
        switch bytes[index] {
        case 123:
            index += 1; space(); var keys = Set<String>()
            if index < bytes.count && bytes[index] == 125 { index += 1; return }
            while true {
                let key = try string(); guard key.utf8.count <= limits.keyBytes, keys.count < limits.fields, keys.insert(key).inserted else { throw ExtensionJSONError.invalid }
                try consume(58); try value(depth: depth + 1); space()
                if index < bytes.count && bytes[index] == 125 { index += 1; return }; try consume(44)
            }
        case 91:
            index += 1; space(); var count = 0
            if index < bytes.count && bytes[index] == 93 { index += 1; return }
            while true { count += 1; guard count <= limits.arrayEntries else { throw ExtensionJSONError.invalid }; try value(depth: depth + 1); space(); if index < bytes.count && bytes[index] == 93 { index += 1; return }; try consume(44) }
        case 34: _ = try string()
        default:
            let start = index
            while index < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[index]) { index += 1 }
            guard index > start, let raw = String(bytes: bytes[start..<index], encoding: .utf8),
                  ["true", "false", "null"].contains(raw) || (Int64(raw) != nil && raw.range(of: "^-?(0|[1-9][0-9]*)$", options: .regularExpression) != nil) else { throw ExtensionJSONError.invalid }
        }
    }
}

#if os(macOS)
import Foundation
import CoreFoundation

enum SFTPHighlighterError: LocalizedError {
    case invalid, unavailable, changed, timeout, outputLimit, failed, untrusted, systemPolicy
    var errorDescription: String? {
        switch self {
        case .invalid: L10n.tr("The extension returned invalid or incompatible protocol data.")
        case .unavailable: L10n.tr("Choose an available standalone highlighter executable.")
        case .changed: L10n.tr("The extension file changed. Select and trust it again.")
        case .timeout: L10n.tr("The extension timed out. Text remains available.")
        case .outputLimit: L10n.tr("The extension exceeded its output limit.")
        case .failed: L10n.tr("The extension could not run. Check its architecture and macOS permission.")
        case .systemPolicy: L10n.tr("macOS did not approve this downloaded extension. Choose a signed and notarized build. Text remains available.")
        case .untrusted: L10n.tr("Trust and test the selected extension before enabling it.")
        }
    }
}

struct SFTPHighlighterLanguage: Sendable, Identifiable {
    let id: String
    let name: String
    let extensions: [String]
    let filenames: [String]
}
struct SFTPHighlighterInfo: Sendable {
    let name: String
    let version: String
    let languages: [SFTPHighlighterLanguage]
    let textLimit: Int
    let requestLimit: Int
    let responseLimit: Int
    let spanLimit: Int
    let budget: Int
}
struct SFTPHighlighterSpan: Sendable, Equatable {
    let range: NSRange
    let role: String
}
struct SFTPHighlighterDocument: Sendable {
    let language: String
    let spans: [[SFTPHighlighterSpan]]
    func fragment(line: Int?, range: NSRange?) -> [SFTPHighlighterSpan] {
        guard let line, spans.indices.contains(line - 1), let range else { return [] }
        let values = spans[line - 1]
        var low = 0, high = values.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(values[mid].range) <= range.location { low = mid + 1 } else { high = mid }
        }
        var result: [SFTPHighlighterSpan] = []
        for value in values.dropFirst(low) {
            if value.range.location >= NSMaxRange(range) { break }
            let intersection = NSIntersectionRange(range, value.range)
            if intersection.length > 0 {
                result.append(.init(range: .init(location: intersection.location - range.location, length: intersection.length), role: value.role))
                if result.count > 256 { return [] }
            }
        }
        return result
    }
}

enum SFTPHighlighterProtocol {
    static let textLimit = 512 * 1024
    static let roles = ["keyword", "string", "number", "comment", "property", "function", "type", "tag"]
    static func token(_ value: String, limit: Int = 64) -> Bool {
        !value.isEmpty && value.utf8.count <= limit && value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }
    }
    private static func label(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit && value.rangeOfCharacter(from: .controlCharacters) == nil
    }
    static func basename(_ value: String) -> Bool {
        label(value, limit: 255) && value != "." && value != ".." && !value.contains("/") && !value.contains("\\")
    }
    private static func object(_ value: Any, keys: Set<String>) throws -> [String: Any] {
        guard let value = value as? [String: Any], Set(value.keys) == keys else { throw SFTPHighlighterError.invalid }
        return value
    }
    private static func integer(_ value: Any?, maximum: Int, minimum: Int = 1) throws -> Int {
        guard maximum >= minimum, let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), let result = Int(value.stringValue), (minimum...maximum).contains(result) else { throw SFTPHighlighterError.invalid }
        return result
    }
    private static func strings(_ value: Any?, maximum: Int) throws -> [String] {
        guard let value = value as? [String], value.count <= maximum else { throw SFTPHighlighterError.invalid }
        return value
    }
    private static func root(_ data: Data, limit: Int, keys: Set<String>) throws -> [String: Any] {
        guard data.count <= limit else { throw SFTPHighlighterError.outputLimit }
        do { try ExtensionJSON.validate(data, limits: .init(depth: 32, nodes: 200_000, arrayEntries: 40_000)) } catch is CancellationError {
            throw CancellationError()
        } catch { throw SFTPHighlighterError.invalid }
        return try object(JSONSerialization.jsonObject(with: data), keys: keys)
    }
    static func info(_ data: Data) throws -> SFTPHighlighterInfo {
        let root = try root(data, limit: 256 * 1024, keys: ["protocol", "extension_id", "name", "version", "languages", "roles", "limits"])
        _ = try integer(root["protocol"], maximum: 1)
        guard let id = root["extension_id"] as? String, token(id, limit: 128),
              let name = root["name"] as? String, label(name, limit: 128),
              let version = root["version"] as? String, token(version),
              let values = root["languages"] as? [Any], values.count <= 512 else { throw SFTPHighlighterError.invalid }
        let roles = try strings(root["roles"], maximum: 64)
        guard Set(roles).count == roles.count, roles.allSatisfy({ token($0) }) else { throw SFTPHighlighterError.invalid }
        var languages: [SFTPHighlighterLanguage] = []
        for value in values {
            let item = try object(value, keys: ["id", "name", "extensions", "filenames", "content_detection"])
            guard let id = item["id"] as? String, token(id), id != "auto", !languages.contains(where: { $0.id == id }),
                  let name = item["name"] as? String, label(name, limit: 128),
                  let detection = item["content_detection"] as? NSNumber, CFGetTypeID(detection) == CFBooleanGetTypeID() else { throw SFTPHighlighterError.invalid }
            let extensions = try strings(item["extensions"], maximum: 64), filenames = try strings(item["filenames"], maximum: 64)
            guard extensions.allSatisfy({ token($0) && !$0.hasPrefix(".") }), filenames.allSatisfy(basename) else { throw SFTPHighlighterError.invalid }
            languages.append(.init(id: id, name: name, extensions: extensions, filenames: filenames))
        }
        let limits = try object(root["limits"] as Any, keys: ["text_bytes", "request_bytes", "response_bytes", "spans", "budget_ms"])
        return try .init(name: name, version: version, languages: languages,
                         textLimit: integer(limits["text_bytes"], maximum: textLimit), requestLimit: integer(limits["request_bytes"], maximum: 4 * 1024 * 1024),
                         responseLimit: integer(limits["response_bytes"], maximum: 8 * 1024 * 1024), spanLimit: integer(limits["spans"], maximum: 40_000), budget: integer(limits["budget_ms"], maximum: 500))
    }
    static func request(id: String, language: String, filename: String, text: String, info: SFTPHighlighterInfo) throws -> Data {
        guard token(id, limit: 128), token(language), basename(filename), !text.utf8.contains(13), text.utf8.count <= info.textLimit,
              language == "auto" || info.languages.contains(where: { $0.id == language }) else { throw SFTPHighlighterError.invalid }
        let data = try JSONSerialization.data(withJSONObject: ["protocol": 1, "id": id, "operation": "highlight", "language": language, "filename": filename, "text": text, "budget_ms": info.budget])
        guard data.count <= info.requestLimit else { throw SFTPHighlighterError.outputLimit }
        return data
    }
    static func response(_ data: Data, id: String, language: String, text: String, info: SFTPHighlighterInfo) throws -> (SFTPHighlighterDocument?, String) {
        let root = try root(data, limit: info.responseLimit, keys: ["protocol", "id", "status", "language", "spans"])
        _ = try integer(root["protocol"], maximum: 1)
        guard root["id"] as? String == id, let status = root["status"] as? String,
              ["ok", "unsupported_language", "too_large", "budget_exceeded", "error"].contains(status),
              let values = root["spans"] as? [Any], values.count <= info.spanLimit else { throw SFTPHighlighterError.invalid }
        let selected = root["language"] as? String
        guard (selected == nil && root["language"] is NSNull) || selected.map({ name in info.languages.contains { $0.id == name } && (language == "auto" || name == language) }) == true else { throw SFTPHighlighterError.invalid }
        if status != "ok" {
            guard values.isEmpty else { throw SFTPHighlighterError.invalid }
            let message = status == "unsupported_language" ? L10n.tr("File type not supported by this extension.") : status == "budget_exceeded" ? L10n.tr("Highlighting exceeded its budget.") : status == "too_large" ? L10n.tr("Text exceeds the extension limit.") : L10n.tr("The extension could not highlight this text.")
            return (nil, message)
        }
        guard let selected else { throw SFTPHighlighterError.invalid }
        let bytes = Array(text.utf8)
        var boundary = [Int](repeating: -1, count: bytes.count + 1), byte = 0, utf16 = 0
        boundary[0] = 0
        for scalar in text.unicodeScalars {
            byte += scalar.utf8.count; utf16 += scalar.utf16.count; boundary[byte] = utf16
        }
        let lines = text.components(separatedBy: "\n")
        var starts: [Int] = [], offset = 0
        let lengths = lines.map { $0.utf16.count }
        for length in lengths { starts.append(offset); offset += length + 1 }
        var result = [[SFTPHighlighterSpan]](repeating: [], count: lines.count), previous = 0, count = 0
        for value in values {
            try Task.checkCancellation()
            let item = try object(value, keys: ["start", "end", "role"])
            let start = try integer(item["start"], maximum: bytes.count, minimum: 0), end = try integer(item["end"], maximum: bytes.count)
            guard start >= previous, start < end, boundary[start] >= 0, boundary[end] >= 0, let role = item["role"] as? String, token(role) else { throw SFTPHighlighterError.invalid }
            previous = end
            if !roles.contains(role) { continue }
            let a = boundary[start], b = boundary[end]
            var low = 0, high = starts.count
            while low < high { let mid = (low + high) / 2; if starts[mid] <= a { low = mid + 1 } else { high = mid } }
            var line = max(0, low - 1)
            while line < lines.count && starts[line] < b {
                let left = max(a, starts[line]), right = min(b, starts[line] + lengths[line])
                if left < right {
                    count += 1; guard count <= 60_000 else { throw SFTPHighlighterError.outputLimit }
                    result[line].append(.init(range: .init(location: left - starts[line], length: right - left), role: role))
                }
                line += 1
            }
        }
        return (.init(language: selected, spans: result), selected)
    }
}

#endif

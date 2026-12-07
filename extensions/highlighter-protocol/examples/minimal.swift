// Standalone protocol demonstration, not a general language parser. No file/network access.
import Foundation
import CoreFoundation

func fail() -> Never {
    FileHandle.standardError.write(Data("Invalid highlighter invocation or request.\n".utf8))
    exit(2)
}
func output(_ value: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { fail() }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([10]))
}
let limits: [String: Int] = ["text_bytes": 524288, "request_bytes": 4194304,
                            "response_bytes": 8388608, "spans": 40000, "budget_ms": 500]
guard CommandLine.arguments.count == 2 else { fail() }
switch CommandLine.arguments[1] {
case "--ion-highlighter-info":
    output(["protocol": 1, "extension_id": "example.custom.comments", "name": "Custom comment demo",
            "version": "1.0.0", "languages": [["id": "comment-demo", "name": "Comment demo",
            "extensions": ["demo"], "filenames": [], "content_detection": false]],
            "roles": ["comment"], "limits": limits])
case "--ion-highlighter-request":
    var data = Data()
    while true {
        do {
            guard let part = try FileHandle.standardInput.read(upToCount: min(8192, 4194305 - data.count)), !part.isEmpty else { break }
            data.append(part)
            if data.count > 4194304 { fail() }
        } catch { fail() }
    }
    guard let object = try? JSONSerialization.jsonObject(with: data), let value = object as? [String: Any],
          Set(value.keys) == Set(["protocol", "id", "operation", "language", "filename", "text", "budget_ms"]),
          let version = value["protocol"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(), version.intValue == 1, version.doubleValue == 1,
          let id = value["id"] as? String, (1...128).contains(id.utf8.count), id.utf8.allSatisfy({ (32...126).contains($0) }),
          value["operation"] as? String == "highlight", let language = value["language"] as? String,
          let filename = value["filename"] as? String, (1...255).contains(filename.utf8.count),
          filename != ".", filename != "..", !filename.contains("/"), !filename.contains("\\"),
          !filename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
          let text = value["text"] as? String, text.utf8.count <= 524288, !text.contains("\r"),
          let budget = value["budget_ms"] as? NSNumber, CFGetTypeID(budget) != CFBooleanGetTypeID(),
          budget.doubleValue == Double(budget.intValue), (1...500).contains(budget.intValue) else { fail() }
    let supported = language == "comment-demo" || (language == "auto" && filename.lowercased().hasSuffix(".demo"))
    var spans: [[String: Any]] = [], offset = 0, exceeded = false
    let start = ProcessInfo.processInfo.systemUptime
    if supported {
        // Byte counts are computed from original UTF-8, including Chinese and emoji.
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if ProcessInfo.processInfo.systemUptime - start >= Double(budget.intValue) / 1000 || spans.count >= 40000 {
                exceeded = true; break
            }
            if let range = line.range(of: "//") {
                let begin = offset + line[..<range.lowerBound].utf8.count
                spans.append(["start": begin, "end": offset + line.utf8.count, "role": "comment"])
            }
            offset += line.utf8.count + 1
        }
    }
    output(["protocol": 1, "id": id, "status": !supported ? "unsupported_language" : exceeded ? "budget_exceeded" : "ok",
            "language": supported ? "comment-demo" as Any : NSNull(), "spans": exceeded ? [] : spans])
default:
    fail()
}

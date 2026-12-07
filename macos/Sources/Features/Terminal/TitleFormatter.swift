import Foundation

struct TitleMetadata {
    var user: String = NSUserName()
    var host: String?
    var tty: String?
    var job: String?
    var profileName: String?
    var pwd: String?
}

enum TitleFormatter {
    /// Frames used to render terminal activity.
    static let activitySpinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    static func preferredTitle(override: String?, formatted: String) -> String {
        override ?? formatted
    }

    static func format(
        _ format: String?,
        terminalTitle: String,
        tabTitle: String? = nil,
        metadata: TitleMetadata = .init()
    ) -> String {
        guard let format else { return terminalTitle }
        var result = ""
        var index = format.startIndex
        while index < format.endIndex {
            guard let open = format[index...].firstIndex(of: "{") else {
                result += format[index...]
                break
            }
            result += format[index..<open]
            guard let close = format[format.index(after: open)...].firstIndex(of: "}") else {
                result += format[open...]
                break
            }

            let token = String(format[format.index(after: open)..<close])
            let parts = token.split(separator: "|").map(String.init)
            let value = parts.first(where: { part in
                switch part {
                case "terminal-title", "title": return !terminalTitle.isEmpty
                case "user": return !metadata.user.isEmpty
                case "tab-title": return !(tabTitle ?? terminalTitle).isEmpty
                case "directory": return !directory(from: metadata.pwd).isEmpty
                case "host": return !(metadata.host ?? "").isEmpty
                case "tty": return !(metadata.tty ?? "").isEmpty
                case "job": return !(metadata.job ?? "").isEmpty
                case "job-name": return !jobName(from: metadata.job).isEmpty
                case "profile-name": return !(metadata.profileName ?? "").isEmpty
                default: return false
                }
            }).map { part in
                switch part {
                case "tab-title": return tabTitle ?? terminalTitle
                case "directory": return directory(from: metadata.pwd)
                case "user": return metadata.user
                case "host": return metadata.host ?? ""
                case "tty": return metadata.tty ?? ""
                case "job": return metadata.job ?? ""
                case "job-name": return jobName(from: metadata.job)
                case "profile-name": return metadata.profileName ?? ""
                default: return terminalTitle
                }
            } ?? parts.dropFirst().first

            if let value {
                result += value
            } else if ["terminal-title", "title", "user", "tab-title", "directory", "host", "tty", "job", "job-name", "profile-name"].contains(token) {
                // Known but empty fields disappear.
            } else {
                result += "{" + token + "}"
            }
            index = format.index(after: close)
        }
        return result
    }

    static func directory(from path: String?) -> String {
        guard let path, !path.isEmpty else { return "" }
        let normalized = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        return normalized == "/" ? "/" : (normalized as NSString).lastPathComponent
    }

    static func jobName(from command: String?) -> String {
        guard let command, !command.isEmpty else { return "" }
        let token = TitleSSHIdentity.words(command)?.first
            ?? command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return (token as NSString).lastPathComponent
    }
}

/// Only display data belongs here; no commands are executed to build a title.
struct AutomaticTitleContext: Equatable {
    var path: String?
    var job: String?
    var remote: String?
    var user: String?
    var port: Int?
    var home: String? = NSHomeDirectory()

    func title(pathDepth: Int = 1, includeUser: Bool = false, includePort: Bool = false) -> String {
        var location = ""
        if let path, !path.isEmpty {
            if path == home && remote == nil {
                location = "~"
            } else if path == "/" {
                location = "/"
            } else {
                location = path.split(separator: "/").suffix(pathDepth).joined(separator: "/")
            }
        }
        if let remote {
            var identity = remote
            if includeUser, let user, !user.isEmpty { identity = user + "@" + identity }
            if includePort, let port { identity += ":\(port)" }
            location = identity + (location.isEmpty ? "" : ": " + location)
        }
        let program = TitleFormatter.jobName(from: job)
        return [location, program].filter { !$0.isEmpty }.joined(separator: " · ").nilIfEmpty ?? "Ion"
    }

    var details: String {
        [remote, user, port.map(String.init), path, TitleFormatter.jobName(from: job)]
            .compactMap { $0?.nilIfEmpty }.joined(separator: "\n")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// A deliberately conservative lexer: shell syntax is never evaluated.
struct TitleSSHIdentity: Equatable {
    var host: String
    var user: String?
    var port: Int?

    static func isSSHCommand(_ command: String?) -> Bool {
        guard let command else { return false }
        let tokens = words(command) ?? command.split(whereSeparator: \.isWhitespace).map(String.init)
        let index = tokens.first == "command" ? 1 : 0
        return index < tokens.count && (tokens[index] as NSString).lastPathComponent == "ssh"
    }

    static func parse(_ command: String?) -> Self? {
        guard let command, let words = words(command), !words.isEmpty else { return nil }
        var index = words[0] == "command" ? 1 : 0
        guard index < words.count, (words[index] as NSString).lastPathComponent == "ssh" else { return nil }
        index += 1
        var user: String?
        var port: Int?
        var options = true
        // OpenSSH options with operands. Unknown options fail closed.
        let operands = "BbcDEeFIiJLlmOopQRSWw"
        let flags = "46AaCfGgKkMNnqsTtVvXxYy"
        while index < words.count {
            let word = words[index]
            index += 1
            if options && word == "--" { options = false; continue }
            if options && word.hasPrefix("-") {
                let letters = Array(word.dropFirst())
                guard !letters.isEmpty else { return nil }
                var offset = 0
                while offset < letters.count {
                    let option = letters[offset]
                    // These invocations do not open an interactive target session.
                    if "GQOVW".contains(option) { return nil }
                    if operands.contains(option) {
                        let attached = String(letters.dropFirst(offset + 1))
                        let value: String
                        if !attached.isEmpty { value = attached } else {
                            guard index < words.count else { return nil }
                            value = words[index]; index += 1
                        }
                        if option == "l" { user = value }
                        if option == "o" {
                            let parts = value.split(maxSplits: 1, whereSeparator: { $0 == "=" || $0.isWhitespace })
                            if parts.count == 2 {
                                let key = parts[0].lowercased()
                                let setting = parts[1].trimmingCharacters(in: .whitespaces)
                                if key == "user" { user = user ?? setting }
                                if key == "port", port == nil {
                                    guard let number = Int(setting), (1...65535).contains(number) else { return nil }
                                    port = number
                                }
                            }
                        }
                        if option == "p" {
                            guard let number = Int(value), (1...65535).contains(number) else { return nil }
                            port = number
                        }
                        break
                    }
                    guard flags.contains(option) else { return nil }
                    offset += 1
                }
                continue
            }
            var host = word
            if host.hasPrefix("ssh://") {
                guard let url = URLComponents(string: host), let hostname = url.host,
                      url.password == nil else { return nil }
                host = hostname; user = user ?? url.user; port = port ?? url.port
            } else if let at = host.lastIndex(of: "@") {
                user = user ?? String(host[..<at]); host = String(host[host.index(after: at)...])
            }
            guard !host.isEmpty, host.allSatisfy({ $0.isLetter || $0.isNumber || ".-_:[]".contains($0) }) else { return nil }
            return Self(host: host, user: user, port: port)
        }
        return nil
    }

    static func words(_ command: String) -> [String]? {
        var result: [String] = []
        var token = ""
        var quote: Character?
        var escaped = false
        for character in command {
            if escaped { token.append(character); escaped = false; continue }
            if character == "\\" && quote != "'" { escaped = true; continue }
            if let current = quote {
                if character == current { quote = nil } else { token.append(character) }
            } else if character == "\"" || character == "'" { quote = character } else if character.isWhitespace {
                if !token.isEmpty { result.append(token); token = "" }
            } else if ";|&`$<>\n\r".contains(character) { return nil } else { token.append(character) }
        }
        guard quote == nil, !escaped else { return nil }
        if !token.isEmpty { result.append(token) }
        return result
    }
}

struct TitleDirectoryReport: Equatable {
    let host: String
    let path: String

    init?(_ text: String) {
        var url = text
        var raw: String?
        if text.hasPrefix("kitty-shell-cwd://"),
           let slash = text.dropFirst("kitty-shell-cwd://".count).firstIndex(of: "/") {
            raw = String(text[slash...]); url = String(text[..<slash]) + "/"
        }
        guard let parts = URLComponents(string: url),
              parts.scheme == "file" || parts.scheme == "kitty-shell-cwd",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              let path = raw ?? parts.percentEncodedPath.removingPercentEncoding,
              path.hasPrefix("/"),
              !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
        self.host = host
        self.path = path
    }
}

/// State is owned by each tab, so reordering/closing peers cannot renumber it.
struct TitleDisambiguator {
    struct Entry {
        let id: UUID
        let context: AutomaticTitleContext
    }
    var numbers: [String: Int] = [:]

    static func numberedLabels(
        _ labels: [UUID: String], order: [UUID], history: inout [UUID: [String: Int]]
    ) -> [UUID: String] {
        var result = labels
        for group in Dictionary(grouping: order, by: { labels[$0] ?? "Ion" }).values {
            guard let first = group.first, let label = labels[first] else { continue }
            if group.count > 1 {
                var used = Set<Int>()
                for id in group {
                    if let number = history[id]?[label], !used.contains(number) { used.insert(number) } else { history[id, default: [:]][label] = nil }
                }
                for id in group where history[id]?[label] == nil {
                    var number = 1
                    while used.contains(number) { number += 1 }
                    history[id, default: [:]][label] = number
                    used.insert(number)
                }
            }
            for id in group {
                if let number = history[id]?[label] { result[id] = label + " #\(number)" }
            }
        }
        return result
    }

    static func labels(_ entries: [Entry]) -> [UUID: String] {
        var labels = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.context.title()) })
        let groups = Dictionary(grouping: entries, by: { $0.context.title() })
        for group in groups.values where group.count > 1 {
            let paths = Set(group.map { $0.context.path })
            var depth = 1
            if paths.count > 1 {
                let maxDepth = group.map { $0.context.path?.split(separator: "/").count ?? 0 }.max() ?? 1
                while depth < maxDepth {
                    let byLabel = Dictionary(grouping: group, by: { $0.context.title(pathDepth: depth) })
                    if byLabel.values.allSatisfy({ Set($0.map { $0.context.path }).count <= 1 }) { break }
                    depth += 1
                }
            }
            let usersDiffer = Set(group.map { $0.context.user }).count > 1
            let portsDiffer = Set(group.map { $0.context.port }).count > 1
            for entry in group {
                labels[entry.id] = entry.context.title(pathDepth: depth, includeUser: usersDiffer, includePort: portsDiffer)
            }
        }
        return labels
    }
}

import Foundation
import SwiftHighlight

public struct LanguageInfo: Encodable, Sendable {
    public let id: String
    public let name: String
    public let extensions: [String]
    public let filenames: [String]
    public let content_detection: Bool
}
public struct ExtensionInfo: Encodable, Sendable {
    public let `protocol` = 1
    // Stable product identity; trust still binds to the executable bytes and signature.
    public let extension_id = "io.mamahuhu.ion.text-highlighter"
    public let name = "Ion Text Highlighter"
    public let version = "0.1.0"
    public let languages: [LanguageInfo]
    public let roles = ["keyword", "string", "number", "comment", "property", "function", "type", "tag"]
    public let limits = ["text_bytes": Limits.text, "request_bytes": Limits.request,
                         "response_bytes": Limits.response, "spans": Limits.spans, "budget_ms": 500]
}
public enum Engine {
    private static let registryResult = Result { try makeRegistry() }
    private static func makeRegistry() throws -> LanguageRegistry {
        let registry = LanguageRegistry()
        guard var html = Grammar.builtin("html") else { throw ProtocolFailure.invalid }
        let scriptRules = Array((html.states["scriptTag"]?.rules ?? []).dropFirst())
        let styleRules = Array((html.states["styleTag"]?.rules ?? []).dropFirst())
        func tag(_ name: String, language: String?, close: String, rules: [Rule]) {
            html.states[name + "Tag"] = GrammarState(rules: [.set(">", name + "Body", scope: .punctuation)] + rules)
            var body: [Rule] = [.pop(close)]
            if let language { body.append(.embed("", language: language, end: close)) }
            html.states[name + "Body"] = GrammarState(rules: body)
        }
        tag("ionJson", language: "json", close: #"(?i)(?=</script)"#, rules: scriptRules)
        tag("ionJS", language: "javascript", close: #"(?i)(?=</script)"#, rules: scriptRules)
        tag("ionPlainScript", language: nil, close: #"(?i)(?=</script)"#, rules: scriptRules)
        tag("ionCSS", language: "css", close: #"(?i)(?=</style)"#, rules: styleRules)
        tag("ionPlainStyle", language: nil, close: #"(?i)(?=</style)"#, rules: styleRules)
        // A backreference pairs the optional quote. Unknown MIME types do not execute
        // another grammar; original attributes remain ordinary HTML highlighting.
        let captures: [Int: Scope] = [1: .tagAttribute, 4: .string]
        html.states["scriptTag"]?.rules.insert(contentsOf: [
            .set(#"(?i)(type)(\s*=\s*)(["']?)(application/(?:ld\+)?json)\3(?=\s|/?>)"#, "ionJsonTag", captures: captures),
            .set(#"(?i)(type)(\s*=\s*)(["']?)((?:module|(?:text|application)/javascript))\3(?=\s|/?>)"#, "ionJSTag", captures: captures),
            .set(#"(?i)(type)\s*="#, "ionPlainScriptTag", captures: [1: .tagAttribute])
        ], at: 0)
        html.states["styleTag"]?.rules.insert(contentsOf: [
            .set(#"(?i)(type)(\s*=\s*)(["']?)(text/css)\3(?=\s|/?>)"#, "ionCSSTag", captures: captures),
            .set(#"(?i)(type)\s*="#, "ionPlainStyleTag", captures: [1: .tagAttribute])
        ], at: 0)
        try registry.register(html)
        return registry
    }
    public static var info: ExtensionInfo {
        ExtensionInfo(languages: Grammar.builtins.map { grammar in
            LanguageInfo(id: grammar.id, name: grammar.name,
                         extensions: grammar.fileExtensions.filter { token($0) && !$0.hasPrefix(".") },
                         filenames: grammar.fileNames.filter(basename),
                         content_detection: ["python", "ruby", "php", "lua", "shell", "xml"].contains(grammar.id))
        })
    }
    public static func select(_ request: HighlightRequest) -> Language? {
        guard let registry = try? registryResult.get() else { return nil }
        if request.language != "auto" {
            guard Grammar.builtins.contains(where: { $0.id == request.language }) else { return nil }
            return registry.language(named: request.language)
        }
        if let language = registry.language(forPath: request.filename) { return language }
        // Do not use the upstream broad shebang patterns: `#!/bin/echo python` isn't Python.
        let first = request.text.prefix(while: { $0 != "\n" })
        guard first.utf8.count <= 512 else { return nil }
        if first.hasPrefix("<?xml ") || first.hasPrefix("<?xml\t") { return registry.language(named: "xml") }
        if first.hasPrefix("<?php") { return registry.language(named: "php") }
        guard first.hasPrefix("#!") else { return nil }
        var words = first.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard !words.isEmpty else { return nil }
        var executable = words.removeFirst().split(separator: "/").last.map(String.init) ?? ""
        if executable == "env" {
            if words.first == "-S" { words.removeFirst() }
            executable = words.first ?? ""
        }
        let id: String?
        if executable == "python" || executable.hasPrefix("python") && !executable.dropFirst(6).isEmpty &&
            executable.dropFirst(6).split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) {
            id = "python"
        } else if ["sh", "bash", "zsh", "ksh", "dash", "fish"].contains(executable) { id = "shell"
        } else if ["ruby", "php", "lua"].contains(executable) { id = executable
        } else { id = nil }
        return id.flatMap { registry.language(named: $0) }
    }
    public static func role(for scope: String) -> String? {
        func matches(_ prefix: String) -> Bool { scope == prefix || scope.hasPrefix(prefix + ".") }
        // Fit document formats into Ion v1 foreground roles, preserving the host's
        // own diff/search backgrounds rather than introducing renderer-specific styles.
        if matches("markup.heading") || matches("meta.diff.header") { return "type" }
        if matches("meta.diff.range") { return "number" }
        if matches("markup.inline.raw") || matches("markup.underline.link") || matches("markup.inserted") { return "string" }
        if matches("comment") || matches("markup.deleted") { return "comment" }
        if matches("constant.numeric") { return "number" }
        if matches("entity.name.tag") { return "tag" }
        if matches("entity.other.attribute-name") || matches("variable.other.property") || matches("support.type.property-name") { return "property" }
        if matches("entity.name.function") || matches("support.function") { return "function" }
        if matches("entity.name.type") || matches("entity.name.namespace") || matches("support.type") { return "type" }
        if matches("keyword") || matches("storage") || matches("constant.language") || matches("meta.preprocessor") { return "keyword" }
        if matches("string") || matches("constant.character") { return "string" }
        return nil
    }
    public static func highlight(_ request: HighlightRequest) -> HighlightResponse {
        let deadline = ProcessInfo.processInfo.systemUptime + Double(request.budget_ms) / 1000
        func fallback(_ status: String, _ language: String? = nil) -> HighlightResponse {
            HighlightResponse(id: request.id, status: status, language: language)
        }
        guard let registry = try? registryResult.get() else { return fallback("error") }
        guard let language = select(request) else { return fallback("unsupported_language") }
        let tokenizer = LineTokenizer(language: language, registry: registry)
        var spans: [Span] = [], offset = 0, previous = 0
        for line in request.text.split(separator: "\n", omittingEmptySubsequences: false) {
            if ProcessInfo.processInfo.systemUptime >= deadline { return fallback("budget_exceeded", language.id) }
            let bytes = Array(line.utf8)
            for value in tokenizer.tokenize(line) {
                if ProcessInfo.processInfo.systemUptime >= deadline { return fallback("budget_exceeded", language.id) }
                let a = value.range.lowerBound, b = value.range.upperBound
                guard a >= 0, b > a, b <= bytes.count,
                      a == bytes.count || bytes[a] & 0xC0 != 0x80, b == bytes.count || bytes[b] & 0xC0 != 0x80,
                      offset + a >= previous else { return fallback("error", language.id) }
                previous = offset + b
                guard let role = role(for: value.scope.name) else { continue }
                let start = offset + a, end = offset + b
                if let last = spans.last, last.end == start, last.role == role { spans[spans.count - 1].end = end
                } else {
                    guard spans.count < Limits.spans else { return fallback("budget_exceeded", language.id) }
                    spans.append(Span(start: start, end: end, role: role))
                }
            }
            offset += bytes.count + 1
        }
        if ProcessInfo.processInfo.systemUptime >= deadline { return fallback("budget_exceeded", language.id) }
        return HighlightResponse(id: request.id, status: "ok", language: language.id, spans: spans)
    }
}

import Foundation
import Testing
@testable import IonHighlighterCore

private func request(_ language: String = "auto", _ filename: String = "sample.py", _ text: String = "") throws -> HighlightRequest {
    try HighlightRequest.decode(JSONSerialization.data(withJSONObject: ["protocol": 1, "id": "fixture-1",
        "operation": "highlight", "language": language, "filename": filename, "text": text, "budget_ms": 500]))
}
struct CoreTests {
    @Test func strictRequestRejectsHostileWire() throws {
        let base = #"{"protocol":1,"id":"fixture-1","operation":"highlight","language":"auto","filename":"x.py","text":"","budget_ms":500}"#
        _ = try HighlightRequest.decode(Data(base.utf8))
        for bad in [base + base, base.replacingOccurrences(of: "\"protocol\":1", with: "\"protocol\":true"),
                    base.replacingOccurrences(of: "\"protocol\":1", with: "\"protocol\":1.0"),
                    base.replacingOccurrences(of: "\"protocol\":1", with: "\"protocol\":1,\"protocol\":1"),
                    base.replacingOccurrences(of: "\"id\":", with: "\"extra\":0,\"id\":"),
                    base.replacingOccurrences(of: "500", with: "0"), base.replacingOccurrences(of: "500", with: "501"),
                    base.replacingOccurrences(of: "x.py", with: "../secret"),
                    base.replacingOccurrences(of: "\"text\":\"\"", with: "\"text\":\"a\\r\\nb\""),
                    base.replacingOccurrences(of: "\"text\":\"\"", with: "\"text\":\"\\uD800\"") ] {
            #expect(throws: (any Error).self) { try HighlightRequest.decode(Data(bad.utf8)) }
        }
        #expect(throws: (any Error).self) { try HighlightRequest.decode(Data(repeating: 32, count: Limits.request + 1)) }
        #expect(throws: (any Error).self) { try request("auto", "x.py", String(repeating: "a", count: Limits.text + 1)) }
    }
    @Test func everyBuiltInIsProtocolCompatibleAndCompiles() throws {
        let info = Engine.info
        #expect(info.languages.count == 33)
        #expect(Set(info.languages.map(\.id)).count == 33)
        for language in info.languages {
            #expect(token(language.id) && !language.name.isEmpty)
            #expect(language.extensions.allSatisfy { token($0) })
            #expect(language.filenames.allSatisfy(basename))
            let response = Engine.highlight(try request(language.id, "file", ""))
            #expect(response.status == "ok" && response.language == language.id, "\(language.id)")
        }
    }
    @Test func detectionIsConservativeAndExplicitSelectionIsExact() throws {
        for (filename, language) in [("a.PY", "python"), ("a.RS", "rust"), ("Dockerfile", "dockerfile"),
                                     ("Makefile", "makefile"), ("a.tsx", "tsx"), ("a.d.ts", "typescript")] {
            #expect(Engine.select(try request("auto", filename))?.id == language)
        }
        #expect(Engine.select(try request("java", "a.py"))?.id == "java")
        #expect(Engine.select(try request("js", "a.js")) == nil) // Stable advertised IDs only.
        for text in ["#!/usr/bin/env python3.12", "#!/usr/bin/env -S python3 -u"] {
            #expect(Engine.select(try request("auto", "file", text))?.id == "python")
        }
        for text in ["#!/bin/echo python", "#!/usr/bin/env pythonista", "fn main() {}", "class X {}"] {
            #expect(Engine.select(try request("auto", "file", text)) == nil)
        }
    }
    @Test func scopeMappingPreservesSpecificRoles() {
        for (scope, role) in [("keyword.control", "keyword"), ("storage.type", "keyword"),
                              ("comment.block", "comment"), ("string.quoted", "string"),
                              ("constant.numeric", "number"), ("entity.name.function", "function"),
                              ("entity.name.tag", "tag"), ("entity.other.attribute-name", "property"),
                              ("support.type.property-name", "property"), ("support.type", "type")] {
            #expect(Engine.role(for: scope) == role)
        }
        #expect(Engine.role(for: "keywordish") == nil)
    }
    @Test func unicodeMultilineAndIncompleteSourcesHaveDisjointScalarRanges() throws {
        for (language, source) in [("python", "# 中文😀\ndef greet():\n return f\"hi {42}\"\n"),
                                   ("rust", "/* 中文😀 /* inner */ */\nfn main(){ let s=r##\"hi😀\"##; }"),
                                   ("html", "<script>const n=42;</script><style>body {color:red}</style>"),
                                   ("tsx", "const view = <main title=\"中文😀\">Hi</main>;"),
                                   ("markdown", "# 标题😀\n```python\nreturn 42\n```\n")] {
            let response = Engine.highlight(try request(language, "file", source))
            #expect(response.status == "ok" && !response.spans.isEmpty)
            let raw = Array(source.utf8)
            var previous = 0
            for span in response.spans {
                #expect(previous <= span.start && span.start < span.end && span.end <= raw.count)
                #expect(raw[span.start] & 0xC0 != 0x80)
                #expect(span.end == raw.count || raw[span.end] & 0xC0 != 0x80)
                previous = span.end
            }
        }
    }
    @Test func htmlEmbeddedMimeMatchesExistingPreviewExpectations() throws {
        for (mime, token, role) in [("module", "const", "keyword"), ("text/javascript", "const", "keyword"),
                                    ("application/ld+json", "42", "number"), ("application/json", "42", "number")] {
            let body = mime.contains("json") ? "{\"count\":42}" : "const count = 42;"
            let source = "<script type=\"\(mime)\">\(body)</script>"
            let response = Engine.highlight(try request("html", "x.html", source))
            #expect(response.status == "ok")
            #expect(response.spans.contains { $0.role == role && String(bytes: Array(source.utf8)[$0.start..<$0.end], encoding: .utf8) == token })
        }
        let source = "<script type=\"text/template\">const privateValue=73;</script>"
        let response = Engine.highlight(try request("html", "x.html", source))
        #expect(response.status == "ok")
        #expect(!response.spans.contains { $0.role == "number" })
    }
    @Test func unknownLanguageHasRequiredNullAndNoPartialOutput() throws {
        let response = Engine.highlight(try request("unknown", "file", "private text"))
        let value = try #require(JSONSerialization.jsonObject(with: wire(response)) as? [String: Any])
        #expect(response.status == "unsupported_language" && response.spans.isEmpty)
        #expect(value["language"] is NSNull)
    }
}

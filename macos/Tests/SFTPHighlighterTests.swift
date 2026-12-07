import Foundation
import Darwin
import Security
import Testing
@testable import Ghostty

private func highlighterInfo() throws -> SFTPHighlighterInfo {
    try SFTPHighlighterProtocol.info(Data(#"{"protocol":1,"extension_id":"test.fixture","name":"Fixture","version":"1","languages":[{"id":"rust","name":"Rust","extensions":["rs"],"filenames":[],"content_detection":false}],"roles":["keyword","string"],"limits":{"text_bytes":524288,"request_bytes":4194304,"response_bytes":8388608,"spans":40000,"budget_ms":500}}"#.utf8))
}
private func response(_ spans: [[String: Any]], id: String = "test", language: Any = "rust", status: String = "ok") throws -> Data {
    try JSONSerialization.data(withJSONObject: ["protocol": 1, "id": id, "status": status, "language": language, "spans": spans], options: .sortedKeys)
}
private struct HighlighterScript {
    let directory: URL
    let executable: URL
    init(_ source: String) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ion-highlighter-fixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        executable = directory.appendingPathComponent("fixture.sh")
        try Data(source.utf8).write(to: executable)
    }
    func run(input: Data = Data(), limit: Int = 4096, timeout: TimeInterval = 1) async throws -> Data {
        try await SFTPHighlighterProcess.run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: [executable.path], input: input, limit: limit, timeout: timeout)
    }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}

struct SFTPHighlighterTests {
    @Test func officialRequirementIsValidAndRequiresTheExtensionIdentifier() {
        var requirement: SecRequirement?
        #expect(SecRequirementCreateWithString(SFTPHighlighterTrust.officialRequirement as CFString, [], &requirement) == errSecSuccess)
        #expect(SFTPHighlighterTrust.officialRequirement.contains("identifier \"io.mamahuhu.ion.text-highlighter\""))
    }
    @Test func strictWireRejectsDuplicatesFractionsUnknownFieldsAndMissingNullable() throws {
        let info = try highlighterInfo()
        let valid = try #require(String(data: response([]), encoding: .utf8))
        for value in [valid.replacingOccurrences(of: "\"protocol\":1", with: "\"protocol\":1,\"protocol\":1"),
                      valid.replacingOccurrences(of: "\"protocol\":1", with: "\"protocol\":1.0"),
                      valid.replacingOccurrences(of: "\"protocol\":1", with: "\"protocol\":true"),
                      valid.replacingOccurrences(of: "\"language\":\"rust\",", with: ""),
                      valid + "{}", "{\"x\":\"\\ud800\"}"] {
            #expect(throws: (any Error).self) { try SFTPHighlighterProtocol.response(Data(value.utf8), id: "test", language: "rust", text: "", info: info) }
        }
        #expect(throws: (any Error).self) { try SFTPHighlighterProtocol.response(Data([0xff]), id: "test", language: "rust", text: "", info: info) }
    }
    @Test func utf8ToLineUTF16MappingAndFragments() throws {
        let text = "a中文😀e\u{301}\nnext", info = try highlighterInfo()
        let data = try response([["start": 1, "end": 11, "role": "string"], ["start": 11, "end": text.utf8.count, "role": "comment"]])
        let (document, _) = try SFTPHighlighterProtocol.response(data, id: "test", language: "rust", text: text, info: info)
        let value = try #require(document)
        #expect(value.spans[0][0].range == NSRange(location: 1, length: 4))
        #expect(value.spans[1][0].range == NSRange(location: 0, length: 4))
        #expect(value.fragment(line: 1, range: NSRange(location: 3, length: 2))[0].range == NSRange(location: 0, length: 2))
    }
    @Test func invalidEmptyOverlappingOutOfOrderAndScalarInteriorRangesFail() throws {
        let info = try highlighterInfo()
        for spans in [[ ["start": 0, "end": 1, "role": "keyword"] ],
                      [ ["start": 1, "end": 3, "role": "string"] ],
                      [ ["start": 0, "end": 4, "role": "string"], ["start": 0, "end": 4, "role": "string"] ],
                      [ ["start": 0, "end": 0, "role": "string"] ],
                      [ ["start": -1, "end": 4, "role": "string"] ]] {
            #expect(throws: (any Error).self) { try SFTPHighlighterProtocol.response(response(spans), id: "test", language: "rust", text: "😀", info: info) }
        }
        #expect(throws: (any Error).self) { try SFTPHighlighterProtocol.response(response([["start": 0, "end": 1, "role": "string"]]), id: "test", language: "rust", text: "", info: info) }
    }
    @Test func responseCorrelationFallbackAndUnknownRoles() throws {
        let info = try highlighterInfo(), data = try response([["start": 0, "end": 3, "role": "future_role"]])
        let (value, _) = try SFTPHighlighterProtocol.response(data, id: "test", language: "rust", text: "abc", info: info)
        #expect(value?.spans[0].isEmpty == true)
        for invalid in [try response([], id: "stale"), try response([], language: "python"), try response([], language: NSNull()), try response([["start": 0, "end": 1, "role": "keyword"]], status: "budget_exceeded")] {
            #expect(throws: (any Error).self) { try SFTPHighlighterProtocol.response(invalid, id: "test", language: "rust", text: "abc", info: info) }
        }
        let (fallback, _) = try SFTPHighlighterProtocol.response(response([], language: NSNull(), status: "unsupported_language"), id: "test", language: "auto", text: "abc", info: info)
        #expect(fallback == nil)
    }
    @Test func requestContainsOnlyBasenameSnapshotAndFixedProtocolFields() throws {
        let info = try highlighterInfo()
        let data = try SFTPHighlighterProtocol.request(id: "test", language: "rust", filename: "file.rs", text: "let x=1;", info: info)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["protocol", "id", "operation", "language", "filename", "text", "budget_ms"])
        for filename in ["/root/file.rs", "..", "x\\y"] {
            #expect(throws: (any Error).self) { try SFTPHighlighterProtocol.request(id: "test", language: "rust", filename: filename, text: "abc", info: info) }
        }
        #expect(throws: (any Error).self) { try SFTPHighlighterProtocol.request(id: "test", language: "rust", filename: "a", text: "x\r\n", info: info) }
        #expect(throws: (any Error).self) { try SFTPHighlighterProtocol.request(id: "test", language: "rust", filename: "a", text: String(repeating: "x", count: 524289), info: info) }
    }
    @Test func processDrainsPipesAndUsesMinimalEnvironment() async throws {
        let fixture = try HighlighterScript("printf '%s' \"${SSH_AUTH_SOCK-unset}:${ION_PRIVATE_FIXTURE-unset}\"\nprintf warning >&2\n")
        defer { fixture.remove() }
        let data = try await fixture.run()
        #expect(String(data: data, encoding: .utf8) == "unset:unset")
    }
    @Test func timeoutOutputLimitsAndEarlyExitAreContained() async throws {
        for source in ["exec /bin/sleep 10\n", "exec /usr/bin/yes\n", "exec /usr/bin/yes >&2\n", "exit 7\n", "exit 0\n"] {
            let fixture = try HighlighterScript(source); defer { fixture.remove() }
            let start = Date()
            await #expect(throws: (any Error).self) { try await fixture.run(input: Data(repeating: 65, count: 2 * 1024 * 1024), timeout: 0.15) }
            #expect(Date().timeIntervalSince(start) < 2)
        }
    }
    @Test func cancellationReapsOnlyOwnedProcess() async throws {
        let fixture = try HighlighterScript("exec /bin/sleep 10\n"); defer { fixture.remove() }
        let worker = Task { try await fixture.run(timeout: 5) }
        try await Task.sleep(nanoseconds: 50_000_000); worker.cancel()
        await #expect(throws: CancellationError.self) { try await worker.value }
    }
    @Test func longFragmentHasBoundedStyles() {
        let value = SFTPHighlighterDocument(language: "rust", spans: [(0..<300).map { .init(range: NSRange(location: $0 * 2, length: 1), role: "keyword") }])
        #expect(value.fragment(line: 1, range: NSRange(location: 0, length: 600)).isEmpty)
    }
    @Test @MainActor func disabledSettingsNeverRunSelectedFile() async throws {
        let suite = "ion-highlighter-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SFTPHighlighterSettings(defaults: defaults, directory: root, restore: false)
        #expect(!settings.enabled && settings.snapshot == nil)
        settings.select("/bin/echo")
        for _ in 0..<100 { if !settings.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(settings.info == nil && settings.snapshot == nil && !settings.enabled)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("trust-v1.json").path))
        settings.setEnabled(true); #expect(!settings.enabled)
        settings.remove(); #expect(settings.path.isEmpty)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ION_HIGHLIGHTER_TEST_BINARY"] != nil))
    @MainActor func realHelperTrustCopyChangeAndRestore() async throws {
        let source = try #require(ProcessInfo.processInfo.environment["ION_HIGHLIGHTER_TEST_BINARY"])
        let suite = "ion-highlighter-trust-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let program = root.appendingPathComponent("helper")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: program)
        let settings = SFTPHighlighterSettings(defaults: defaults, directory: root.appendingPathComponent("state"), restore: false)
        settings.select(program.path)
        for _ in 0..<500 { if !settings.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        _ = try #require(settings.identity)
        settings.trustAndTest()
        for _ in 0..<800 { if !settings.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let expectedCount = Int(ProcessInfo.processInfo.environment["ION_HIGHLIGHTER_TEST_LANGUAGE_COUNT"] ?? "33") ?? 33
        #expect(settings.info?.languages.count == expectedCount, "\(settings.status)")
        settings.setEnabled(true)
        #expect(settings.status.hasPrefix("Enabled"))
        let snapshot = try #require(settings.snapshot)
        // The expanded common package must pass the actual Swift wire/range/client path.
        for language in try #require(settings.info).languages {
            let document = try SFTPTextDocument(data: Data("// 中文😀\nclass X { value = 42; }".utf8))
            let (syntax, _) = try await SFTPHighlighterClient.shared.highlight(document, filename: "sample", language: language.id, snapshot: snapshot)
            #expect(syntax?.language == language.id, "\(language.id)")
        }
        // Batch E: simultaneous callers, cancellation, and a subsequent request
        // must not strand the shared client or mix language results.
        let client = SFTPHighlighterClient()
        let sourceText = try SFTPTextDocument(data: Data("const count: number = 42; // 中文😀".utf8))
        let cancelled = Task {
            try Task.checkCancellation()
            return try await client.highlight(sourceText, filename: "cancel.ts", language: "typescript", snapshot: snapshot)
        }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        async let first = client.highlight(sourceText, filename: "first.ts", language: "typescript", snapshot: snapshot)
        async let second = client.highlight(sourceText, filename: "second.py", language: "python", snapshot: snapshot)
        let values = try await (first, second)
        #expect(values.0.0?.language == "typescript")
        #expect(values.1.0?.language == "python")
        let large = try SFTPTextDocument(data: Data(String(repeating: "a", count: 524289).utf8))
        let fallback = try await client.highlight(large, filename: "large.ts", language: "auto", snapshot: snapshot)
        #expect(fallback.0 == nil && fallback.1.contains("limit"))
        let text = try SFTPTextDocument(data: Data("fn greet() { let x = 42; }".utf8))
        let (value, _) = try await SFTPHighlighterClient.shared.highlight(text, filename: "x.rs", language: "auto", snapshot: snapshot)
        #expect(value?.language == "rust" && value?.spans[0].isEmpty == false)
        let factory = SFTPTestSessionFactory(), service = RecursiveFileService()
        await service.configure(files: ["/sample.rs": Data("fn greet() { let x = 42; }".utf8)])
        let queue = SFTPTransferQueue(connect: { _ in service })
        let model = SFTPTextPreviewModel(request: try .init(session: factory.ready(alias: "controlled"), remote: SFTPPath("/sample.rs")), queue: queue, highlighter: settings)
        model.load()
        for _ in 0..<800 { if model.remoteSyntax != nil { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.remoteSyntax?.language == "rust")
        let closed = await service.closed
        settings.setEnabled(false)
        #expect(model.remoteSyntax == nil)
        settings.setEnabled(true)
        model.syntaxLanguage = "java"; model.syntaxLanguage = "rust"
        for _ in 0..<800 { if model.remoteSyntax?.language == "rust" { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.remoteSyntax?.language == "rust")
        model.connectionChanged(); model.syntaxEnabled = false; model.syntaxEnabled = true
        for _ in 0..<800 { if model.remoteSyntax != nil { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.remoteSyntax != nil && !model.canRead)
        #expect(await service.closed == closed)
        #expect(queue.jobs.isEmpty)
        let localRoot = root.appendingPathComponent("comparison")
        try FileManager.default.createDirectory(at: localRoot, withIntermediateDirectories: true)
        try Data("fn greet() { let x = 41; }".utf8).write(to: localRoot.appendingPathComponent("sample.rs"))
        let compareService = RecursiveFileService()
        await compareService.configure(files: ["/sample.rs": Data("fn greet() { let x = 42; }".utf8)])
        let plan = try await SFTPDirectorySyncPlanner().build(localRoot: localRoot, remoteRoot: SFTPPath("/"), direction: .download,
            options: .init(comparesContents: true), session: factory.ready(alias: "comparison"), client: compareService)
        let item = try #require(plan.items.first { $0.relativePath == "sample.rs" })
        let comparison = SFTPTextPreviewModel(request: try .comparing(item, plan: plan), queue: SFTPTransferQueue(connect: { _ in compareService }), highlighter: settings)
        comparison.load()
        for _ in 0..<800 { if comparison.localSyntax != nil && comparison.remoteSyntax != nil && !comparison.isComparing { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(comparison.localSyntax?.language == "rust" && comparison.remoteSyntax?.language == "rust")
        #expect(comparison.rows.contains { $0.kind == .changed })
        comparison.cancel()
        let restored = SFTPHighlighterSettings(defaults: defaults, directory: root.appendingPathComponent("state"))
        for _ in 0..<800 { if restored.snapshot != nil || !restored.enabled { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(restored.snapshot != nil)
        try Data("replacement".utf8).write(to: program)
        await #expect(throws: (any Error).self) { try await SFTPHighlighterTrust.verify(snapshot) }
        settings.remove()
        model.cancel()
        #expect(FileManager.default.fileExists(atPath: program.path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ION_HIGHLIGHTER_TEST_BINARY"] != nil))
    @MainActor func quarantinedDevelopmentBuildIsBlockedWithoutExecutingOrTrustingIt() async throws {
        let source = try #require(ProcessInfo.processInfo.environment["ION_HIGHLIGHTER_TEST_BINARY"])
        let suite = "ion-quarantine-highlighter-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let program = root.appendingPathComponent("downloaded-development-helper")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: program)
        let quarantine = Data("0081;00000000;Ion controlled fixture;".utf8)
        let result = quarantine.withUnsafeBytes { bytes in
            program.path.withCString { path in setxattr(path, "com.apple.quarantine", bytes.baseAddress, bytes.count, 0, 0) }
        }
        #expect(result == 0)
        let settings = SFTPHighlighterSettings(defaults: defaults, directory: root.appendingPathComponent("state"), restore: false)
        settings.select(program.path)
        for _ in 0..<500 { if !settings.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        settings.trustAndTest()
        for _ in 0..<1000 { if !settings.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(settings.info == nil && settings.snapshot == nil && !settings.enabled)
        #expect(settings.status.contains("macOS did not approve"), "\(settings.status)")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("state/trust-v1.json").path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ION_CUSTOM_HIGHLIGHTER_TEST_BINARY"] != nil))
    @MainActor func independentlyCompiledCustomExtensionLoadsThroughProductionClient() async throws {
        let source = try #require(ProcessInfo.processInfo.environment["ION_CUSTOM_HIGHLIGHTER_TEST_BINARY"])
        let suite = "ion-custom-highlighter-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SFTPHighlighterSettings(defaults: defaults, directory: root, restore: false)
        settings.select(source)
        for _ in 0..<500 { if !settings.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(settings.identity?.official == false)
        #expect(settings.snapshot == nil) // Selecting a custom file alone must not execute/trust it.
        settings.trustAndTest()
        for _ in 0..<800 { if !settings.busy { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(settings.info != nil, "\(settings.status)")
        settings.setEnabled(true)
        let snapshot = try #require(settings.snapshot, "\(settings.status)")
        let document = try SFTPTextDocument(data: Data("hello // 中文😀\n".utf8))
        let (syntax, _) = try await SFTPHighlighterClient.shared.highlight(document, filename: "sample.demo", language: "auto", snapshot: snapshot)
        #expect(syntax?.language == "comment-demo")
        #expect(syntax?.spans[0].isEmpty == false)
        settings.remove()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ION_PROJECT_ROOT"] != nil))
    func sharedProtocolCorpusPassesHostValidation() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["ION_PROJECT_ROOT"]))
            .appendingPathComponent("extensions/highlighter-protocol/fixtures")
        let info = try SFTPHighlighterProtocol.info(Data(contentsOf: root.appendingPathComponent("valid/info.json")))
        let input = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("valid/request.json"))) as? [String: Any])
        let text = try #require(input["text"] as? String), id = try #require(input["id"] as? String)
        _ = try SFTPHighlighterProtocol.response(Data(contentsOf: root.appendingPathComponent("valid/response.json")), id: id, language: "rust", text: text, info: info)
        for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("invalid"), includingPropertiesForKeys: nil) {
            #expect(throws: (any Error).self, "\(file.lastPathComponent)") { try SFTPHighlighterProtocol.response(Data(contentsOf: file), id: id, language: "rust", text: text, info: info) }
        }
    }
}

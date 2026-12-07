import Foundation
import Testing
@testable import Ghostty

struct ExtensionJSONTests {
    private struct Case: Decodable {
        let name: String
        let json: String?
        let bytes_base64: String?
        let valid: Bool
        var bytes: Data { json.map { Data($0.utf8) } ?? Data(base64Encoded: bytes_base64 ?? "") ?? Data() }
    }

    @Test func sharedWireCorpusMatchesTheIndependentProvider() throws {
        let root = try #require(ProcessInfo.processInfo.environment["ION_PROJECT_ROOT"])
        let file = URL(fileURLWithPath: root).appendingPathComponent("extensions/sync-protocol/json-validation-cases.json")
        for item in try JSONDecoder().decode([Case].self, from: Data(contentsOf: file)) {
            let accepted: Bool
            do { try ExtensionJSON.validate(item.bytes, limits: .init(depth: 16, nodes: 1024, arrayEntries: 64)); accepted = true } catch { accepted = false }
            #expect(accepted == item.valid, "\(item.name)")
        }
    }

    @Test func highlighterKeepsItsLargerSpanBudgetAndRejectsOversizedResponses() throws {
        let info = try SFTPHighlighterProtocol.info(Data(#"{"protocol":1,"extension_id":"test.fixture","name":"Fixture","version":"1","languages":[{"id":"rust","name":"Rust","extensions":["rs"],"filenames":[],"content_detection":false}],"roles":["keyword"],"limits":{"text_bytes":524288,"request_bytes":4194304,"response_bytes":8388608,"spans":40000,"budget_ms":500}}"#.utf8))
        let text = String(repeating: "x", count: 40001)
        let spans: [[String: Any]] = (0..<40000).map { ["start": $0, "end": $0 + 1, "role": "keyword"] }
        let data = try JSONSerialization.data(withJSONObject: ["protocol": 1, "id": "shared", "status": "ok", "language": "rust", "spans": spans])
        let result = try SFTPHighlighterProtocol.response(data, id: "shared", language: "rust", text: text, info: info)
        #expect(result.0?.spans.first?.count == 40000)
        let oversized = try JSONSerialization.data(withJSONObject: ["protocol": 1, "id": "shared", "status": "ok", "language": "rust", "spans": spans + [["start": 40000, "end": 40001, "role": "keyword"]]])
        #expect(throws: SFTPHighlighterError.self) {
            _ = try SFTPHighlighterProtocol.response(oversized, id: "shared", language: "rust", text: text, info: info)
        }
    }

    @Test func cancelledWireValidationRemainsCancellation() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try ExtensionJSON.validate(Data("{}".utf8), limits: .init(depth: 16, nodes: 1024, arrayEntries: 64))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

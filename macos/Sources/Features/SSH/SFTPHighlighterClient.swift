#if os(macOS)
import Foundation
import CryptoKit

actor SFTPHighlighterClient {
    static let shared = SFTPHighlighterClient()
    private var busy = false
    private struct Entry { let value: SFTPHighlighterDocument; let cost: Int }
    private var cache: [String: Entry] = [:]
    private var order: [String] = []
    private var cost = 0
    func highlight(_ document: SFTPTextDocument, filename: String, language: String, snapshot: SFTPHighlighterSnapshot) async throws -> (SFTPHighlighterDocument?, String) {
        while busy { try await Task.sleep(nanoseconds: 20_000_000) }
        try Task.checkCancellation(); busy = true; defer { busy = false }
        guard document.byteCount <= snapshot.info.textLimit else { return (nil, L10n.tr("Text exceeds the highlighting limit. Full text remains available.")) }
        let source = document.lines.joined(separator: "\n") + (document.endsWithNewline ? "\n" : "")
        guard source.utf8.count <= snapshot.info.textLimit else { return (nil, L10n.tr("Decoded text exceeds the highlighting limit.")) }
        try await SFTPHighlighterTrust.verify(snapshot)
        try Task.checkCancellation()
        let key = snapshot.identity.digest + ":" + snapshot.generation.uuidString + ":" + language + ":" + filename + ":" + SHA256.hash(data: Data(source.utf8)).description
        if let entry = cache[key] {
            order.removeAll { $0 == key }; order.append(key); return (entry.value, entry.value.language)
        }
        let id = UUID().uuidString
        let input = try SFTPHighlighterProtocol.request(id: id, language: language, filename: filename, text: source, info: snapshot.info)
        let data = try await SFTPHighlighterProcess.run(executable: snapshot.executable, arguments: ["--ion-highlighter-request"], input: input, limit: snapshot.info.responseLimit, timeout: 3)
        try Task.checkCancellation()
        let result = try SFTPHighlighterProtocol.response(data, id: id, language: language, text: source, info: snapshot.info)
        if let value = result.0 {
            let charge = source.utf8.count + value.spans.reduce(0) { $0 + $1.count * 48 }
            if charge <= 8 * 1024 * 1024 {
                while !order.isEmpty && (order.count >= 6 || cost + charge > 8 * 1024 * 1024) { let first = order.removeFirst(); cost -= cache.removeValue(forKey: first)?.cost ?? 0 }
                cache[key] = .init(value: value, cost: charge); order.append(key); cost += charge
            }
        }
        return result
    }
}
#endif

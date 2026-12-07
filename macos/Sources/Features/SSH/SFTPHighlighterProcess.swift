#if os(macOS)
import Foundation

enum SFTPHighlighterProcess {
    static func run(executable: URL, arguments: [String], input: Data = Data(), limit: Int, timeout: TimeInterval) async throws -> Data {
        guard limit <= 8 * 1024 * 1024 else { throw SFTPHighlighterError.invalid }
        do {
            return try await ExtensionProcess.run(executable: executable, arguments: arguments, input: input,
                policy: .init(inputLimit: 4 * 1024 * 1024, outputLimit: limit, timeout: timeout,
                    temporaryPrefix: "ion-highlighter-"))
        } catch let error as ExtensionProcessError {
            switch error {
            case .invalid: throw SFTPHighlighterError.invalid
            case .failed: throw SFTPHighlighterError.failed
            case .timeout: throw SFTPHighlighterError.timeout
            case .outputLimit: throw SFTPHighlighterError.outputLimit
            }
        }
    }
}
#endif

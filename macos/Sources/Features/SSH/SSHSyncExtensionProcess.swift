import Foundation

/// Fixed caller-supplied commands only; user configuration is carried in stdin.
enum SSHSyncExtensionProcess {
    static func run(executable: URL, arguments: [String], input: Data = Data(),
                    limit: Int = SSHSyncExtensionProtocol.wireLimit, timeout: TimeInterval = 120,
                    terminationGrace: TimeInterval = 2) async throws -> Data {
        guard limit <= SSHSyncExtensionProtocol.wireLimit else { throw SSHSyncExtensionError.invalid }
        do {
            return try await ExtensionProcess.run(executable: executable, arguments: arguments, input: input,
                policy: .init(inputLimit: SSHSyncExtensionProtocol.wireLimit, outputLimit: limit, timeout: timeout,
                    terminationGrace: terminationGrace, bufferSize: 65536, idleMicroseconds: 10000,
                    temporaryPrefix: "ion-sync-process-"))
        } catch let error as ExtensionProcessError {
            switch error {
            case .invalid: throw SSHSyncExtensionError.invalid
            case .failed: throw SSHSyncExtensionError.failed
            case .timeout: throw SSHSyncExtensionError.timeout
            case .outputLimit: throw SSHSyncExtensionError.outputLimit
            }
        }
    }
}

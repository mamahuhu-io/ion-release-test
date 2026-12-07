import CryptoKit
import Foundation

@MainActor
final class SSHSyncExtensionBackend: SSHVaultSyncBackend {
    let identifier: String
    private let profile: SSHSyncTargetProfile
    private let registry: SSHSyncExtensionRegistry
    private let installation: SSHSyncExtensionInstallation
    private let target: SSHSyncExtensionConfiguration
    private let info: SSHSyncExtensionInfo
    private let password: () async throws -> String?
    private let timeout: TimeInterval
    var accountChangeNotification: Notification.Name? { registry.notification(provider: identifier) }

    init(profile: SSHSyncTargetProfile, registry: SSHSyncExtensionRegistry,
         timeout: TimeInterval = 120, password: @escaping () async throws -> String? = { nil }) throws {
        try profile.validate()
        guard profile.provider != SSHWebDAVBackend.provider else { throw SSHSyncExtensionError.invalid }
        self.profile = profile; self.registry = registry; self.timeout = timeout; self.password = password
        identifier = profile.provider
        installation = try registry.installation(identifier)
        target = try registry.configuration(profile)
        info = try SSHSyncExtensionProtocol.info(installation.capabilities)
        guard info.authentication.contains(target.authentication) else { throw SSHSyncExtensionError.invalid }
    }

    func failure(_ error: Error) -> SSHSyncFailure {
        if let error = error as? SSHSyncExtensionError { return error.failure }
        if let failure = error as? SSHSyncFailure, failure.kind == .unsupported, failure.detail == nil {
            return .init(kind: .unsupported, detail: L10n.tr("The sync extension could not verify this WebDAV service's directory responses, strong ETags or conditional writes. Check the server address and service compatibility. Local data was preserved."))
        }
        return SSHSyncFailure.classify(error)
    }
    private var identity: String {
        get throws {
            "extension-v1:" + SHA256.hash(data: try SSHSyncCodec.encode(target)).map { String(format: "%02x", $0) }.joined()
        }
    }
    func account() async throws -> String {
        try await registry.verify(installation, configuration: target, profile: profile)
        return try identity
    }
    func fetch(account: String) async throws -> SSHSyncRemote? {
        guard case .fetched(let remote) = try await perform(.fetch, account: account) else { throw SSHSyncExtensionError.invalid }
        return remote
    }
    func save(_ bytes: Data, replacing revision: Data?, account: String) async throws {
        guard case .saved = try await perform(.save, account: account, bytes: bytes, revision: revision) else { throw SSHSyncExtensionError.invalid }
    }
    func probe() async throws {
        guard case .probed = try await perform(.probe, account: identity) else { throw SSHSyncExtensionError.invalid }
    }
    private func perform(_ operation: SSHSyncExtensionProtocol.Operation, account: String, bytes: Data? = nil,
                         revision: Data? = nil) async throws -> SSHSyncExtensionProtocol.Result {
        guard try account == identity else { throw SSHSyncError.accountChanged }
        try await registry.verify(installation, configuration: target, profile: profile)
        let secret = target.authentication == "password" ? try await password() : nil
        try Task.checkCancellation()
        let id = UUID()
        let input = try SSHSyncExtensionProtocol.request(id: id, operation: operation, target: target, password: secret, bytes: bytes, revision: revision)
        try await registry.verify(installation, configuration: target, profile: profile)
        let data = try await SSHSyncExtensionProcess.run(executable: registry.executable(installation), arguments: ["--ion-sync-request"], input: input, timeout: timeout)
        try await registry.verify(installation, configuration: target, profile: profile)
        return try SSHSyncExtensionProtocol.response(data, id: id, operation: operation)
    }
}

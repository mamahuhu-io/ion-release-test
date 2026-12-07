import CryptoKit
import Foundation
import IonDAV

/// Records the exact built-in destination approved during setup.
struct SSHWebDAVRoute: Codable, Equatable {
    let version: Int
    let profile: SSHSyncTargetProfile
    let configuration: SSHSyncExtensionConfiguration
    let account: String

    init(profile: SSHSyncTargetProfile, configuration: SSHSyncExtensionConfiguration) throws {
        try configuration.validate()
        guard profile.id == configuration.profileID, profile.provider == SSHWebDAVBackend.provider,
              profile.provider == configuration.provider, configuration.authentication == "password" else {
            throw SSHSyncError.invalid
        }
        version = 1
        self.profile = profile
        self.configuration = configuration
        account = "extension-v1:" + Self.digest(try SSHSyncCodec.encode(configuration))
        _ = try target()
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func target() throws -> Data {
        let fields: [String: Any] = [
            "version": 1, "provider": configuration.provider, "namespace": configuration.namespace,
            "username": configuration.username, "authentication": configuration.authentication,
            "policy": "canonical-v1", "profile_id": profile.id.uuidString,
            "endpoint": configuration.endpoint, "directory": configuration.directory
        ]
        let bytes = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        var options = ion_dav_options()
        options.struct_size = UInt32(MemoryLayout<ion_dav_options>.size)
        options.abi_version = ION_DAV_ABI_VERSION
        options.kind = SharedDAVClient.Kind.fetch.rawValue
        // Validation destroys the handle without issuing a request.
        options.nonce.0 = 1
        var operation: OpaquePointer?
        let status = bytes.withUnsafeBytes {
            options.target_json = ion_dav_bytes(data: $0.bindMemory(to: UInt8.self).baseAddress, length: UInt64($0.count))
            return ion_dav_create(&options, &operation)
        }
        guard status == 0, let operation else { throw SSHSyncError.invalid }
        ion_dav_destroy(operation)
        return bytes
    }

    func validate(profile: SSHSyncTargetProfile, configuration: SSHSyncExtensionConfiguration) throws {
        // Renaming the display label is independent of the target's identity.
        guard version == 1, self.profile.id == profile.id, self.profile.provider == profile.provider,
              self.configuration == configuration else { throw SSHSyncError.accountChanged }
        let expected = try Self(profile: self.profile, configuration: configuration)
        guard self == expected else { throw SSHSyncError.accountChanged }
    }
}

@MainActor
final class SSHWebDAVBackend: SSHVaultSyncBackend {
    nonisolated static let provider = "io.mamahuhu.ion.sync.webdav"
    let identifier = SSHWebDAVBackend.provider
    private let profile: SSHSyncTargetProfile
    private let registry: SSHSyncExtensionRegistry
    private let configuration: SSHSyncExtensionConfiguration
    private let reviewingDraft: Bool
    private let credential: () throws -> String?
    var accountChangeNotification: Notification.Name? { registry.notification(provider: identifier) }

    init(profile: SSHSyncTargetProfile, registry: SSHSyncExtensionRegistry,
         reviewingDraft: Bool = false, credential: (() throws -> String?)? = nil) throws {
        self.profile = profile
        self.registry = registry
        self.reviewingDraft = reviewingDraft
        configuration = try registry.configuration(profile)
        let target = configuration
        self.credential = credential ?? { try SSHSyncExtensionCredentials().read(target) }
    }

    private func route() throws -> SSHWebDAVRoute {
        guard try registry.configuration(profile) == configuration else { throw SSHSyncError.accountChanged }
        if let route = try registry.webDAVRoute(profile) { return route }
        guard reviewingDraft else { throw SSHSyncFailure(kind: .targetChanged) }
        return try SSHWebDAVRoute(profile: profile, configuration: configuration)
    }

    func account() async throws -> String {
        let route = try route()
        _ = try password()
        return route.account
    }

    func probe() async throws {
        let account = try await account()
        _ = try await perform(.probe, account: account)
    }

    func fetch(account: String) async throws -> SSHSyncRemote? {
        let result = try await perform(.fetch, account: account)
        guard result.flags & UInt32(ION_DAV_FLAG_REMOTE_PRESENT) != 0 else {
            guard result.body.isEmpty, result.revision.isEmpty else { throw SSHSyncError.invalid }
            return nil
        }
        let remote = SSHSyncRemote(bytes: result.body, revision: result.revision)
        try remote.validate()
        return remote
    }

    func save(_ bytes: Data, replacing revision: Data?, account: String) async throws {
        _ = try await perform(.save, account: account, bytes: bytes, revision: revision ?? Data())
    }

    private func password() throws -> String {
        guard let password = try credential(), !password.isEmpty else { throw SSHSyncFailure(kind: .authentication) }
        return password
    }

    private func perform(_ kind: SharedDAVClient.Kind, account: String, bytes: Data = Data(),
                         revision: Data = Data()) async throws -> SharedDAVResult {
        let route = try route()
        guard account == route.account else { throw SSHSyncError.accountChanged }
        try Task.checkCancellation()
        let result: SharedDAVResult
        do {
            result = try await SharedDAVClient.run(kind: kind, target: route.target(), ciphertext: bytes, revision: revision,
                                                  username: configuration.username, password: password())
        } catch is SharedDAVBridgeError {
            throw SSHSyncError.invalid
        }
        try Task.checkCancellation()
        guard try self.route() == route else { throw SSHSyncError.accountChanged }
        if let code = result.errorCode { throw Self.failure(code, retry: result.retryAfterSeconds) }
        return result
    }

    private static func failure(_ code: String, retry: UInt32) -> Error {
        let kind: SSHSyncFailure.Kind
        switch code {
        case "cancelled": return CancellationError()
        case "authentication": kind = .authentication
        case "permission", "tls": kind = .permission
        case "target_changed": kind = .targetChanged
        case "remote_changed": kind = .remoteChanged
        case "write_locked":
            return SSHSyncFailure(kind: .remoteChanged, detail: L10n.tr("WebDAV 写入已锁定。请先重试；如果持续锁定，请联系服务管理员。本机修改已保留。"))
        case "quota": kind = .quota
        case "rate_limited": kind = .rateLimited
        case "service_unavailable": kind = .serviceUnavailable
        case "timeout": kind = .timeout
        case "offline": kind = .offline
        case "unsupported", "unsafe_replace", "unsafe_create", "unsafe_conditions": kind = .unsupported
        default: kind = .invalid
        }
        return SSHSyncFailure(kind: kind, retryAfter: retry == 0 ? nil : TimeInterval(retry))
    }
}

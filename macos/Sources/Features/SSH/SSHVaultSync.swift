import CryptoKit
import Foundation

/// Backend-neutral protocol. Providers only receive ciphertext and opaque revisions.
@MainActor
protocol SSHVaultSyncBackend {
    var identifier: String { get }
    var accountChangeNotification: Notification.Name? { get }
    func failure(_ error: Error) -> SSHSyncFailure
    func account() async throws -> String
    func probe() async throws
    func fetch(account: String) async throws -> SSHSyncRemote?
    /// nil means create only if absent; a revision means atomic compare-and-save.
    /// Never fall back to an unconditional overwrite. A thrown write can already
    /// have committed remotely; the controller retains pending revisions to reconcile it.
    func save(_ bytes: Data, replacing revision: Data?, account: String) async throws
}

extension SSHVaultSyncBackend {
    var accountChangeNotification: Notification.Name? { nil }
    func probe() async throws { let account = try await account(); _ = try await fetch(account: account) }
    func failure(_ error: Error) -> SSHSyncFailure { SSHSyncFailure.classify(error) }
}

struct SSHSyncRemote {
    let bytes: Data
    let revision: Data

    func validate() throws {
        guard !bytes.isEmpty, bytes.count <= 32 * 1024 * 1024,
              !revision.isEmpty, revision.count <= 64 * 1024 else { throw SSHSyncError.invalid }
    }
}

enum SSHSyncError: LocalizedError {
    case unavailable, accountChanged, remoteChanged, differentVault, invalid, conflicts, localChanged
    var errorDescription: String? {
        switch self {
        case .unavailable: L10n.tr("The sync service is unavailable. Review its connection and account configuration.")
        case .accountChanged: L10n.tr("The sync target, account or environment changed. Sync stopped; local data was preserved. Review the target before reconnecting.")
        case .remoteChanged: L10n.tr("Another device updated the remote vault. Your local changes are retained; sync will retry.")
        case .differentVault: L10n.tr("The sync target contains another vault. Join it to preview and merge; nothing was overwritten.")
        case .invalid: L10n.tr("The sync data is unsupported, damaged or too large. Local data was preserved.")
        case .conflicts: L10n.tr("Concurrent changes need review before syncing.")
        case .localChanged: L10n.tr("The local vault changed during sync. Changes were retained; try again.")
        }
    }
}

struct SSHSyncFailure: Error {
    enum Kind { case offline, authentication, targetChanged, remoteChanged, localChanged, conflicts, quota, rateLimited, serviceUnavailable, timeout, permission, invalid, unsupported, other }
    let kind: Kind
    var retryAfter: TimeInterval?
    var detail: String?
    var requiresUserAction: Bool {
        [.authentication, .targetChanged, .quota, .permission, .invalid, .unsupported, .other].contains(kind)
    }

    func message(service: String) -> String {
        if let detail { return detail }
        switch kind {
        case .offline: return L10n.tr("Offline · local changes retained. Sync will retry.")
        case .authentication: return L10n.tr("Sign in to \(service) or review its credentials. Local data was preserved.")
        case .targetChanged: return SSHSyncError.accountChanged.localizedDescription
        case .remoteChanged: return SSHSyncError.remoteChanged.localizedDescription
        case .localChanged: return SSHSyncError.localChanged.localizedDescription
        case .conflicts: return SSHSyncError.conflicts.localizedDescription
        case .quota: return L10n.tr("\(service) storage is full. Local changes retained; free storage and retry.")
        case .rateLimited, .serviceUnavailable: return L10n.tr("\(service) is busy. Local changes retained; sync will retry.")
        case .timeout: return L10n.tr("Sync timed out; a remote write may have completed. Local changes retained; sync will check again.")
        case .permission: return L10n.tr("\(service) denied access. Review permissions; local data was preserved.")
        case .invalid: return SSHSyncError.invalid.localizedDescription
        case .unsupported: return L10n.tr("This sync provider is not installed or supported. Local data was preserved.")
        case .other: return L10n.tr("Sync could not finish. Local changes retained; review the configuration and retry.")
        }
    }

    static func classify(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        if let error = error as? SSHSyncError {
            switch error {
            case .accountChanged: return .init(kind: .targetChanged)
            case .remoteChanged: return .init(kind: .remoteChanged)
            case .localChanged: return .init(kind: .localChanged)
            case .conflicts: return .init(kind: .conflicts)
            case .invalid: return .init(kind: .invalid)
            case .unavailable: return .init(kind: .serviceUnavailable, detail: error.localizedDescription)
            default: return .init(kind: .other, detail: error.localizedDescription)
            }
        }
        if let error = error as? SSHVaultError, case .locked = error {
            return .init(kind: .localChanged, detail: error.localizedDescription)
        }
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return .init(kind: .timeout)
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .init(kind: .offline)
            case .userAuthenticationRequired, .userCancelledAuthentication: return .init(kind: .authentication)
            default: return .init(kind: .other)
            }
        }
        // Only known local errors may provide their descriptive text. Backend
        // diagnostics can contain credentials or URLs and must be mapped explicitly.
        if error is SSHVaultError || error is SSHCatalogError || error is SSHHostStoreError {
            return .init(kind: .other, detail: error.localizedDescription)
        }
        return .init(kind: .other)
    }
}

/// Local selection metadata, not credentials or the synced business document.
struct SSHSyncTargetProfile: Codable, Equatable {
    var id: UUID
    var provider: String
    var displayName: String
    static let icloud = Self(id: UUID(uuidString: "7EC23723-18CB-4B71-9DFC-E1640A091C01")!, provider: "icloud-v1", displayName: "iCloud")

    func validate() throws {
        guard provider.range(of: "^[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil,
              !displayName.isEmpty, displayName.utf8.count <= 128,
              displayName.rangeOfCharacter(from: .controlCharacters) == nil,
              provider != Self.icloud.provider || self == Self.icloud else { throw SSHSyncError.invalid }
    }

    func matches(_ state: SSHVaultSyncState) -> Bool {
        state.backend == provider && (state.targetID == id || (state.targetID == nil && self == Self.icloud))
    }
}

@MainActor
final class SSHSyncTargetStore {
    private struct Document: Codable { var version = 1; var selected: SSHSyncTargetProfile }
    let url: URL
    init(url: URL) { self.url = url }

    func load() throws -> SSHSyncTargetProfile {
        guard exists else { return .icloud }
        try validateFile()
        let bytes = try Data(contentsOf: url)
        let document: Document
        do { document = try JSONDecoder().decode(Document.self, from: bytes) } catch { throw SSHSyncError.invalid }
        guard document.version == 1 else { throw SSHSyncError.invalid }
        try document.selected.validate()
        return document.selected
    }

    func save(_ profile: SSHSyncTargetProfile) throws {
        try profile.validate()
        if exists { try validateFile() }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try SSHSyncCodec.encode(Document(selected: profile)).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func validateFile() throws {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true,
              let size = values.fileSize, size <= 16 * 1024 else { throw SSHSyncError.invalid }
    }

    private var exists: Bool {
        FileManager.default.fileExists(atPath: url.path) ||
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType == .typeSymbolicLink
    }
}

@MainActor
struct SSHSyncBackendFactory {
    var makeExtension: ((SSHSyncTargetProfile) throws -> any SSHVaultSyncBackend)?

    func make(_ profile: SSHSyncTargetProfile) throws -> any SSHVaultSyncBackend {
        try profile.validate()
        if profile == .icloud { return SSHVaultCloudKit() }
        guard let makeExtension else { throw SSHSyncFailure(kind: .unsupported) }
        let backend = try makeExtension(profile)
        guard backend.identifier == profile.provider else { throw SSHSyncError.invalid }
        return backend
    }
}

@MainActor
struct SSHUnavailableSyncBackend: SSHVaultSyncBackend {
    let identifier: String
    func account() async throws -> String { throw SSHSyncFailure(kind: .unsupported) }
    func fetch(account: String) async throws -> SSHSyncRemote? { throw SSHSyncFailure(kind: .unsupported) }
    func save(_ bytes: Data, replacing revision: Data?, account: String) async throws { throw SSHSyncFailure(kind: .unsupported) }
}

struct SSHSyncEntry: Codable, Equatable {
    var revision = UUID()
    var body: Data? // nil is a durable deletion marker, not an absent record.
    var previous: Data?
}

struct SSHSyncDocument: Codable, Equatable {
    var version = 1
    var entries: [String: SSHSyncEntry] = [:]
    static let limit = 16 * 1024 * 1024

    func validate() throws {
        guard version == 1, entries.count <= 50000 else { throw SSHSyncError.invalid }
        for (id, entry) in entries {
            let parts = id.split(separator: ":")
            guard parts.count == 2, ["host", "group"].contains(String(parts[0])), UUID(uuidString: String(parts[1])) != nil,
                  (entry.body?.count ?? 0) <= 32768, (entry.previous?.count ?? 0) <= 32768 else { throw SSHSyncError.invalid }
            for body in [entry.body, entry.previous].compactMap({ $0 }) {
                if parts[0] == "host" {
                    let host = try JSONDecoder().decode(SSHSyncHost.self, from: body)
                    guard host.id.uuidString == parts[1], host.connection.identityFile.isEmpty else { throw SSHSyncError.invalid }
                    guard host.shareCredentials || (host.password == nil && host.keyPassphrase == nil) else { throw SSHSyncError.invalid }
                } else {
                    let group = try JSONDecoder().decode(SSHHostGroup.self, from: body)
                    guard group.id.uuidString == parts[1] else { throw SSHSyncError.invalid }
                }
            }
        }
    }
}

/// Deliberately excludes local source paths, recent-use dates, device bindings,
/// migration archives and private-key contents.
struct SSHSyncHost: Codable, Equatable {
    var id: UUID
    var connection: SSHManagedHost
    var authentication: SSHVaultHost.Authentication
    var displayName: String
    var groupID: UUID?
    var tags: [String]
    var favorite: Bool
    var shareCredentials: Bool
    var password: String?
    var keyPassphrase: String?
}

struct SSHSyncKeyHeader: Codable, Equatable {
    var id: UUID
    var salt: Data
    var iterations: Int
    var passwordWrap: Data
    var recoveryWrap: Data
    init(_ envelope: SSHVaultEnvelope) {
        id = envelope.id; salt = envelope.salt; iterations = envelope.iterations
        passwordWrap = envelope.passwordWrap; recoveryWrap = envelope.recoveryWrap
    }
    func envelope(ciphertext: Data) -> SSHVaultEnvelope {
        SSHVaultEnvelope(id: id, salt: salt, iterations: iterations, passwordWrap: passwordWrap, recoveryWrap: recoveryWrap, ciphertext: ciphertext)
    }
}

struct SSHVaultSyncState: Codable, Equatable {
    var enabled = false
    var backend: String
    var account: String
    var base = SSHSyncDocument()
    var pending: SSHSyncDocument?
    var header: SSHSyncKeyHeader?
    var lastSuccess: Date?
    var targetID: UUID?
}

struct SSHSyncConflict: Identifiable {
    let id: String
    let local: SSHSyncEntry?
    let remote: SSHSyncEntry?
    var title: String {
        guard let body = local?.body ?? remote?.body else { return L10n.tr("Deleted item") }
        if id.hasPrefix("host:"), let host = try? JSONDecoder().decode(SSHSyncHost.self, from: body) { return host.connection.alias }
        return (try? JSONDecoder().decode(SSHHostGroup.self, from: body).name) ?? L10n.tr("Connection group")
    }
    var localSummary: String { Self.summary(local) }
    var remoteSummary: String { Self.summary(remote) }
    private static func summary(_ entry: SSHSyncEntry?) -> String {
        guard let body = entry?.body else { return L10n.tr("Deleted") }
        if let host = try? JSONDecoder().decode(SSHSyncHost.self, from: body) {
            return "\(host.connection.user)@\(host.connection.hostname):\(host.connection.port) · \(host.authentication.rawValue) · \(host.displayName) · \(host.tags.joined(separator: ", ")) · " + (host.shareCredentials ? L10n.tr("credentials shared") : L10n.tr("credentials local"))
        }
        return (try? JSONDecoder().decode(SSHHostGroup.self, from: body).name) ?? L10n.tr("Connection group")
    }
}

struct SSHSyncMerge {
    var document: SSHSyncDocument
    var conflicts: [SSHSyncConflict]
}

enum SSHSyncCodec {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    static func project(_ payload: SSHVaultPayload) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let records = Dictionary(payload.catalog.hosts.filter { $0.origin == .managed }.map { ($0.alias, $0) }, uniquingKeysWith: { first, _ in first })
        for group in payload.catalog.groups { result["group:" + group.id.uuidString] = try encode(group) }
        for profile in payload.hosts {
            guard let record = records[profile.connection.alias] else { throw SSHSyncError.invalid }
            var connection = profile.connection; connection.identityFile = ""
            let share = profile.syncCredentials == true
            let host = SSHSyncHost(id: record.id, connection: connection, authentication: profile.authentication,
                displayName: record.displayName, groupID: record.groupID, tags: record.tags, favorite: record.favorite,
                shareCredentials: share, password: share ? profile.password : nil, keyPassphrase: share ? profile.keyPassphrase : nil)
            result["host:" + record.id.uuidString] = try encode(host)
        }
        return result
    }

    static func stage(_ bodies: [String: Data], state: SSHVaultSyncState) -> SSHSyncDocument {
        var local = state.base
        for id in Set(local.entries.keys).union(bodies.keys) where local.entries[id]?.body != bodies[id] {
            if let pending = state.pending?.entries[id], pending.body == bodies[id] {
                local.entries[id] = pending
            } else { local.entries[id] = SSHSyncEntry(body: bodies[id], previous: bodies[id] == nil ? state.base.entries[id]?.body : nil) }
        }
        return local
    }

    static func merge(base: SSHSyncDocument, local: SSHSyncDocument, remote: SSHSyncDocument,
                      pending: SSHSyncDocument? = nil, choices: [String: Bool] = [:]) -> SSHSyncMerge {
        var result = SSHSyncMerge(document: remote, conflicts: [])
        for id in Set(base.entries.keys).union(local.entries.keys).union(remote.entries.keys).sorted() {
            let lhs = local.entries[id], rhs = remote.entries[id]
            // A timed-out write may already have committed. Its persisted pending
            // revision is an ancestor, so a later local edit must not conflict with itself.
            let ancestor = rhs != nil && pending?.entries[id] == rhs ? rhs : base.entries[id]
            if lhs == rhs || lhs == ancestor { result.document.entries[id] = rhs } else if rhs == ancestor || lhs?.body == rhs?.body { result.document.entries[id] = lhs } else if let keepLocal = choices[id] { result.document.entries[id] = keepLocal ? lhs : rhs } else { result.conflicts.append(.init(id: id, local: lhs, remote: rhs)) }
        }
        return result
    }

    @MainActor static func apply(_ document: SSHSyncDocument, to original: SSHVaultPayload, source: String) throws -> SSHVaultPayload {
        try document.validate()
        var result = original
        let records = Dictionary(original.catalog.hosts.filter { $0.origin == .managed }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let profiles = Dictionary(original.hosts.map { ($0.connection.alias, $0) }, uniquingKeysWith: { first, _ in first })
        result.catalog.groups = []
        result.catalog.hosts.removeAll { $0.origin == .managed }
        result.hosts = []
        for (id, entry) in document.entries.sorted(by: { $0.key < $1.key }) {
            guard let body = entry.body else { continue }
            if id.hasPrefix("group:") { result.catalog.groups.append(try JSONDecoder().decode(SSHHostGroup.self, from: body)); continue }
            let shared = try JSONDecoder().decode(SSHSyncHost.self, from: body)
            let oldRecord = records[shared.id]
            let local = oldRecord.flatMap { profiles[$0.alias] }
            let sameDestination = local.map {
                $0.connection.hostname == shared.connection.hostname && $0.connection.user == shared.connection.user &&
                $0.connection.port == shared.connection.port && $0.connection.proxyJump == shared.connection.proxyJump &&
                $0.authentication == shared.authentication
            } ?? false
            var connection = shared.connection
            connection.identityFile = local?.connection.identityFile ?? ""
            var profile = SSHVaultHost(connection: connection, authentication: shared.authentication)
            profile.requiresKeyBinding = shared.authentication == .privateKey && connection.identityFile.isEmpty
            profile.syncCredentials = shared.shareCredentials
            profile.password = shared.shareCredentials ? shared.password : (sameDestination ? local?.password : nil)
            profile.keyPassphrase = shared.shareCredentials ? shared.keyPassphrase : (sameDestination ? local?.keyPassphrase : nil)
            result.hosts.append(profile)
            var record = SSHHostRecord(id: shared.id, alias: connection.alias, source: source, origin: .managed)
            record.displayName = shared.displayName; record.groupID = shared.groupID; record.tags = shared.tags; record.favorite = shared.favorite
            record.lastConnected = oldRecord?.lastConnected; record.credential = oldRecord?.credential
            result.catalog.hosts.append(record)
        }
        var aliases = Set<String>()
        for host in result.hosts where !aliases.insert(host.connection.alias).inserted {
            throw SSHCatalogError.invalid(L10n.tr("Two synced connections use alias '\(host.connection.alias)'. Rename one locally before merging; neither copy was overwritten."))
        }
        if let duplicate = original.catalog.hosts.first(where: { $0.origin == .external && aliases.contains($0.alias) }) {
            throw SSHCatalogError.invalid(L10n.tr("Synced alias '\(duplicate.alias)' conflicts with a local external SSH configuration. Rename or import it before merging."))
        }
        // Deleted groups can leave a locally owned external host referring to them.
        let groups = Set(result.catalog.groups.map(\.id))
        for index in result.catalog.hosts.indices where result.catalog.hosts[index].origin == .external {
            if let group = result.catalog.hosts[index].groupID, !groups.contains(group) { result.catalog.hosts[index].groupID = nil }
        }
        try SSHVault.validate(result)
        return result
    }
}

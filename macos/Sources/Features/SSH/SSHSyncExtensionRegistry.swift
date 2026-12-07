import Combine
import Darwin
import Foundation

struct SSHSyncExtensionInstallation: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let identity: SSHSyncExtensionIdentity
    let provider: String
    let capabilities: Data
    let confirmedAt: Date
    var name: String { (try? SSHSyncExtensionProtocol.info(capabilities).name) ?? provider }
}

@MainActor
final class SSHSyncExtensionRegistry: ObservableObject {
    private struct Document: Codable { var version = 1; var installations: [SSHSyncExtensionInstallation] }
    let directory: URL
    let namespace: String
    private let notificationID = UUID()
    @Published private(set) var installations: [SSHSyncExtensionInstallation] = []
    @Published private(set) var candidate: SSHSyncExtensionIdentity?
    @Published private(set) var busy = false
    @Published private(set) var status = L10n.tr("Add a sync extension. No program runs until you confirm verification.")
    private var generation = UUID()

    init(directory: URL, namespace: String? = nil) {
        self.directory = directory
        self.namespace = namespace ?? (Bundle.main.bundleIdentifier == "io.mamahuhu.ion" ? "production" : "development")
        do { installations = try load() } catch { status = SSHSyncExtensionError.invalid.localizedDescription }
    }
    private var recordURL: URL { directory.appendingPathComponent("installations-v1.json") }
    func executable(_ record: SSHSyncExtensionInstallation) -> URL { directory.appendingPathComponent("programs").appendingPathComponent(record.identity.digest) }
    func notification(provider: String) -> Notification.Name { .init("IonSyncExtensionChanged.\(notificationID.uuidString).\(provider)") }

    func select(_ path: String) async {
        generation = UUID(); let token = generation
        candidate = nil; busy = true
        defer { if generation == token { busy = false } }
        do {
            let (identity, _) = try await SSHSyncExtensionTrust.inspect(path)
            try Task.checkCancellation(); guard generation == token else { return }
            candidate = identity
            status = L10n.tr("Custom executable. Confirm trust to run its capability command.")
        } catch {
            guard generation == token else { return }
            status = (error as? SSHSyncExtensionError)?.localizedDescription ?? SSHSyncExtensionError.unavailable.localizedDescription
        }
    }

    /// UI calls only after an explicit trust/verification confirmation.
    func trustAndInstall() async {
        guard let candidate, !busy else { return }
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        do {
            let (identity, bytes) = try await SSHSyncExtensionTrust.inspect(candidate.path)
            guard identity == candidate else { throw SSHSyncExtensionError.changed }
            try await SSHSyncExtensionTrust.checkSystemPolicy(identity)
            let executable = try await SSHSyncExtensionTrust.install(bytes, identity: identity, directory: directory.appendingPathComponent("programs"))
            try await SSHSyncExtensionTrust.verify(identity, executable: executable)
            let output = try await SSHSyncExtensionProcess.run(executable: executable, arguments: ["--ion-sync-info"], limit: SSHSyncExtensionProtocol.infoLimit, timeout: 10)
            let info = try SSHSyncExtensionProtocol.info(output)
            guard info.provider != SSHWebDAVBackend.provider else { throw SSHSyncExtensionError.invalid }
            try await SSHSyncExtensionTrust.verify(identity, executable: executable)
            try Task.checkCancellation(); guard generation == token else { return }
            var records = try load()
            records.removeAll { $0.provider == info.provider }
            records.append(.init(id: UUID(), identity: identity, provider: info.provider, capabilities: info.encoded, confirmedAt: Date()))
            guard records.count <= 16 else { throw SSHSyncExtensionError.outputLimit }
            try persist(records)
            cleanPrograms(keeping: records)
            installations = records; self.candidate = nil
            status = L10n.tr("Ready · \(info.name) \(info.version). Server configuration is provided separately.")
            NotificationCenter.default.post(name: notification(provider: info.provider), object: self)
        } catch is CancellationError {
            if generation == token { status = L10n.tr("Verification cancelled. No new extension was enabled.") }
        } catch {
            guard generation == token else { return }
            status = (error as? SSHSyncExtensionError)?.localizedDescription ?? SSHSyncExtensionError.failed.localizedDescription
        }
    }

    func cancel() { generation = UUID(); candidate = nil; busy = false }

    func remove(_ provider: String) throws {
        guard !busy else { throw SSHSyncError.localChanged }
        var records = try load()
        records.removeAll { $0.provider == provider }
        try persist(records)
        cleanPrograms(keeping: records)
        installations = records
        status = L10n.tr("Extension registration removed. Local vault and cloud data were kept.")
        NotificationCenter.default.post(name: notification(provider: provider), object: self)
    }

    func installation(_ provider: String) throws -> SSHSyncExtensionInstallation {
        guard let record = try load().first(where: { $0.provider == provider }) else { throw SSHSyncExtensionError.untrusted }
        return record
    }

    /// A draft has a fresh ID and cannot be an already selected target. Do not invalidate
    /// another active target merely because it uses the same provider.
    func stage(_ configuration: SSHSyncExtensionConfiguration) throws {
        guard !FileManager.default.fileExists(atPath: configurationURL(configuration.profileID).path) else { throw SSHSyncExtensionError.changed }
        try configure(configuration, notify: false)
    }

    func discardDraft(_ configuration: SSHSyncExtensionConfiguration) {
        let profile = SSHSyncTargetProfile(id: configuration.profileID, provider: configuration.provider, displayName: L10n.tr("Draft"))
        guard (try? self.configuration(profile)) == configuration else { return }
        if profile.provider == SSHWebDAVBackend.provider {
            try? FileManager.default.removeItem(at: webDAVRouteURL(profile.id))
        }
        try? FileManager.default.removeItem(at: configurationURL(configuration.profileID))
    }

    func webDAVRoute(_ profile: SSHSyncTargetProfile) throws -> SSHWebDAVRoute? {
        guard profile.provider == SSHWebDAVBackend.provider else { return nil }
        let url = webDAVRouteURL(profile.id)
        guard FileManager.default.fileExists(atPath: url.path) ||
                (try? FileManager.default.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType == .typeSymbolicLink else {
            return nil
        }
        let data = try read(url, limit: 64 * 1024)
        guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(fields.keys) == ["version", "profile", "configuration", "account"] else {
            throw SSHSyncFailure(kind: .targetChanged)
        }
        let route = try JSONDecoder().decode(SSHWebDAVRoute.self, from: data)
        try route.validate(profile: profile, configuration: configuration(profile))
        return route
    }

    func registerBuiltInWebDAV(_ profile: SSHSyncTargetProfile) throws {
        if try webDAVRoute(profile) != nil { return }
        try publishWebDAVRoute(SSHWebDAVRoute(profile: profile, configuration: configuration(profile)))
    }

    private func webDAVRouteURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("webdav-route-\(id.uuidString).json")
    }

    private func publishWebDAVRoute(_ route: SSHWebDAVRoute) throws {
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw SSHSyncError.invalid }
        let file = webDAVRouteURL(route.profile.id)
        let staged = directory.appendingPathComponent(".webdav-route-\(UUID().uuidString).tmp")
        let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? FileManager.default.removeItem(at: staged) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: SSHSyncCodec.encode(route))
        try handle.synchronize()
        try handle.close()
        // Same-directory rename publishes the whole receipt, with final permissions.
        try FileManager.default.moveItem(at: staged, to: file)
    }

    func configure(_ configuration: SSHSyncExtensionConfiguration) throws { try configure(configuration, notify: true) }

    private func configure(_ configuration: SSHSyncExtensionConfiguration, notify: Bool) throws {
        try configuration.validate()
        guard configuration.namespace == namespace else { throw SSHSyncError.accountChanged }
        let url = configurationURL(configuration.profileID)
        if FileManager.default.fileExists(atPath: url.path) { _ = try read(url, limit: 16 * 1024) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try SSHSyncCodec.encode(configuration).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        if notify { NotificationCenter.default.post(name: notification(provider: configuration.provider), object: self) }
    }

    func configuration(_ profile: SSHSyncTargetProfile) throws -> SSHSyncExtensionConfiguration {
        let value = try JSONDecoder().decode(SSHSyncExtensionConfiguration.self, from: read(configurationURL(profile.id), limit: 16 * 1024))
        try value.validate()
        guard value.profileID == profile.id, value.provider == profile.provider, value.namespace == namespace else { throw SSHSyncError.accountChanged }
        return value
    }

    func verify(_ record: SSHSyncExtensionInstallation, configuration: SSHSyncExtensionConfiguration, profile: SSHSyncTargetProfile) async throws {
        guard try installation(profile.provider) == record, try self.configuration(profile) == configuration else { throw SSHSyncExtensionError.changed }
        try await SSHSyncExtensionTrust.verify(record.identity, executable: executable(record))
        try Task.checkCancellation()
        guard try installation(profile.provider) == record, try self.configuration(profile) == configuration else { throw SSHSyncExtensionError.changed }
    }

    private func configurationURL(_ id: UUID) -> URL { directory.appendingPathComponent("target-\(id.uuidString).json") }
    private func load() throws -> [SSHSyncExtensionInstallation] {
        guard FileManager.default.fileExists(atPath: recordURL.path) ||
                (try? FileManager.default.attributesOfItem(atPath: recordURL.path)[.type]) as? FileAttributeType == .typeSymbolicLink else { return [] }
        let document = try JSONDecoder().decode(Document.self, from: read(recordURL, limit: 4 * 1024 * 1024))
        guard document.version == 1, document.installations.count <= 16,
              Set(document.installations.map(\.provider)).count == document.installations.count else { throw SSHSyncExtensionError.invalid }
        for record in document.installations {
            let info = try SSHSyncExtensionProtocol.info(record.capabilities)
            guard info.provider == record.provider, record.identity.digest.count == 64,
                  record.identity.digest.allSatisfy({ $0.isHexDigit }), record.identity.path.hasPrefix("/"),
                  record.identity.resolved.hasPrefix("/") else { throw SSHSyncExtensionError.invalid }
        }
        return document.installations.filter { $0.provider != SSHWebDAVBackend.provider }
    }
    private func persist(_ records: [SSHSyncExtensionInstallation]) throws {
        if FileManager.default.fileExists(atPath: recordURL.path) { _ = try read(recordURL, limit: 4 * 1024 * 1024) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let bytes = try SSHSyncCodec.encode(Document(installations: records))
        guard bytes.count <= 4 * 1024 * 1024 else { throw SSHSyncExtensionError.outputLimit }
        try bytes.write(to: recordURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: recordURL.path)
    }
    private func read(_ url: URL, limit: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= limit else { throw SSHSyncExtensionError.invalid }
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var bytes = Data()
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard bytes.count + chunk.count <= limit else { throw SSHSyncExtensionError.outputLimit }
            bytes.append(chunk)
        }
        return bytes
    }
    private func cleanPrograms(keeping records: [SSHSyncExtensionInstallation]) {
        let keep = Set(records.map { $0.identity.digest })
        let programs = directory.appendingPathComponent("programs")
        guard (try? programs.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return }
        for file in (try? FileManager.default.contentsOfDirectory(at: programs, includingPropertiesForKeys: nil)) ?? [] {
            let name = file.lastPathComponent
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isRegularFile == true && values?.isSymbolicLink == false &&
                name.count == 64 && name.allSatisfy({ $0.isHexDigit }) && !keep.contains(name) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

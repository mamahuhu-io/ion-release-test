#if os(macOS)
import AppKit
import Combine

struct SFTPHighlighterIdentity: Codable, Equatable, Sendable {
    let path: String
    let resolved: String
    let digest: String
    let official: Bool
}
struct SFTPHighlighterTrustRecord: Codable, Sendable {
    let version: Int
    let identity: SFTPHighlighterIdentity
    let confirmedAt: Date
}
struct SFTPHighlighterSnapshot: Sendable {
    let identity: SFTPHighlighterIdentity
    let executable: URL
    let info: SFTPHighlighterInfo
    let generation: UUID
}

enum SFTPHighlighterTrust {
    // Current Ion Developer ID team. Self-reported extension metadata is never authority.
    static let officialRequirement = "identifier \"io.mamahuhu.ion.text-highlighter\" and anchor apple generic and certificate leaf[subject.OU] = \"NKK2FX4DG6\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    static func install(_ data: Data, identity: SFTPHighlighterIdentity, directory: URL) async throws -> URL {
        do { return try await ExtensionFileTrust.install(data, digest: identity.digest, directory: directory) } catch is ExtensionFileError {
            throw SFTPHighlighterError.changed
        }
    }

    static func inspect(_ path: String) async throws -> (SFTPHighlighterIdentity, Data) {
        let worker = Task.detached(priority: .utility) { () throws -> (SFTPHighlighterIdentity, Data) in
            try Task.checkCancellation()
            let original = URL(fileURLWithPath: path), url = original.resolvingSymlinksInPath()
            let file: (bytes: Data, digest: String, official: Bool)
            do { file = try ExtensionFileTrust.inspect(url, requirementText: officialRequirement) } catch let error as ExtensionFileError {
                switch error {
                case .unavailable: throw SFTPHighlighterError.unavailable
                case .signatureUnavailable, .changed: throw SFTPHighlighterError.failed
                }
            }
            return (.init(path: original.path, resolved: url.path, digest: file.digest, official: file.official), file.bytes)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
    static func checkSystemPolicy(_ identity: SFTPHighlighterIdentity) async throws {
        let quarantined = ExtensionFileTrust.isQuarantined([URL(fileURLWithPath: identity.resolved)])
        if quarantined {
            do {
                _ = try await SFTPHighlighterProcess.run(executable: URL(fileURLWithPath: "/usr/sbin/spctl"), arguments: ["--assess", "--type", "execute", identity.resolved], limit: 64 * 1024, timeout: 5)
            } catch is CancellationError { throw CancellationError() } catch { throw SFTPHighlighterError.systemPolicy }
        }
    }
    static func verify(_ snapshot: SFTPHighlighterSnapshot) async throws {
        do {
            try ExtensionFileTrust.validateInstalledFile(snapshot.executable)
            let (identity, _) = try await inspect(snapshot.identity.path)
            guard identity == snapshot.identity else { throw SFTPHighlighterError.changed }
            try await ExtensionFileTrust.verifyCopy(snapshot.executable, digest: identity.digest, official: identity.official, requirementText: officialRequirement)
            try await checkSystemPolicy(identity)
        } catch is CancellationError { throw CancellationError() } catch { throw SFTPHighlighterError.changed }
    }
}

@MainActor
final class SFTPHighlighterSettings: ObservableObject {
    static let shared = SFTPHighlighterSettings()
    static let changed = Notification.Name("IonTextHighlighterChanged")
    private let defaults: UserDefaults
    private let directory: URL
    private let enabledKey = "ion.textPreview.highlighter.enabled"
    private let pathKey = "ion.textPreview.highlighter.executablePath"
    @Published private(set) var path: String
    @Published private(set) var enabled: Bool
    @Published private(set) var info: SFTPHighlighterInfo?
    @Published private(set) var status = L10n.tr("Choose a standalone highlighter. Text stays plain by default.")
    @Published private(set) var busy = false
    @Published private(set) var identity: SFTPHighlighterIdentity?
    private var record: SFTPHighlighterTrustRecord?
    private var executable: URL?
    private(set) var generation = UUID()
    private var operation: Task<Void, Never>?
    var canRetestWithoutConfirmation: Bool { identity?.official == true || (identity != nil && record?.identity == identity) }
    var snapshot: SFTPHighlighterSnapshot? {
        guard enabled, let record, let executable, let info else { return nil }
        return .init(identity: record.identity, executable: executable, info: info, generation: generation)
    }
    init(defaults: UserDefaults = .standard, directory: URL? = nil, restore: Bool = true) {
        self.defaults = defaults
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ion/TextHighlighter/\(Bundle.main.bundleIdentifier ?? "command-line")")
        path = defaults.string(forKey: pathKey) ?? ""
        enabled = defaults.bool(forKey: enabledKey)
        if restore && enabled {
            operation = Task { [weak self] in await self?.restoreTrust() }
        }
    }
    private func announce() {
        generation = UUID()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
    func setEnabled(_ value: Bool) {
        guard !value || (record != nil && info != nil && !busy) else { status = L10n.tr("Trust and test the extension first."); return }
        enabled = value; defaults.set(value, forKey: enabledKey); announce()
        if let info {
            let label = value ? L10n.tr("Enabled") : L10n.tr("Ready · disabled")
            status = L10n.tr("\(label) · \(info.name) \(info.version) · \(info.languages.count) languages.")
        }
    }
    func identityChanged(generation: UUID) {
        guard self.generation == generation else { return }
        enabled = false; defaults.set(false, forKey: enabledKey); info = nil; record = nil; executable = nil; identity = nil
        status = L10n.tr("Extension identity or system policy changed. Select and verify it again."); announce()
    }
    func select(_ path: String) {
        operation?.cancel(); self.path = path; defaults.set(path, forKey: pathKey)
        enabled = false; defaults.set(false, forKey: enabledKey)
        record = nil; executable = nil; identity = nil; info = nil; busy = true
        announce(); let id = generation
        status = L10n.tr("Checking file identity. The program has not been run.")
        operation = Task { [weak self] in
            do {
                let (identity, _) = try await SFTPHighlighterTrust.inspect(path)
                guard let self, self.generation == id, !Task.isCancelled else { return }
                self.identity = identity; self.busy = false
                self.status = identity.official ? L10n.tr("Official Developer ID verified. Test to check compatibility.") : L10n.tr("Custom program. Confirm trust before testing or sending text.")
            } catch {
                guard let self, self.generation == id, !Task.isCancelled else { return }
                self.busy = false; self.status = error.localizedDescription
            }
        }
    }
    func remove() {
        operation?.cancel(); enabled = false; path = ""; identity = nil; info = nil; record = nil; executable = nil; busy = false
        defaults.removeObject(forKey: pathKey); defaults.set(false, forKey: enabledKey)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("trust-v1.json"))
        status = L10n.tr("Extension configuration removed. Text stays plain."); announce()
    }
    /// Called only after explicit custom-program confirmation, or official identity verification.
    func trustAndTest() {
        guard let identity, !busy else { return }
        operation?.cancel(); enabled = false; defaults.set(false, forKey: enabledKey); busy = true
        info = nil; record = nil; executable = nil; announce(); let id = generation
        status = L10n.tr("Testing compatibility with a built-in sample…")
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let (fresh, bytes) = try await SFTPHighlighterTrust.inspect(identity.path)
                guard fresh == identity else { throw SFTPHighlighterError.changed }
                try await SFTPHighlighterTrust.checkSystemPolicy(fresh)
                try Task.checkCancellation()
                guard self.generation == id else { return }
                let executable = try await SFTPHighlighterTrust.install(bytes, identity: fresh, directory: self.directory)
                let candidate = SFTPHighlighterSnapshot(identity: fresh, executable: executable, info: .init(name: "", version: "", languages: [], textLimit: 1, requestLimit: 1, responseLimit: 1, spanLimit: 1, budget: 1), generation: id)
                try await SFTPHighlighterTrust.verify(candidate)
                let data = try await SFTPHighlighterProcess.run(executable: executable, arguments: ["--ion-highlighter-info"], limit: 256 * 1024, timeout: 5)
                let info = try SFTPHighlighterProtocol.info(data)
                guard !info.languages.isEmpty else { throw SFTPHighlighterError.invalid }
                let testID = UUID().uuidString
                let input = try SFTPHighlighterProtocol.request(id: testID, language: info.languages[0].id, filename: "sample", text: "", info: info)
                let result = try await SFTPHighlighterProcess.run(executable: executable, arguments: ["--ion-highlighter-request"], input: input, limit: info.responseLimit, timeout: 3)
                let (sample, _) = try SFTPHighlighterProtocol.response(result, id: testID, language: info.languages[0].id, text: "", info: info)
                guard sample != nil else { throw SFTPHighlighterError.invalid }
                try Task.checkCancellation(); guard self.generation == id else { return }
                let record = SFTPHighlighterTrustRecord(version: 1, identity: fresh, confirmedAt: Date())
                try JSONEncoder().encode(record).write(to: self.directory.appendingPathComponent("trust-v1.json"), options: .atomic)
                self.record = record; self.executable = executable; self.info = info; self.busy = false
                self.status = L10n.tr("Ready · \(info.name) \(info.version) · \(info.languages.count) languages. Enable to use.")
                // Reproducible managed copies, never the user's selected program.
                for file in (try? FileManager.default.contentsOfDirectory(at: self.directory, includingPropertiesForKeys: nil)) ?? [] {
                    let name = file.lastPathComponent
                    if name != fresh.digest && name.count == 64 && name.allSatisfy({ $0.isHexDigit }) { try? FileManager.default.removeItem(at: file) }
                }
                self.announce()
            } catch {
                guard self.generation == id, !Task.isCancelled else { return }
                self.busy = false; self.status = error.localizedDescription; self.announce()
            }
        }
    }
    private func restoreTrust() async {
        busy = true; let id = generation
        do {
            let saved = try JSONDecoder().decode(SFTPHighlighterTrustRecord.self, from: Data(contentsOf: directory.appendingPathComponent("trust-v1.json")))
            guard saved.version == 1, saved.identity.path == path, saved.identity.digest.count == 64,
                  saved.identity.digest.allSatisfy({ $0.isHexDigit }) else { throw SFTPHighlighterError.untrusted }
            let executable = directory.appendingPathComponent(saved.identity.digest)
            let candidate = SFTPHighlighterSnapshot(identity: saved.identity, executable: executable, info: .init(name: "", version: "", languages: [], textLimit: 1, requestLimit: 1, responseLimit: 1, spanLimit: 1, budget: 1), generation: id)
            try await SFTPHighlighterTrust.verify(candidate)
            let data = try await SFTPHighlighterProcess.run(executable: executable, arguments: ["--ion-highlighter-info"], limit: 256 * 1024, timeout: 5)
            let info = try SFTPHighlighterProtocol.info(data)
            try Task.checkCancellation(); guard generation == id else { return }
            self.record = saved; self.identity = saved.identity; self.executable = executable; self.info = info; busy = false
            status = L10n.tr("Enabled · \(info.name) \(info.version) · \(info.languages.count) languages."); announce()
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            enabled = false; defaults.set(false, forKey: enabledKey); busy = false
            status = L10n.tr("Extension needs verification again. \(error.localizedDescription)"); announce()
        }
    }
    deinit { operation?.cancel() }
}
#endif

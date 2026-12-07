import Foundation

/// Organization storage uses the unlocked vault when present, otherwise a local plaintext catalog.
@MainActor
final class SSHHostCatalog {
    let url: URL
    private(set) var document = SSHHostCatalogDocument()
    private var savedBytes: Data?
    private var ready = false
    private var recordsByKey: [String: SSHHostRecord] = [:]
    private func indexRecords() { recordsByKey = Dictionary(uniqueKeysWithValues: document.hosts.map { ($0.source + "\n" + $0.alias, $0) }) }

    nonisolated static var defaultURL: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return root.appendingPathComponent("Ion/SSHHosts/\(Bundle.main.bundleIdentifier ?? "local")/catalog-v1.json")
    }

    var encryptedVault: SSHVault?
    init(url: URL = SSHHostCatalog.defaultURL) { self.url = url }

    func load() throws {
        if let vault = encryptedVault, vault.exists {
            guard let payload = vault.payload else {
                document = SSHHostCatalogDocument(); savedBytes = nil; ready = false; indexRecords()
                throw SSHVaultError.locked
            }
            document = payload.catalog; savedBytes = nil; ready = true; indexRecords(); return
        }
        let bytes = try diskBytes()
        let value = try bytes.map { try JSONDecoder().decode(SSHHostCatalogDocument.self, from: $0) } ?? SSHHostCatalogDocument()
        try Self.validate(value)
        document = value; savedBytes = bytes; ready = true; indexRecords()
    }

    func record(for host: SSHHost) -> SSHHostRecord? {
        if let record = recordsByKey[host.source.standardizedFileURL.path + "\n" + host.alias] { return record }
        // Managed records retain their UUID when a local storage path changes.
        return host.managed ? document.hosts.first { $0.origin == .managed && $0.alias == host.alias } : nil
    }

    func reconcile(_ hosts: [SSHHost], favorites: Set<String>, recent: [String]) throws {
        if !ready { try load() }
        var next = document
        for host in hosts {
            if record(for: host) != nil { continue }
            var record = SSHHostRecord(alias: host.alias, source: host.source.standardizedFileURL.path,
                                       origin: host.managed ? .managed : .external)
            if !next.migratedLegacyPreferences {
                record.favorite = favorites.contains(host.alias)
                if let index = recent.firstIndex(of: host.alias) { record.lastConnected = Date(timeIntervalSince1970: Double(recent.count - index)) }
            }
            next.hosts.append(record)
        }
        next.migratedLegacyPreferences = true
        if next != document { try save(next) }
    }

    func update(_ id: UUID, _ change: (inout SSHHostRecord) -> Void) throws {
        var next = document
        guard let index = next.hosts.firstIndex(where: { $0.id == id }) else { throw SSHCatalogError.invalid(L10n.tr("Host no longer exists. Reload the list.")) }
        change(&next.hosts[index])
        next.hosts[index].tags = Self.tags(next.hosts[index].tags.joined(separator: ","))
        try save(next)
    }

    func assign(_ ids: Set<UUID>, group: UUID?) throws {
        var next = document
        for index in next.hosts.indices where ids.contains(next.hosts[index].id) { next.hosts[index].groupID = group }
        try save(next)
    }

    func setTags(_ ids: Set<UUID>, tags: String) throws {
        var next = document
        for index in next.hosts.indices where ids.contains(next.hosts[index].id) { next.hosts[index].tags = Self.tags(tags) }
        try save(next)
    }

    func saveGroup(_ group: SSHHostGroup) throws {
        var next = document
        if let index = next.groups.firstIndex(where: { $0.id == group.id }) { next.groups[index] = group } else { next.groups.append(group) }
        try save(next)
    }

    func deleteGroup(_ id: UUID) throws {
        var next = document
        let parent = next.groups.first { $0.id == id }?.parentID
        next.groups.removeAll { $0.id == id }
        for index in next.groups.indices where next.groups[index].parentID == id { next.groups[index].parentID = parent }
        for index in next.hosts.indices where next.hosts[index].groupID == id { next.hosts[index].groupID = parent }
        try save(next)
    }

    func groupPath(_ id: UUID?) -> String {
        var names: [String] = [], current = id, seen = Set<UUID>()
        while let value = current, seen.insert(value).inserted,
              let group = document.groups.first(where: { $0.id == value }) {
            names.insert(group.name, at: 0); current = group.parentID
        }
        return names.joined(separator: " / ")
    }

    func belongs(_ record: SSHHostRecord, to id: UUID) -> Bool {
        var current = record.groupID, seen = Set<UUID>()
        while let value = current, seen.insert(value).inserted {
            if value == id { return true }
            current = document.groups.first { $0.id == value }?.parentID
        }
        return false
    }

    func remove(_ id: UUID) throws {
        var next = document; next.hosts.removeAll { $0.id == id }; try save(next)
    }

    func save(_ next: SSHHostCatalogDocument) throws {
        guard ready else { throw SSHCatalogError.invalid(L10n.tr("Organization data is unavailable. Reload before editing.")) }
        try Self.validate(next)
        if let vault = encryptedVault, vault.exists {
            guard vault.payload?.catalog == document else { throw SSHVaultError.changed }
            try vault.update { $0.catalog = next }
            document = next; indexRecords(); return
        }
        guard try diskBytes() == savedBytes else { throw SSHCatalogError.invalid(L10n.tr("Organization data changed in another window. Reload before editing.")) }
        let data = try JSONEncoder().encode(next)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let bytes = savedBytes { try Self.write(bytes, to: url.appendingPathExtension("bak")) }
        try Self.write(data, to: url)
        document = next; savedBytes = data; indexRecords()
    }

    private func diskBytes() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard ((attributes[.size] as? NSNumber)?.intValue ?? .max) <= 8 * 1024 * 1024 else { throw SSHCatalogError.invalid(L10n.tr("Organization data exceeds its size limit.")) }
        return try Data(contentsOf: url)
    }

    private static func write(_ bytes: Data, to url: URL) throws {
        try bytes.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    nonisolated static func tags(_ text: String) -> [String] { SSHCatalogValidation.tags(text) }
    nonisolated static func validate(_ value: SSHHostCatalogDocument) throws { try SSHCatalogValidation.validate(value) }

}

/// Conservative import: no ssh -G or execution of Match exec/ProxyCommand from untrusted input.
struct SSHHostImportRow: Identifiable {
    let id = UUID()
    var host: SSHManagedHost
    var selected = true
    var warning: String?
}

struct SSHHostImportPreview {
    var rows: [SSHHostImportRow] = []
    var notices: [String] = []

    init(text: String) throws {
        guard text.utf8.count <= 1024 * 1024 else { throw SSHCatalogError.invalid(L10n.tr("Import is limited to 1 MiB.")) }
        var current: SSHManagedHost?, warnings: [String] = [], hasGlobalRules = false
        var seenFields = Set<String>()
        func finish() {
            guard let host = current else { return }
            let warning = warnings.isEmpty ? nil : L10n.tr("Keep external: ") + warnings.joined(separator: ", ")
            rows.append(.init(host: host, selected: warning == nil, warning: warning))
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
            let key = fields[0].lowercased(), argument = fields.count == 2 ? fields[1].trimmingCharacters(in: .whitespaces) : ""
            if key == "host" {
                finish(); seenFields = []; warnings = hasGlobalRules ? [L10n.tr("global/Match/Include rules require the original configuration")] : []
                current = SSHManagedHost(alias: argument, hostname: "", user: "")
                if !SSHHostStore.isSafeAlias(argument) { warnings.append(L10n.tr("patterns or multiple aliases")) }
            } else if key == "match" {
                if current != nil { warnings.append(L10n.tr("Match rules")) }; finish(); current = nil; warnings = []
                hasGlobalRules = true
            } else if var host = current {
                if !seenFields.insert(key).inserted { warnings.append(L10n.tr("repeated \(key)")) }
                if argument.contains("%") { warnings.append(L10n.tr("dynamic token in \(key)")) }
                if argument.contains("\"") || argument.contains("'") || argument.contains("#") || argument.isEmpty { warnings.append(L10n.tr("quoted or ambiguous \(key)")) }
                switch key {
                case "hostname": host.hostname = argument
                case "user": host.user = argument
                case "port": host.port = Int(argument) ?? 0
                case "identityfile":
                    if !host.identityFile.isEmpty { warnings.append(L10n.tr("multiple IdentityFile values")) }; host.identityFile = argument
                case "proxyjump": host.proxyJump = argument
                default:
                    if key == "include" { hasGlobalRules = true }
                    warnings.append(L10n.tr("unsupported \(key)"))
                }
                current = host
            } else {
                hasGlobalRules = true
                notices.append(L10n.tr("Global \(key) is not imported. Complex entries remain in their external source."))
            }
        }
        finish()
        // Defaults and wildcards can apply before or after a concrete Host block.
        if rows.contains(where: { !SSHHostStore.isSafeAlias($0.host.alias) }) || hasGlobalRules {
            for index in rows.indices {
                rows[index].selected = false
                rows[index].warning = rows[index].warning ?? L10n.tr("Keep external: configuration contains shared rules.")
            }
        }
        for index in rows.indices where rows[index].host.hostname.isEmpty {
            rows[index].selected = false; rows[index].warning = L10n.tr("Keep external: no explicit HostName.")
        }
    }
}

/// Coordinates OpenSSH configuration, organization metadata and the encrypted personal vault.
@MainActor
final class SSHHostRepository {
    static let shared = SSHHostRepository(legacyDefaults: .standard)
    let store: SSHHostStore
    let catalog: SSHHostCatalog
    let vault: SSHVault
    lazy var syncExtensions = SSHSyncExtensionRegistry(directory: vault.url.deletingLastPathComponent().appendingPathComponent("sync-extensions"))
    lazy var vaultSync = SSHVaultSyncController(repository: self, factory: SSHSyncBackendFactory(makeExtension: { [weak self] profile in
        guard let self else { throw CancellationError() }
        if profile.provider == SSHWebDAVBackend.provider {
            return try SSHWebDAVBackend(profile: profile, registry: self.syncExtensions)
        }
        let target = try self.syncExtensions.configuration(profile)
        return try SSHSyncExtensionBackend(profile: profile, registry: self.syncExtensions, password: {
            try SSHSyncExtensionCredentials().read(target)
        })
    }))
    private let legacyDefaults: UserDefaults?
    private struct ImportUndo {
        let files: SSHConfigurationCheckpoint
        let catalog: SSHHostCatalogDocument
        let expected: SSHHostCatalogDocument
        let after: SSHConfigurationCheckpoint
    }
    private var undoImport: ImportUndo?
    private var encryptedImportUndo: (before: Data, after: Data)?

    init(store: SSHHostStore = SSHHostStore(), catalog: SSHHostCatalog? = nil, vault: SSHVault? = nil, legacyDefaults: UserDefaults? = nil) {
        self.store = store; self.legacyDefaults = legacyDefaults
        let catalog = catalog ?? SSHHostCatalog()
        self.catalog = catalog
        self.vault = vault ?? SSHVault(url: catalog.url.deletingLastPathComponent().appendingPathComponent("vault-v1.json"))
        catalog.encryptedVault = self.vault
    }

    func hosts() -> [SSHHost] {
        guard vault.exists else { return store.load() }
        let external = store.load(includeManaged: false)
        let encrypted = (vault.payload?.hosts ?? []).map { SSHHost(alias: $0.connection.alias, source: store.managedConfigURL, managed: true) }
        return (encrypted + external).sorted { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }
    }
    func managedHosts() -> [SSHManagedHost] { vault.exists ? (vault.payload?.hosts ?? []).map(\.connection) : store.loadManagedHosts() }
    func managedHost(alias: String) -> SSHManagedHost? { managedHosts().first { $0.alias == alias } }
    func profile(alias: String) -> SSHVaultHost? { vault.payload?.hosts.first { $0.connection.alias == alias } }

    func migrate(password: String) async throws -> String {
        try catalog.load()
        let files = [store.managedConfigURL, store.managedBackupURL, catalog.url, catalog.url.appendingPathExtension("bak")]
        var archive: [String: Data] = [:]
        for url in files where FileManager.default.fileExists(atPath: url.path) {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
            guard size <= 8 * 1024 * 1024 else { throw SSHVaultError.invalidFormat }
            archive[url.path] = try Data(contentsOf: url)
        }
        var payload = SSHVaultPayload(catalog: catalog.document, hosts: store.loadManagedHosts().map { SSHVaultHost(connection: $0) }, migrationArchive: archive)
        if let legacyDefaults {
            payload.legacyPreferences = Dictionary(uniqueKeysWithValues: ["ion.ssh.favoriteAliases", "ion.ssh.recentAliases"].map { ($0, legacyDefaults.stringArray(forKey: $0) ?? []) })
        }
        let recovery = try await vault.create(payload, password: password) {
            for (path, original) in archive {
                guard FileManager.default.fileExists(atPath: path), try Data(contentsOf: URL(fileURLWithPath: path)) == original else { throw SSHVaultError.changed }
            }
            guard self.store.loadManagedHosts() == payload.hosts.map(\.connection), self.catalog.document == payload.catalog else { throw SSHVaultError.changed }
            for (key, original) in payload.legacyPreferences ?? [:] {
                guard (self.legacyDefaults?.stringArray(forKey: key) ?? []) == original else { throw SSHVaultError.changed }
            }
        }
        try catalog.load(); return recovery
    }
    struct LocalRemoval {
        let backup: URL
        let archive: URL
        fileprivate let snapshot: Data
        fileprivate let files: [(url: URL, bytes: Data?)]
    }

    func prepareLocalRemoval(backup: URL) throws -> LocalRemoval {
        guard !vault.syncEditing else { throw SSHCatalogError.invalid(L10n.tr("Close connection editors before removing this Mac's vault.")) }
        let snapshot = try vault.encryptedSnapshot()
        let target = backup.resolvingSymlinksInPath().standardizedFileURL.path
        let roots = [vault.url.deletingLastPathComponent(), store.mainConfigURL.deletingLastPathComponent()]
        guard !roots.contains(where: { target == $0.resolvingSymlinksInPath().path || target.hasPrefix($0.resolvingSymlinksInPath().path + "/") }) else {
            throw SSHCatalogError.invalid("Save the backup outside Ion's vault and SSH configuration folders.")
        }
        let urls = [catalog.url, catalog.url.appendingPathExtension("bak"), store.managedConfigURL, store.managedBackupURL]
        let files = try urls.map { url -> (url: URL, bytes: Data?) in
            guard FileManager.default.fileExists(atPath: url.path) else { return (url, nil) }
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true, (values.fileSize ?? .max) <= 32 * 1024 * 1024 else {
                throw SSHCatalogError.invalid(L10n.tr("A local configuration file cannot be safely archived: ") + url.path)
            }
            return (url, try Data(contentsOf: url))
        }
        try vault.backup(to: backup)
        guard try Data(contentsOf: backup) == snapshot else { throw SSHVaultError.changed }
        return LocalRemoval(backup: backup, archive: vault.url.deletingLastPathComponent().appendingPathComponent("removed-local-vault-" + UUID().uuidString), snapshot: snapshot, files: files)
    }

    func removeLocalVault(_ removal: LocalRemoval) throws {
        guard !vault.syncEditing, try vault.encryptedSnapshot() == removal.snapshot,
              try Data(contentsOf: removal.backup) == removal.snapshot else { throw SSHVaultError.changed }
        for file in removal.files {
            let current = FileManager.default.fileExists(atPath: file.url.path) ? try Data(contentsOf: file.url) : nil
            guard current == file.bytes else { throw SSHVaultError.changed }
        }
        try FileManager.default.createDirectory(at: removal.archive, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var moved: [(source: URL, target: URL)] = []
        do {
            for (index, file) in removal.files.enumerated() where file.bytes != nil {
                let target = removal.archive.appendingPathComponent(String(index) + "-" + file.url.lastPathComponent)
                try FileManager.default.moveItem(at: file.url, to: target)
                moved.append((file.url, target))
            }
            try vault.removeFromThisMac(expected: removal.snapshot, archive: removal.archive.appendingPathComponent("vault.json"))
        } catch {
            let original = error
            for file in moved.reversed() {
                do { try FileManager.default.moveItem(at: file.target, to: file.source) } catch {
                    throw SSHCatalogError.invalid(L10n.tr("Local removal could not finish. Recovery copies remain at ") + removal.archive.path + ". " + error.localizedDescription)
                }
            }
            throw original
        }
        undoImport = nil; encryptedImportUndo = nil
        try catalog.load()
    }

    func restoreBackup(from url: URL, password: String, replace: Bool, expectedDigest: Data? = nil) async throws {
        try await vault.restore(from: url, password: password, replaceExisting: replace, expectedDigest: expectedDigest)
        try vault.update { value in
            value.sync?.enabled = false
            for index in value.catalog.hosts.indices where value.catalog.hosts[index].origin == .managed {
                value.catalog.hosts[index].source = store.managedConfigURL.standardizedFileURL.path
            }
        }
        try catalog.load()
    }
    private var legacyManagedFiles: Set<String> {
        Set([store.managedConfigURL.path, store.managedBackupURL.path, catalog.url.path, catalog.url.appendingPathExtension("bak").path])
    }
    var migrationFiles: [String] {
        let files = vault.payload?.migrationArchive.keys.filter { legacyManagedFiles.contains($0) && FileManager.default.fileExists(atPath: $0) }.sorted() ?? []
        let preferences = (vault.payload?.legacyPreferences?.keys ?? [String: [String]]().keys).filter { legacyDefaults?.object(forKey: $0) != nil }.sorted()
        return files + preferences.map { L10n.tr("Legacy preference: ") + $0 }
    }
    func removeMigratedPlaintext() throws {
        guard let archive = vault.payload?.migrationArchive else { throw SSHVaultError.locked }
        let allowed = legacyManagedFiles
        for (path, original) in archive where allowed.contains(path) && FileManager.default.fileExists(atPath: path) {
            guard try Data(contentsOf: URL(fileURLWithPath: path)) == original else { throw SSHCatalogError.invalid(L10n.tr("A legacy file changed since migration. It was preserved: \(path)")) }
        }
        for (key, original) in vault.payload?.legacyPreferences ?? [:] where legacyDefaults?.object(forKey: key) != nil {
            guard legacyDefaults?.stringArray(forKey: key) == original else { throw SSHCatalogError.invalid(L10n.tr("A legacy preference changed since migration and was preserved.")) }
        }
        for path in archive.keys where allowed.contains(path) && FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }
        for key in vault.payload?.legacyPreferences?.keys ?? [String: [String]]().keys { legacyDefaults?.removeObject(forKey: key) }
    }

    func save(_ host: SSHManagedHost, replacing alias: String?, organization: SSHHostRecord?, profile: SSHVaultHost? = nil) async throws {
        if vault.exists {
            try SSHHostStore.validate(host)
            if profile?.authentication == .privateKey && host.identityFile.isEmpty { throw SSHCatalogError.invalid(L10n.tr("Choose a local private-key file.")) }
            if host.alias != alias, hosts().contains(where: { $0.alias == host.alias }) { throw SSHHostStoreError.duplicateAlias }
            try vault.update { payload in
                let index = alias.flatMap { name in payload.hosts.firstIndex { $0.connection.alias == name } }
                if alias != nil && index == nil { throw SSHHostStoreError.unmanagedHost }
                var value = profile ?? index.map { payload.hosts[$0] } ?? SSHVaultHost(connection: host)
                value.connection = host
                if let index { payload.hosts[index] = value } else { payload.hosts.append(value) }
                let recordIndex = alias.flatMap { name in payload.catalog.hosts.firstIndex { $0.alias == name && $0.origin == .managed } }
                var record = organization ?? recordIndex.map { payload.catalog.hosts[$0] } ?? SSHHostRecord(alias: host.alias, source: store.managedConfigURL.standardizedFileURL.path, origin: .managed)
                record.alias = host.alias; record.source = store.managedConfigURL.standardizedFileURL.path; record.origin = .managed
                if let recordIndex { payload.catalog.hosts[recordIndex] = record } else { payload.catalog.hosts.append(record) }
            }
            try catalog.load(); undoImport = nil; encryptedImportUndo = nil; return
        }
        let checkpoint = try SSHConfigurationCheckpoint(store: store)
        let previous = catalog.document
        do {
            try await store.saveManagedHost(host, replacing: alias)
            var next = previous
            let index = alias.flatMap { original in next.hosts.firstIndex { $0.alias == original && $0.source == store.managedConfigURL.standardizedFileURL.path } }
            var record = organization ?? index.map { next.hosts[$0] } ?? SSHHostRecord(alias: host.alias, source: store.managedConfigURL.standardizedFileURL.path, origin: .managed)
            record.alias = host.alias; record.source = store.managedConfigURL.standardizedFileURL.path; record.origin = .managed
            if let index { next.hosts[index] = record } else { next.hosts.append(record) }
            try catalog.save(next)
            undoImport = nil
        } catch { try checkpoint.recover(after: error) }
    }

    func delete(_ host: SSHHost) async throws {
        if vault.exists {
            try vault.update { value in value.hosts.removeAll { $0.connection.alias == host.alias }; value.catalog.hosts.removeAll { $0.alias == host.alias && $0.origin == .managed } }
            try catalog.load(); encryptedImportUndo = nil; return
        }
        let checkpoint = try SSHConfigurationCheckpoint(store: store)
        do {
            try await store.deleteManagedHost(alias: host.alias)
            if let record = catalog.record(for: host) { try catalog.remove(record.id) }
            undoImport = nil
        } catch { try checkpoint.recover(after: error) }
    }

    func importHosts(_ additions: [SSHManagedHost], groupID: UUID?) async throws {
        if vault.exists {
            guard !additions.isEmpty else { throw SSHCatalogError.invalid(L10n.tr("Select at least one host.")) }
            var aliases = Set(hosts().map(\.alias))
            let before = try vault.encryptedSnapshot()
            for host in additions { try SSHHostStore.validate(host); guard aliases.insert(host.alias).inserted else { throw SSHHostStoreError.duplicateAlias } }
            try vault.update { value in
                for host in additions {
                    value.hosts.append(SSHVaultHost(connection: host))
                    var record = SSHHostRecord(alias: host.alias, source: store.managedConfigURL.standardizedFileURL.path, origin: .managed)
                    record.groupID = groupID; value.catalog.hosts.append(record)
                }
            }
            try catalog.load(); undoImport = nil
            encryptedImportUndo = (before, try vault.encryptedSnapshot()); return
        }
        let checkpoint = try SSHConfigurationCheckpoint(store: store), previous = catalog.document
        do {
            try await store.importManagedHosts(additions)
            var next = previous
            next.hosts += additions.map { host in
                var record = SSHHostRecord(alias: host.alias, source: store.managedConfigURL.standardizedFileURL.path, origin: .managed)
                record.groupID = groupID; return record
            }
            let after = try SSHConfigurationCheckpoint(store: store)
            try catalog.save(next)
            undoImport = ImportUndo(files: checkpoint, catalog: previous, expected: next, after: after)
        } catch { try checkpoint.recover(after: error) }
    }

    var canUndoImport: Bool { vault.exists ? vault.unlocked && encryptedImportUndo != nil : undoImport != nil }

    func revertImport() throws {
        if vault.exists {
            guard let undo = encryptedImportUndo, try vault.encryptedSnapshot() == undo.after else { throw SSHVaultError.changed }
            try vault.restoreEncryptedSnapshot(undo.before); try catalog.load(); encryptedImportUndo = nil; return
        }
        guard let undo = undoImport else { return }
        guard catalog.document == undo.expected, try undo.after.matchesDisk() else {
            throw SSHCatalogError.invalid(L10n.tr("Configuration changed since import. Undo is unavailable; review the managed configuration backup."))
        }
        // Persist metadata first; if filesystem restoration fails, restore its post-import state.
        try catalog.save(undo.catalog)
        do { try undo.files.restore() } catch {
            try catalog.save(undo.expected)
            throw error
        }
        undoImport = nil
    }
}

struct SSHConfigurationCheckpoint {
    let files: [(URL, Data?)]
    init(store: SSHHostStore) throws {
        files = try [store.mainConfigURL, store.managedConfigURL, store.managedBackupURL,
                     store.mainConfigURL.appendingPathExtension("bak")].map { url in
            (url, FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil)
        }
    }
    func matchesDisk() throws -> Bool {
        for (url, bytes) in files {
            let current = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            if current != bytes { return false }
        }
        return true
    }
    func restore() throws {
        for (url, bytes) in files {
            if let bytes {
                try bytes.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }
    func recover(after error: Error) throws -> Never {
        do { try restore() } catch let rollback {
            throw SSHCatalogError.invalid(L10n.tr("Operation failed: \(error.localizedDescription) Rollback failed: \(rollback.localizedDescription). Review SSH configuration backups before retrying."))
        }
        throw error
    }
}

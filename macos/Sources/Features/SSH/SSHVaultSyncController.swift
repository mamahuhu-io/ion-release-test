import Combine
import Foundation

@MainActor
final class SSHVaultSyncController: ObservableObject {
    @Published private(set) var configuringTarget = false
    @Published private(set) var busy = false
    @Published private(set) var status = L10n.tr("Sync is off.")
    @Published private(set) var target = SSHSyncTargetProfile.icloud
    @Published private(set) var lastFailure: SSHSyncFailure?
    @Published private(set) var conflicts: [SSHSyncConflict] = []
    @Published private(set) var passwordConflict = false
    @Published private(set) var joinPreview: JoinPreview?
    @Published var choices: [String: Bool] = [:]
    private unowned let repository: SSHHostRepository
    private var backend: any SSHVaultSyncBackend
    private let targets: SSHSyncTargetStore
    private let backendFactory: SSHSyncBackendFactory
    private var configurationFailure: SSHSyncFailure?
    var serviceName: String { target.displayName }
    var serviceIcon: String { target == .icloud ? "icloud" : "externaldrive.connected.to.line.below" }
    private var observers: [NSObjectProtocol] = []
    private var polling: Task<Void, Never>?
    private var scheduled: Task<Void, Never>?
    private var conflictSnapshot: Data?
    private var conflictRevision: Data?
    private var epoch = UUID()
    private var preparingJoin = false
    private var removingLocal = false
    var hasJoinInProgress: Bool { preparingJoin || joinPreview != nil }
    private var vault: SSHVault { repository.vault }
    var enabled: Bool { vault.payload?.sync?.enabled == true }
    // A check is runtime metadata, not a reason to rotate encrypted files/backups.
    private var lastCheck: (date: Date, generation: UUID, target: SSHSyncTargetProfile)?
    var lastSuccess: Date? {
        if let lastCheck, vault.unlocked, lastCheck.generation == vault.generation, lastCheck.target == target {
            return lastCheck.date
        }
        return vault.payload?.sync?.lastSuccess
    }
    var linkedTarget: SSHSyncTargetProfile? {
        guard let state = vault.payload?.sync else { return nil }
        if state.backend == SSHSyncTargetProfile.icloud.provider { return .icloud }
        guard let id = state.targetID else { return nil }
        if target.id == id, target.provider == state.backend { return target }
        return .init(id: id, provider: state.backend, displayName: state.backend == SSHWebDAVBackend.provider ? "WebDAV" : state.backend)
    }
    var deletedItems: [SSHSyncConflict] {
        (vault.payload?.sync?.base.entries ?? [:]).filter { $0.value.body == nil && $0.value.previous != nil }
            .map { SSHSyncConflict(id: $0.key, local: SSHSyncEntry(body: $0.value.previous), remote: nil) }.sorted { $0.title < $1.title }
    }
    private var retryAfter: Date?

    struct JoinPreview {
        fileprivate let payload: SSHVaultPayload
        fileprivate let header: SSHSyncKeyHeader
        fileprivate let key: Data
        fileprivate let original: Data?
        fileprivate let remote: Data
        fileprivate let generation: UUID
        fileprivate let token: UUID
        var hostCount: Int { payload.hosts.count }
        var groupCount: Int { payload.catalog.groups.count }
        var missingKeys: Int { payload.hosts.filter { $0.requiresKeyBinding == true }.count }
    }

    init(repository: SSHHostRepository, backend: (any SSHVaultSyncBackend)? = nil,
         targets: SSHSyncTargetStore? = nil, factory: SSHSyncBackendFactory? = nil) {
        self.repository = repository
        self.targets = targets ?? SSHSyncTargetStore(url: repository.vault.url.deletingLastPathComponent().appendingPathComponent("sync-target-v1.json"))
        backendFactory = factory ?? SSHSyncBackendFactory()
        self.backend = SSHUnavailableSyncBackend(identifier: "unavailable")
        do {
            target = try self.targets.load()
            if let backend {
                guard backend.identifier == target.provider else { throw SSHSyncError.accountChanged }
                self.backend = backend
            } else { self.backend = try backendFactory.make(target) }
            status = L10n.tr("\(serviceName) sync is off.")
        } catch {
            configurationFailure = SSHSyncFailure.classify(error)
            lastFailure = configurationFailure
            status = configurationFailure?.message(service: serviceName) ?? SSHSyncError.invalid.localizedDescription
        }
    }

    /// Low-level selection, retained for internal callers. The UI uses the reviewed,
    /// backed-up destination transaction in SSHSyncTargetSetup.swift.
    func selectTarget(_ profile: SSHSyncTargetProfile) throws {
        guard !configuringTarget, !busy, !hasJoinInProgress, !removingLocal else { throw SSHSyncError.localChanged }
        guard !vault.exists || vault.unlocked else { throw SSHVaultError.locked }
        guard !enabled else { throw SSHCatalogError.invalid(L10n.tr("Turn off sync before selecting another target.")) }
        if let state = vault.payload?.sync, !profile.matches(state) {
            throw SSHCatalogError.invalid(L10n.tr("Forget the previous sync link before choosing another target. Local changes and cloud data are retained."))
        }
        let provider = try backendFactory.make(profile)
        try targets.save(profile)
        let wasStarted = !observers.isEmpty
        stop()
        target = profile; backend = provider; configurationFailure = nil; lastFailure = nil; retryAfter = nil
        status = L10n.tr("\(serviceName) sync is off.")
        if wasStarted { start() }
    }

    struct TargetReview {
        let profile: SSHSyncTargetProfile
        fileprivate let candidate: any SSHVaultSyncBackend
        fileprivate let account: String
        fileprivate let remote: SSHSyncRemote?
        fileprivate let original: Data?
        fileprivate let generation: UUID
        fileprivate let token: UUID
        let relinks: Bool
        let hasPendingChanges: Bool
        var remoteExists: Bool { remote != nil }
        @MainActor func candidateFailure(_ error: Error) -> SSHSyncFailure { candidate.failure(error) }
    }

    func beginTargetSetup() throws {
        guard !configuringTarget, !busy, !hasJoinInProgress, !removingLocal, !vault.syncEditing else { throw SSHSyncError.localChanged }
        guard !vault.exists || vault.unlocked else { throw SSHVaultError.locked }
        guard conflicts.isEmpty, !passwordConflict else { throw SSHSyncError.conflicts }
        guard try targets.load() == target else { throw SSHSyncError.accountChanged }
        configuringTarget = true; epoch = UUID(); scheduled?.cancel()
    }

    func endTargetSetup() {
        guard configuringTarget else { return }
        configuringTarget = false; epoch = UUID()
        if !busy { schedule() }
    }

    private func checkTargetReview(_ token: UUID, generation: UUID, original: Data?) throws {
        try Task.checkCancellation()
        guard configuringTarget, epoch == token, vault.generation == generation, !vault.syncEditing,
              try targets.load() == target,
              (vault.exists ? try vault.encryptedSnapshot() : nil) == original else { throw SSHSyncError.localChanged }
    }

    func reviewTarget(_ profile: SSHSyncTargetProfile, candidate: any SSHVaultSyncBackend) async throws -> TargetReview {
        guard configuringTarget, !busy, profile.provider == candidate.identifier else { throw SSHSyncError.localChanged }
        try profile.validate()
        try Task.checkCancellation()
        busy = true
        defer { busy = false; if !configuringTarget { schedule() } }
        let original = vault.exists ? try vault.encryptedSnapshot() : nil
        let generation = vault.generation, token = epoch
        let account = try await candidate.account()
        guard !account.isEmpty, account.utf8.count <= 256, account.rangeOfCharacter(from: .controlCharacters) == nil else { throw SSHSyncError.invalid }
        try checkTargetReview(token, generation: generation, original: original)
        try await candidate.probe()
        try checkTargetReview(token, generation: generation, original: original)
        let remote = try await candidate.fetch(account: account)
        if let remote { try remote.validate(); _ = try SSHVaultCrypto.decode(remote.bytes) }
        guard try await candidate.account() == account else { throw SSHSyncError.accountChanged }
        try checkTargetReview(token, generation: generation, original: original)
        let sameIdentity = profile.id == target.id && profile.provider == target.provider
        let old = vault.payload?.sync
        return TargetReview(profile: profile, candidate: candidate, account: account, remote: remote,
                            original: original, generation: generation, token: token,
                            relinks: old.map { !profile.matches($0) || $0.account != account } ?? !sameIdentity,
                            hasPendingChanges: old?.pending != nil)
    }

    /// Select only: no upload, join, merge or cloud deletion takes place here. Re-linking
    /// keeps an encrypted checkpoint (including pending history) and all current local records.
    func applyTarget(_ review: TargetReview, preservePending: Bool, credentials: () throws -> Void) async throws -> URL? {
        guard configuringTarget, !busy else { throw SSHSyncError.localChanged }
        guard !review.hasPendingChanges || !review.relinks || preservePending else {
            throw SSHCatalogError.invalid(L10n.tr("Confirm that pending sync history will be retained in the encrypted backup."))
        }
        busy = true
        defer { busy = false; if !configuringTarget { schedule() } }
        try checkTargetReview(review.token, generation: review.generation, original: review.original)
        guard try await review.candidate.account() == review.account else { throw SSHSyncError.accountChanged }
        let remote = try await review.candidate.fetch(account: review.account)
        guard remote?.bytes == review.remote?.bytes, remote?.revision == review.remote?.revision else { throw SSHSyncError.remoteChanged }
        guard try await review.candidate.account() == review.account else { throw SSHSyncError.accountChanged }
        try checkTargetReview(review.token, generation: review.generation, original: review.original)
        // Build the live backend before mutation; its credential callback reads Keychain at request time.
        let candidate = try backendFactory.make(review.profile)
        var backup: URL?
        if review.relinks, review.original != nil {
            let url = vault.url.appendingPathExtension("before-sync-target-" + UUID().uuidString + ".json")
            try vault.backup(to: url); backup = url
        }
        try credentials()
        try checkTargetReview(review.token, generation: review.generation, original: review.original)
        let previous = target
        do {
            if review.relinks, vault.exists { try vault.update { $0.sync = nil } }
            try targets.save(review.profile)
        } catch {
            // Restore the old encrypted link if local selection persistence fails. If even
            // rollback fails, stop and require recovery from the retained checkpoint.
            do {
                if let original = review.original { try vault.restoreEncryptedSnapshot(original) }
                if try targets.load() != previous { try targets.save(previous) }
            } catch {
                stop(); configurationFailure = .init(kind: .targetChanged)
                lastFailure = configurationFailure
                status = L10n.tr("Destination change did not finish. Sync stopped. Restore the encrypted before-sync-target backup before retrying.")
            }
            throw error
        }
        let wasStarted = !observers.isEmpty
        stop()
        target = review.profile; backend = candidate; configurationFailure = nil; lastFailure = nil; retryAfter = nil
        configuringTarget = false
        status = review.relinks ? L10n.tr("Destination selected · sync is off. Enable sync to upload, or join the existing vault to preview and merge.") : L10n.tr("Connection settings verified. Existing sync history retained.")
        if wasStarted { start() }
        return backup
    }

    func stop() {
        epoch = UUID(); polling?.cancel(); polling = nil; scheduled?.cancel(); scheduled = nil
        joinPreview = nil; clearConflicts()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    func start() {
        guard observers.isEmpty else { return }
        for name in [SSHVault.changed, SSHVault.contentChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: vault, queue: .main) { [weak self] _ in
                // Vault notifications originate on MainActor and are delivered on
                // the main queue. Invalidate now, before a new join can start;
                // deferring this event can cancel the subsequent join instead.
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !self.vault.unlocked {
                        self.epoch = UUID(); self.joinPreview = nil; self.clearConflicts()
                        self.status = self.vault.exists ? L10n.tr("Vault locked · sync paused.") : L10n.tr("No local vault · \(self.serviceName) data unchanged.")
                    } else if let failure = self.configurationFailure ?? self.lastFailure, failure.requiresUserAction {
                        self.status = failure.message(service: self.serviceName)
                    } else { self.schedule() }
                }
            })
        }
        // Account notifications invalidate in-flight local commits immediately.
        if let notification = backend.accountChangeNotification {
            observers.append(NotificationCenter.default.addObserver(forName: notification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.epoch = UUID(); self.scheduled?.cancel(); self.joinPreview = nil
                    self.clearConflicts(); self.lastFailure = SSHSyncFailure(kind: .targetChanged)
                    self.status = SSHSyncError.accountChanged.localizedDescription
                }
            })
        }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                self?.schedule()
            }
        }
        schedule()
    }

    private func schedule() {
        guard configurationFailure == nil, lastFailure?.requiresUserAction != true,
              !configuringTarget, !removingLocal, !busy, conflicts.isEmpty, !passwordConflict else { return }
        guard enabled else { return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            await self?.synchronize()
        }
    }

    func enable() async {
        guard !configuringTarget, !removingLocal else { return }
        await run {
            let token = self.epoch, generation = self.vault.generation
            if let old = self.vault.payload?.sync, !self.target.matches(old) { throw SSHSyncError.accountChanged }
            let expected = try self.vault.encryptedSnapshot(), account = try await self.currentAccount()
            try self.check(token, generation: generation, expected: expected)
            if let old = self.vault.payload?.sync {
                guard old.account == account, old.backend == self.backend.identifier else { throw SSHSyncError.accountChanged }
            }
            if let remote = try await self.backend.fetch(account: account) {
                try remote.validate()
                _ = try self.vault.openSync(remote.bytes)
            }
            try self.check(token, generation: generation, expected: expected)
            try self.vault.update { payload in
                var state = payload.sync ?? SSHVaultSyncState(backend: self.backend.identifier, account: account)
                if payload.sync == nil { state.targetID = self.target.id }
                state.enabled = true; payload.sync = state
            }
            self.status = L10n.tr("\(self.serviceName) sync enabled.")
        }
        if enabled { await synchronize() }
    }

    func beginLocalRemoval() throws {
        guard !configuringTarget, !busy, !hasJoinInProgress, !removingLocal else {
            throw SSHCatalogError.invalid(L10n.tr("Wait for the current sync operation to finish before removing this Mac's vault."))
        }
        guard vault.unlocked else { throw SSHVaultError.locked }
        removingLocal = true; epoch = UUID(); scheduled?.cancel()
    }

    func endLocalRemoval() {
        guard removingLocal else { return }
        removingLocal = false
        if vault.exists { schedule() } else {
            clearConflicts(); retryAfter = nil
            status = L10n.tr("Local vault removed. \(serviceName) data was kept. Join its vault to download it again.")
        }
    }

    func disable() {
        guard !configuringTarget, !busy, !removingLocal else { return }
        epoch = UUID(); scheduled?.cancel(); joinPreview = nil; clearConflicts()
        do {
            try vault.update { $0.sync?.enabled = false }
            status = L10n.tr("Sync off · local and \(serviceName) data retained.")
        } catch { status = error.localizedDescription }
        objectWillChange.send()
    }

    func forgetLink() {
        guard !configuringTarget, !enabled, !busy, !hasJoinInProgress, !removingLocal else { return }
        epoch = UUID(); scheduled?.cancel(); joinPreview = nil; clearConflicts()
        do { try vault.update { $0.sync = nil }; status = L10n.tr("Local sync link removed. No cloud data was deleted.") } catch { status = error.localizedDescription }
        objectWillChange.send()
    }

    func synchronize() async {
        guard !configuringTarget, !removingLocal else { return }
        if let retryAfter, retryAfter > Date() { status = L10n.tr("\(serviceName) requested a pause. Retry after \(retryAfter.formatted())."); return }
        guard enabled, !vault.syncEditing else {
            if enabled { status = L10n.tr("Editing connection · sync will resume after closing the editor.") }
            return
        }
        await run {
            guard let payload = self.vault.payload, var state = payload.sync else { throw SSHVaultError.locked }
            guard self.target.matches(state) else { throw SSHSyncError.accountChanged }
            let token = self.epoch, generation = self.vault.generation
            let before = try self.vault.encryptedSnapshot()
            let account = try await self.currentAccount()
            guard state.backend == self.backend.identifier, state.account == account else { throw SSHSyncError.accountChanged }
            let remote = try await self.backend.fetch(account: account)
            try self.check(token, generation: generation, expected: before)
            let local = SSHSyncCodec.stage(try SSHSyncCodec.project(payload), state: state)
            let localHeader = try self.vault.syncHeader()
            let remoteHeader: SSHSyncKeyHeader, remoteDocument: SSHSyncDocument
            if let remote {
                try remote.validate()
                (remoteHeader, remoteDocument) = try self.vault.openSync(remote.bytes)
            } else {
                guard state.base.entries.isEmpty, state.header == nil else {
                    throw SSHCatalogError.invalid(L10n.tr("The linked \(self.serviceName) vault is missing. Sync stopped to avoid recreating deleted data. Local data was preserved."))
                }
                remoteHeader = localHeader; remoteDocument = SSHSyncDocument()
            }
            let reviewed = self.conflictSnapshot == before && self.conflictRevision == remote?.revision
            let selected = reviewed ? self.choices : [:]
            let merged = SSHSyncCodec.merge(base: state.base, local: local, remote: remoteDocument, pending: state.pending, choices: selected)
            let header: SSHSyncKeyHeader
            var headerConflict = false
            if localHeader == remoteHeader || state.header == localHeader { header = remoteHeader } else if state.header == remoteHeader { header = localHeader } else if let keepLocal = selected["$password"] { header = keepLocal ? localHeader : remoteHeader } else { header = localHeader; headerConflict = true }
            if !merged.conflicts.isEmpty || headerConflict {
                self.conflicts = merged.conflicts; self.passwordConflict = headerConflict
                self.choices = selected; self.conflictSnapshot = before; self.conflictRevision = remote?.revision
                throw SSHSyncError.conflicts
            }
            // Validate the complete result before uploading, including alias collisions,
            // group cycles and delete/edit references across different records.
            var applied = try SSHSyncCodec.apply(merged.document, to: payload, source: self.repository.store.managedConfigURL.standardizedFileURL.path)
            let needsUpload = remote == nil || merged.document != remoteDocument || header != remoteHeader
            if needsUpload {
                state.pending = local
                try self.vault.update(recordActivity: false) { $0.sync = state }
                let stagedBytes = try self.vault.encryptedSnapshot()
                let ciphertext = try self.vault.sealSync(merged.document, header: header)
                try await self.backend.save(ciphertext, replacing: remote?.revision, account: account)
                try self.check(token, generation: generation, expected: stagedBytes)
            }
            let expected = try self.vault.encryptedSnapshot()
            // Revalidate account after network operations and before committing locally.
            guard try await self.currentAccount() == account else { throw SSHSyncError.accountChanged }
            try self.check(token, generation: generation, expected: expected)
            state.base = merged.document; state.pending = nil; state.header = header
            applied.sync = state
            let checkedAt = Date()
            // Compare all durable state, including pending reconciliation and key
            // rotation. Keep the persisted timestamp unchanged on the no-op path.
            if needsUpload || applied != payload || header != localHeader {
                applied.sync?.lastSuccess = checkedAt
                try self.vault.commitSync(applied, header: header, expected: expected)
                if applied.catalog != payload.catalog || applied.hosts != payload.hosts {
                    try self.repository.catalog.load()
                }
            }
            self.lastCheck = (checkedAt, generation, self.target)
            self.clearConflicts(); self.status = L10n.tr("Up to date · \(self.serviceName)")
        }
    }

    private func check(_ token: UUID, generation: UUID, expected: Data) throws {
        try Task.checkCancellation()
        guard try targets.load() == target else { throw SSHSyncError.accountChanged }
        guard epoch == token, vault.generation == generation else { throw CancellationError() }
        guard !vault.syncEditing, try vault.encryptedSnapshot() == expected else { throw SSHSyncError.localChanged }
    }

    private func currentAccount() async throws -> String {
        guard try targets.load() == target else { throw SSHSyncError.accountChanged }
        let account = try await backend.account()
        guard !account.isEmpty, account.utf8.count <= 256,
              account.rangeOfCharacter(from: .controlCharacters) == nil else { throw SSHSyncError.invalid }
        return account
    }

    func previewJoin(password: String, recovery: Bool = false) async {
        guard !configuringTarget, !removingLocal, !busy else { return }
        preparingJoin = true
        defer { preparingJoin = false }
        joinPreview = nil
        await run {
            guard !self.enabled else { throw SSHCatalogError.invalid(L10n.tr("Turn off sync before joining another vault.")) }
            if let old = self.vault.payload?.sync, !self.target.matches(old) { throw SSHSyncError.accountChanged }
            guard !self.vault.localUnlockEnabled else { throw SSHCatalogError.invalid(L10n.tr("Disable Local Authentication before joining another vault. You can enable it again after joining.")) }
            if !self.vault.exists && !self.repository.managedHosts().isEmpty {
                throw SSHCatalogError.invalid(L10n.tr("Create and migrate your local vault before merging existing managed connections."))
            }
            let original = self.vault.exists ? try self.vault.encryptedSnapshot() : nil
            let generation = self.vault.generation, token = self.epoch
            let account = try await self.currentAccount()
            guard let remote = try await self.backend.fetch(account: account) else { throw SSHCatalogError.invalid(L10n.tr("No Ion vault was found in this \(self.serviceName) target.")) }
            try remote.validate()
            let envelope = try SSHVaultCrypto.decode(remote.bytes)
            let raw = try await Task.detached {
                try recovery ? SSHVaultCrypto.recover(remote.bytes, recovery: password) : SSHVaultCrypto.unlock(remote.bytes, password: password)
            }.value
            let document = try SSHVault.decodeSync(envelope, key: raw)
            guard self.epoch == token, self.vault.generation == generation,
                  try self.targets.load() == self.target,
                  (self.vault.exists ? try self.vault.encryptedSnapshot() : nil) == original else { throw SSHSyncError.localChanged }
            var local = self.vault.payload ?? SSHVaultPayload(catalog: self.repository.catalog.document, hosts: [])
            let bodies = try SSHSyncCodec.project(local)
            var combined = document
            for (id, body) in bodies {
                if let existing = combined.entries[id], existing.body != body { throw SSHCatalogError.invalid(L10n.tr("A connection or group exists in both vaults with different values. Resolve it before joining; neither copy was changed.")) }
                combined.entries[id] = combined.entries[id] ?? SSHSyncEntry(body: body)
            }
            local = try SSHSyncCodec.apply(combined, to: local, source: self.repository.store.managedConfigURL.standardizedFileURL.path)
            local.sync = SSHVaultSyncState(enabled: true, backend: self.backend.identifier, account: account, base: document, header: SSHSyncKeyHeader(envelope))
            local.sync?.targetID = self.target.id
            self.joinPreview = JoinPreview(payload: local, header: SSHSyncKeyHeader(envelope), key: raw, original: original, remote: remote.bytes, generation: generation, token: token)
            self.status = L10n.tr("Preview ready. Confirm to join; an existing encrypted local vault will be backed up.")
        }
    }

    func confirmJoin() async {
        guard !configuringTarget, let preview = joinPreview else { return }
        await run {
            guard self.vault.generation == preview.generation, let state = preview.payload.sync,
                  self.target.matches(state), self.epoch == preview.token,
                  try await self.currentAccount() == state.account,
                  let current = try await self.backend.fetch(account: state.account), current.bytes == preview.remote else { throw SSHSyncError.remoteChanged }
            try current.validate()
            guard self.epoch == preview.token, self.vault.generation == preview.generation,
                  try self.targets.load() == self.target,
                  !self.vault.syncEditing else { throw CancellationError() }
            try self.vault.joinSync(preview.payload, header: preview.header, rawKey: preview.key, expected: preview.original)
            try self.repository.catalog.load(); self.joinPreview = nil
            self.status = L10n.tr("Joined \(self.serviceName) vault. Bind missing private keys on this Mac.")
        }
        if enabled { await synchronize() }
    }

    func beginJoin() {
        guard !configuringTarget, !busy, !removingLocal else { return }
        epoch = UUID(); joinPreview = nil
        status = L10n.tr("Enter the existing \(serviceName) vault's password or recovery key to preview recovery.")
    }

    func cancelJoin() { epoch = UUID(); joinPreview = nil; status = L10n.tr("Join cancelled · local data unchanged.") }

    func restoreDeleted(_ id: String) {
        guard !busy, var document = vault.payload?.sync?.base,
              let previous = document.entries[id]?.previous, let original = vault.payload else { return }
        do {
            document.entries[id] = SSHSyncEntry(body: previous)
            let restored = try SSHSyncCodec.apply(document, to: original, source: repository.store.managedConfigURL.standardizedFileURL.path)
            try vault.update { value in
                // Apply only the recovered record; do not overwrite newer local edits.
                if id.hasPrefix("host:"), let host = restored.hosts.first(where: { profile in restored.catalog.hosts.contains { "host:" + $0.id.uuidString == id && $0.alias == profile.connection.alias } }),
                   let record = restored.catalog.hosts.first(where: { "host:" + $0.id.uuidString == id }) {
                    guard !value.hosts.contains(where: { $0.connection.alias == host.connection.alias }) else { throw SSHHostStoreError.duplicateAlias }
                    value.hosts.append(host); value.catalog.hosts.append(record)
                } else if let group = restored.catalog.groups.first(where: { "group:" + $0.id.uuidString == id }) {
                    guard !value.catalog.groups.contains(where: { $0.id == group.id }) else { throw SSHSyncError.localChanged }
                    value.catalog.groups.append(group)
                }
            }
            try repository.catalog.load(); status = "Item restored locally. Sync to restore it on your other Macs."
        } catch { status = L10n.tr("Restore could not finish. Restore missing parent groups first, or review duplicate aliases. ") + error.localizedDescription }
    }

    private func clearConflicts() {
        conflicts = []; passwordConflict = false; choices = [:]; conflictSnapshot = nil; conflictRevision = nil
    }

    private func run(_ work: () async throws -> Void) async {
        guard !busy else { return }
        if let configurationFailure {
            lastFailure = configurationFailure; status = configurationFailure.message(service: serviceName); return
        }
        busy = true
        defer { busy = false; objectWillChange.send() }
        do {
            try await work()
            lastFailure = nil; retryAfter = nil
        } catch is CancellationError {
            status = L10n.tr("Sync paused. Local changes retained.")
        } catch {
            let failure = backend.failure(error)
            lastFailure = failure
            retryAfter = nil
            if let seconds = failure.retryAfter, seconds.isFinite {
                retryAfter = Date().addingTimeInterval(min(86400, max(1, seconds)))
            }
            status = failure.message(service: serviceName)
        }
    }

    deinit {
        polling?.cancel(); scheduled?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
}

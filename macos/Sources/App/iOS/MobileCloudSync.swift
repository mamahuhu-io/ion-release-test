#if os(iOS) || ION_MOBILE_TESTS
  import Foundation
  import Combine
  import CryptoKit

  /// iOS orchestration; encryption, projection, validation and merge are shared with macOS.
  @MainActor final class MobileCloudSync: ObservableObject {
    struct JoinPreview {
      let payload: SSHVaultPayload
      let header: SSHSyncKeyHeader
      let key: Data
      let remote: SSHSyncRemote
      let original: Data?
      let localHosts: Data
      let generation: UUID
      let epoch: UUID
    }
    private unowned let store: MobileHostStore
    private let cloudBackend: any SSHVaultSyncBackend
    private let targetStore: MobileSyncTargetStore
    @Published private var selection: MobileSyncTargetStore.Selection?
    @Published var status = L10n.tr("尚未启用 SSH 保险库同步。")
    @Published private(set) var busy = false
    @Published private(set) var preview: JoinPreview?
    @Published private(set) var recoveryKey: String?
    @Published private(set) var conflicts: [SSHSyncConflict] = []
    @Published private(set) var passwordConflict = false
    @Published var choices: [String: Bool] = [:]
    private var epoch = UUID()
    private var conflictSnapshot: Data?
    private var conflictRevision: Data?
    private var conflictDigest: SHA256.Digest?
    private var active: Task<Void, Never>?
    private var joining = false
    private var scheduled: Task<Void, Never>?
    private var previewExpiration: Task<Void, Never>?
    private var previewLoading = false
    private var accountObserver: AnyCancellable?
    private var autoPaused = false
    private var retryAfter: Date?
    private var foreground = true
    var vault: SSHVault { store.vault }
    var enabled: Bool { vault.payload?.sync?.enabled == true }
    var provider: MobileSyncTargetStore.Provider { selection?.provider ?? .icloud }
    var savedWebDAV: MobileWebDAVTarget? { selection?.webDAV }
    var lastSuccess: Date? {
      guard let state = vault.payload?.sync, selection?.profile?.matches(state) == true else { return nil }
      return state.lastSuccess
    }
    init(store: MobileHostStore, backend: (any SSHVaultSyncBackend)? = nil) {
      self.store = store
      cloudBackend = backend ?? SSHVaultCloudKit()
      targetStore = MobileSyncTargetStore(url: store.vault.url.deletingLastPathComponent()
        .appendingPathComponent("sync-target-v1.json"))
      do { selection = try targetStore.load() } catch {
        status = L10n.tr("无法读取同步目标。同步已停止，本机库已保留。")
      }
      store.vault.onLock(UUID()) { [weak self] in
        guard let self, !self.joining else { return }
        self.suspend()
      }
      if let name = cloudBackend.accountChangeNotification {
        accountObserver = NotificationCenter.default.publisher(for: name).receive(
          on: DispatchQueue.main
        ).sink { [weak self] _ in
          guard let self, self.provider == .icloud else { return }
          self.suspend()
          self.autoPaused = true
          self.status = L10n.tr("Apple Account 状态变化，同步已暂停；请核对账号后手动同步。")
        }
      }
    }
    private func run(
      service: MobileSyncTargetStore.Provider? = nil, _ work: @escaping @MainActor () async throws -> Void
    ) async {
      guard foreground, !busy else { return }
      let service = service ?? provider
      busy = true
      store.migrating = true
      let token = epoch
      let task = Task {
        do {
          try Task.checkCancellation()
          try await work()
        } catch is CancellationError {
          if epoch == token { status = L10n.tr("操作已停止，本机数据已保留。") }
        } catch {
          guard epoch == token else { return }
          let failure = service == .icloud ? cloudBackend.failure(error) : SSHSyncFailure.classify(error)
          if let delay = failure.retryAfter { retryAfter = Date().addingTimeInterval(max(1, delay)) }
          if failure.requiresUserAction { autoPaused = true }
          status = failure.message(service: service.label)
        }
      }
      active = task
      await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
      active = nil
      busy = false
      store.migrating = false
      store.reloadVault()
    }

    private func currentSelection() throws -> MobileSyncTargetStore.Selection {
      guard let selection, try targetStore.load() == selection else { throw SSHSyncError.accountChanged }
      return selection
    }

    private func selectedBackend() throws -> (any SSHVaultSyncBackend, SSHSyncTargetProfile) {
      let value = try currentSelection()
      guard let profile = value.profile else { throw SSHSyncError.invalid }
      if value.provider == .icloud { return (cloudBackend, profile) }
      #if os(iOS)
        if let target = value.webDAV { return (MobileWebDAVBackend(target: target), profile) }
      #endif
      throw SSHSyncError.unavailable
    }

    private func account(_ backend: any SSHVaultSyncBackend) async throws -> String {
      let account = try await backend.account()
      guard !account.isEmpty, account.utf8.count <= 256,
        account.rangeOfCharacter(from: .controlCharacters) == nil
      else { throw SSHSyncError.invalid }
      return account
    }

    func selectProvider(_ provider: MobileSyncTargetStore.Provider) async {
      guard provider != self.provider else { return }
      await run(service: provider) {
        let current = try self.currentSelection()
        let context = try self.selectionContext()
        var next = current
        next.provider = provider
        if provider == .webdav {
          #if os(iOS)
            guard let target = next.webDAV else { throw SSHSyncError.invalid }
            try await MobileWebDAVBackend(target: target).probe()
          #else
            throw SSHSyncError.unavailable
          #endif
        } else {
          _ = try await self.account(self.cloudBackend)
        }
        try self.check(context.token, context.generation, context.bytes)
        try self.commitSelection(next, previous: current)
      }
    }

    #if os(iOS)
      func configureWebDAV(endpoint: String, directory: String, username: String, password: String) async {
        await run(service: .webdav) {
          let current = try self.currentSelection()
          let context = try self.selectionContext()
          let saved = current.webDAV
          let existing = saved?.endpoint == endpoint && saved?.directory == directory &&
            saved?.username == username && saved?.namespace == MobileWebDAVTarget.currentNamespace ? saved : nil
          let target = existing ?? MobileWebDAVTarget(
            id: UUID(), endpoint: endpoint, directory: directory, username: username,
            namespace: MobileWebDAVTarget.currentNamespace)
          let candidate = MobileWebDAVBackend(target: target, credential: { password })
          try await candidate.probe()
          try self.check(context.token, context.generation, context.bytes)
          guard try self.currentSelection() == current else { throw SSHSyncError.accountChanged }
          var next = current
          next.provider = .webdav
          next.webDAV = target
          let keychainAccount = try target.credentialAccount()
          let oldPassword = try MobileSecrets.read(keychainAccount)
          try MobileSecrets.write(password, account: keychainAccount)
          do {
            guard try MobileSecrets.read(keychainAccount) == password else {
              throw SSHSyncFailure(kind: .authentication)
            }
            try self.commitSelection(next, previous: current)
          } catch {
            try MobileSecrets.write(oldPassword, account: keychainAccount)
            throw error
          }
        }
      }
    #endif

    private func selectionContext() throws -> (token: UUID, generation: UUID, bytes: Data?) {
      guard !enabled, !vault.syncEditing else {
        throw SSHCatalogError.invalid(L10n.tr("请先关闭当前目标的同步；本机和云端数据会保留。"))
      }
      return (epoch, vault.generation, vault.exists ? try vault.encryptedSnapshot() : nil)
    }

    private func commitSelection(_ next: MobileSyncTargetStore.Selection, previous: MobileSyncTargetStore.Selection) throws {
      try targetStore.save(next, expected: previous)
      selection = next
      suspend(cancelActive: false)
      autoPaused = false
      retryAfter = nil
      status = L10n.tr("已选择 \(provider.label)。请加入已有保险库，或在目标为空时启用同步。")
    }

    private func check(_ token: UUID, _ generation: UUID, _ bytes: Data?) throws {
      try Task.checkCancellation()
      guard foreground, !vault.syncEditing, epoch == token, vault.generation == generation,
        (vault.exists ? try vault.encryptedSnapshot() : nil) == bytes
      else { throw SSHSyncError.localChanged }
      _ = try currentSelection()
    }
    func checkAvailability() async {
      await run {
        let (backend, profile) = try self.selectedBackend()
        if profile == .icloud {
          _ = try await self.account(backend)
        } else {
          try await backend.probe()
        }
        try Task.checkCancellation()
        _ = try self.currentSelection()
        self.status = L10n.tr("\(self.provider.label) 连接可用。可加入已有库或创建新库。")
      }
    }
    func create(password: String) async {
      await run {
        guard !self.vault.exists, password.count >= 12 else {
          throw SSHCatalogError.invalid(L10n.tr("库密码至少 12 个字符；已有本机库请先解锁。"))
        }
        let token = self.epoch
        let generation = self.vault.generation
        var payload = try self.store.migrationPayload()
        payload.migrationArchive["ion.mobile.recovery-unconfirmed"] = Data([1])
        let (backend, _) = try self.selectedBackend()
        let account = try await self.account(backend)
        guard try await backend.fetch(account: account) == nil else {
          throw SSHSyncError.differentVault
        }
        try self.check(token, generation, nil)
        self.recoveryKey = try await self.vault.create(payload, password: password) {
          try self.check(token, generation, nil)
        }
        self.status = L10n.tr("本机加密库已创建。请保存恢复密钥并确认后开启同步。")
      }
    }
    func acknowledgeRecovery() {
      guard recoveryKey != nil else {
        status = L10n.tr("请先生成并保存恢复密钥。")
        return
      }
      do {
        try vault.update {
          $0.migrationArchive.removeValue(forKey: "ion.mobile.recovery-unconfirmed")
        }
        recoveryKey = nil
      } catch { status = error.localizedDescription }
    }
    var recoveryUnconfirmed: Bool {
      vault.payload?.migrationArchive["ion.mobile.recovery-unconfirmed"] != nil
    }
    func renewRecovery() async {
      await run {
        guard self.recoveryUnconfirmed else { throw SSHSyncError.invalid }
        self.recoveryKey = try self.vault.renewRecoveryKey()
      }
    }
    func unlock(password: String) async {
      await run {
        try await self.vault.unlock(password: password)
        self.status = L10n.tr("本机库已解锁。")
      }
    }
    func localUnlock() async {
      await run {
        try await self.vault.unlockUsingLocalAuthentication(reason: L10n.tr("解锁本机 Ion SSH 连接库"))
        self.status = L10n.tr("本机库已解锁。")
      }
    }
    func setLocalUnlock(_ enabled: Bool) async {
      await run {
        if enabled {
          try await self.vault.enableLocalUnlock()
        } else {
          try self.vault.disableLocalUnlock()
        }
        self.status = enabled ? L10n.tr("已启用本机系统认证解锁。") : L10n.tr("已关闭本机系统认证解锁。")
      }
    }
    func recover(_ key: String, newPassword: String) async {
      await run {
        try await self.vault.recover(recovery: key, newPassword: newPassword)
        self.status = L10n.tr("本机库已恢复，请同步更新库密码。")
      }
    }
    func changePassword(_ password: String) async {
      await run {
        try await self.vault.changePassword(password)
        self.status = self.enabled
          ? L10n.tr("本机库密码已更新。请同步以更新其他设备。")
          : L10n.tr("本机库密码已更新。")
      }
    }
    func enable() async {
      await run {
        guard self.recoveryKey == nil, !self.recoveryUnconfirmed else {
          throw SSHCatalogError.invalid(L10n.tr("请先确认保存恢复密钥。"))
        }
        let bytes = try self.vault.encryptedSnapshot()
        let token = self.epoch
        let generation = self.vault.generation
        let (backend, profile) = try self.selectedBackend()
        let old = self.vault.payload?.sync
        if let old, old.enabled, !profile.matches(old) { throw SSHSyncError.accountChanged }
        let account = try await self.account(backend)
        let linked = old.map { profile.matches($0) && $0.account == account } ?? false
        if let old, profile.matches(old), !linked { throw SSHSyncError.accountChanged }
        if let remote = try await backend.fetch(account: account) {
          guard (old == nil && profile == .icloud) || linked else { throw SSHSyncError.differentVault }
          try remote.validate()
          _ = try self.vault.openSync(remote.bytes)
        } else if linked, let old, !old.base.entries.isEmpty || old.header != nil {
          throw SSHCatalogError.invalid(L10n.tr("原云端库已不存在，已停止同步；不会自动重建已删除的云端库。"))
        }
        try self.check(token, generation, bytes)
        if old != nil && !linked {
          try self.vault.backup(to: self.vault.url.appendingPathExtension(
            "before-sync-target-" + UUID().uuidString))
        }
        try self.vault.update { payload in
          var state = (linked ? payload.sync : nil) ??
            SSHVaultSyncState(backend: profile.provider, account: account)
          state.enabled = true
          state.targetID = profile.id
          payload.sync = state
        }
      }
      if enabled { await synchronize() }
    }
    func previewJoin(secret: String, recovery: Bool) async {
      guard !busy else { return }
      previewExpiration?.cancel()
      preview = nil
      previewLoading = true
      defer { previewLoading = false }
      await run {
        guard !self.enabled, !self.vault.localUnlockEnabled else {
          throw SSHCatalogError.invalid(L10n.tr("加入已有库前，请关闭同步和本机系统认证解锁。"))
        }
        let original = self.vault.exists ? try self.vault.encryptedSnapshot() : nil
        let generation = self.vault.generation
        let token = self.epoch
        let localHosts = try SSHSyncCodec.encode(self.store.hosts)
        let local = try self.store.migrationPayload()
        let (backend, profile) = try self.selectedBackend()
        let account = try await self.account(backend)
        guard let remote = try await backend.fetch(account: account) else {
          throw SSHCatalogError.invalid(L10n.tr("当前账号和环境下未找到 Ion SSH 云端库。"))
        }
        try remote.validate()
        let envelope = try SSHVaultCrypto.decode(remote.bytes)
        let key = try await Task.detached {
          try recovery
            ? SSHVaultCrypto.recover(remote.bytes, recovery: secret)
            : SSHVaultCrypto.unlock(remote.bytes, password: secret)
        }.value
        let document = try SSHVault.decodeSync(envelope, key: key)
        try self.check(token, generation, original)
        guard localHosts == (try SSHSyncCodec.encode(self.store.hosts)) else {
          throw SSHSyncError.localChanged
        }
        var combined = document
        for (id, body) in try SSHSyncCodec.project(local) {
          if let existing = combined.entries[id], existing.body != body {
            throw SSHCatalogError.invalid(L10n.tr("本机与云端有相同 ID 的不同记录。请先处理，双方数据均已保留。"))
          }
          combined.entries[id] = combined.entries[id] ?? SSHSyncEntry(body: body)
        }
        var payload = try SSHSyncCodec.apply(combined, to: local, source: MobileVaultBridge.source)
        payload.sync = SSHVaultSyncState(
          enabled: true, backend: profile.provider, account: account,
          base: document, header: SSHSyncKeyHeader(envelope), targetID: profile.id)
        self.preview = JoinPreview(
          payload: payload, header: SSHSyncKeyHeader(envelope), key: key, remote: remote,
          original: original, localHosts: localHosts, generation: generation, epoch: token)
        self.expirePreviewAfterDelay()
        self.status = L10n.tr("预览已就绪，确认后合并；不会上传私钥及终端设置。")
      }
    }
    func confirmJoin() async {
      guard let preview else { return }
      await run {
        try self.check(preview.epoch, preview.generation, preview.original)
        let (backend, profile) = try self.selectedBackend()
        guard preview.localHosts == (try SSHSyncCodec.encode(self.store.hosts)),
          let state = preview.payload.sync, profile.matches(state),
          try await self.account(backend) == state.account,
          let current = try await backend.fetch(account: state.account),
          current.bytes == preview.remote.bytes,
          current.revision == preview.remote.revision
        else { throw SSHSyncError.remoteChanged }
        try self.check(preview.epoch, preview.generation, preview.original)
        guard try await self.account(backend) == state.account else { throw SSHSyncError.accountChanged }
        try self.check(preview.epoch, preview.generation, preview.original)
        self.joining = true
        defer { self.joining = false }
        try self.vault.joinSync(
          preview.payload, header: preview.header, rawKey: preview.key, expected: preview.original)
        self.previewExpiration?.cancel()
        self.preview = nil
        self.store.reloadVault()
        self.status = L10n.tr("已加入现有 SSH 库，请在本机绑定缺少的私钥。")
      }
      if enabled { await synchronize() }
    }
    private func expirePreviewAfterDelay() {
      previewExpiration?.cancel()
      previewExpiration = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(300)) } catch { return }
        self?.cancelPreview()
      }
    }

    func cancelPreview() {
      guard preview != nil || previewLoading else { return }
      previewExpiration?.cancel()
      preview = nil
      epoch = UUID()
      active?.cancel()
    }
    func disable() {
      guard !busy else { return }
      do {
        try vault.update { $0.sync?.enabled = false }
        suspend()
        status = L10n.tr("同步已关闭，本机及云端数据均保留。")
      } catch { status = error.localizedDescription }
    }
    func lock() {
      suspend()
      vault.lock()
      store.reloadVault()
      status = L10n.tr("本机库已锁定。")
    }
    func suspend(cancelActive: Bool = true) {
      epoch = UUID()
      if cancelActive { active?.cancel() }
      previewExpiration?.cancel()
      preview = nil
      choices = [:]
      conflicts = []
      passwordConflict = false
      conflictSnapshot = nil
      conflictRevision = nil
      conflictDigest = nil
      scheduled?.cancel()
      recoveryKey = nil
    }
    func setForeground(_ active: Bool) {
      foreground = active
      if active {
        schedule()
      } else {
        suspend()
        vault.lock()
        store.reloadVault()
      }
    }
    func schedule() {
      guard foreground, enabled, !autoPaused, !busy else { return }
      scheduled?.cancel()
      scheduled = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self else { return }
        self.scheduled = nil
        await self.synchronize(automatic: true)
      }
    }
    func synchronize(automatic: Bool = false) async {
      guard foreground, enabled, !vault.syncEditing, recoveryKey == nil,
        !automatic || !autoPaused else { return }
      if let retryAfter, retryAfter > Date() {
        status = L10n.tr("\(provider.label) 请求稍后重试，本机修改已保留。")
        return
      }
      await run {
        guard let payload = self.vault.payload, var state = payload.sync else {
          throw SSHVaultError.locked
        }
        let token = self.epoch
        let generation = self.vault.generation
        let before = try self.vault.encryptedSnapshot()
        let (backend, profile) = try self.selectedBackend()
        guard profile.matches(state) else { throw SSHSyncError.accountChanged }
        let account = try await self.account(backend)
        guard state.account == account else { throw SSHSyncError.accountChanged }
        let remote = try await backend.fetch(account: account)
        try self.check(token, generation, before)
        let local = SSHSyncCodec.stage(try SSHSyncCodec.project(payload), state: state)
        let localHeader = try self.vault.syncHeader()
        let remoteHeader: SSHSyncKeyHeader
        let document: SSHSyncDocument
        if let remote {
          try remote.validate()
          (remoteHeader, document) = try self.vault.openSync(remote.bytes)
        } else {
          guard state.base.entries.isEmpty, state.header == nil else {
            throw SSHCatalogError.invalid(L10n.tr("原云端库已不存在，已停止同步；不会自动重建已删除的云端库。"))
          }
          remoteHeader = localHeader
          document = SSHSyncDocument()
        }
        let digest = remote.map { SHA256.hash(data: $0.bytes) }
        let reviewed = self.conflictSnapshot == before && self.conflictRevision == remote?.revision &&
          self.conflictDigest == digest
        let choices = reviewed ? self.choices : [:]
        let merged = SSHSyncCodec.merge(
          base: state.base, local: local, remote: document, pending: state.pending, choices: choices
        )
        let header: SSHSyncKeyHeader
        var passwordConflict = false
        if localHeader == remoteHeader || state.header == localHeader {
          header = remoteHeader
        } else if state.header == remoteHeader {
          header = localHeader
        } else if let local = choices["$password"] {
          header = local ? localHeader : remoteHeader
        } else {
          header = localHeader
          passwordConflict = true
        }
        if !merged.conflicts.isEmpty || passwordConflict {
          self.conflicts = merged.conflicts
          self.passwordConflict = passwordConflict
          self.conflictSnapshot = before
          self.conflictRevision = remote?.revision
          self.conflictDigest = digest
          self.choices = choices
          throw SSHSyncError.conflicts
        }
        var applied = try SSHSyncCodec.apply(
          merged.document, to: payload, source: MobileVaultBridge.source)
        if remote == nil || merged.document != document || header != remoteHeader {
          state.pending = local
          try self.vault.update(recordActivity: false) { $0.sync = state }
          let staged = try self.vault.encryptedSnapshot()
          try await backend.save(
            self.vault.sealSync(merged.document, header: header), replacing: remote?.revision,
            account: account)
          try self.check(token, generation, staged)
        }
        let expected = try self.vault.encryptedSnapshot()
        guard try await self.account(backend) == account else { throw SSHSyncError.accountChanged }
        try self.check(token, generation, expected)
        state.base = merged.document
        state.pending = nil
        state.header = header
        state.lastSuccess = Date()
        applied.sync = state
        try self.vault.commitSync(applied, header: header, expected: expected)
        self.store.reloadVault()
        self.conflicts = []
        self.passwordConflict = false
        self.choices = [:]
        self.retryAfter = nil
        self.autoPaused = false
        self.status = L10n.tr("SSH 保险库已与 \(self.provider.label) 同步。")
      }
    }
  }
#endif

#if ION_CLOUD_VALIDATION
  import Foundation
  import CloudKit

  /// Disposable encrypted-file transport for repeatable protocol tests; never CloudKit.
  @MainActor final class MobileCloudFixtureBackend: SSHVaultSyncBackend {
    struct Head: Codable {
      var bytes: Data
      var revision: Data
    }
    let identifier = "icloud-v1"
    let url: URL
    var accountID = "Development:ion-cloud-fixture-account"
    var timeoutAfterSave = false
    var beforeSave: (() throws -> Void)?
    init(url: URL) { self.url = url }
    func account() async throws -> String { accountID }
    func fetch(account: String) async throws -> SSHSyncRemote? {
      guard account == accountID else { throw SSHSyncError.accountChanged }
      guard FileManager.default.fileExists(atPath: url.path) else { return nil }
      let value = try JSONDecoder().decode(Head.self, from: Data(contentsOf: url))
      return SSHSyncRemote(bytes: value.bytes, revision: value.revision)
    }
    func save(_ bytes: Data, replacing revision: Data?, account: String) async throws {
      try beforeSave?()
      let old = try await fetch(account: account)
      guard old?.revision == revision else { throw SSHSyncError.remoteChanged }
      let next = Head(bytes: bytes, revision: Data(UUID().uuidString.utf8))
      try JSONEncoder().encode(next).write(to: url, options: .atomic)
      if timeoutAfterSave {
        timeoutAfterSave = false
        throw URLError(.timedOut)
      }
    }
  }

  @MainActor final class MobileCloudDiagnosticBackend: SSHVaultSyncBackend {
    let base: SSHVaultCloudKit
    let root: URL
    private(set) var lastFailure: SSHSyncFailure?
    var identifier: String { base.identifier }
    var accountChangeNotification: Notification.Name? { base.accountChangeNotification }
    init(zone: String, root: URL) {
      base = SSHVaultCloudKit(zoneName: zone)
      self.root = root
    }
    private func record(_ error: Error, operation: String) {
      lastFailure = base.failure(error)
      let value = error as NSError
      var diagnostic = [
        "operation": operation, "domain": value.domain, "code": String(value.code),
        "description": value.localizedDescription,
      ]
      if let reason = value.userInfo[NSLocalizedFailureReasonErrorKey] as? String {
        diagnostic["reason"] = String(reason.prefix(1000))
      }
      if let reason = value.userInfo[NSDebugDescriptionErrorKey] as? String {
        diagnostic["debug"] = String(reason.prefix(1000))
      }
      if let reason = value.userInfo["ServerErrorDescription"] as? String {
        diagnostic["server"] = String(reason.prefix(1000))
      }
      if let cause = value.userInfo[NSUnderlyingErrorKey] as? NSError {
        diagnostic["underlying"] =
          cause.domain + ":" + String(cause.code) + " " + cause.localizedDescription
      }
      if let data = try? JSONEncoder().encode(diagnostic) {
        try? data.write(to: root.appendingPathComponent("cloud-diagnostic.json"), options: .atomic)
      }
    }
    func account() async throws -> String {
      do { return try await base.account() } catch {
        record(error, operation: "account")
        throw error
      }
    }
    func fetch(account: String) async throws -> SSHSyncRemote? {
      do {
        let value = try await base.fetch(account: account)
        lastFailure = nil
        return value
      } catch {
        record(error, operation: "fetch")
        throw error
      }
    }
    func save(_ bytes: Data, replacing revision: Data?, account: String) async throws {
      do { try await base.save(bytes, replacing: revision, account: account) } catch {
        record(error, operation: "save")
        throw error
      }
    }
    func failure(_ error: Error) -> SSHSyncFailure { base.failure(error) }
  }

  @MainActor enum MobileCloudValidation {
    static let password = "ion-cloud-fixture-password-2026"
    private static func liveAccount(_ backend: any SSHVaultSyncBackend) async throws -> String {
      for attempt in 0..<12 {
        do { return try await backend.account() } catch let error as CKError
          where [.networkUnavailable, .networkFailure].contains(error.code) && attempt < 11 {
          try await Task.sleep(for: .seconds(5))
        }
      }
      throw SSHSyncError.unavailable
    }
    static func runLive(root: URL, phase: String) async throws -> [String] {
      let zone = try String(contentsOf: root.appendingPathComponent("zone.txt"), encoding: .utf8)
      guard zone.hasPrefix("IonMobileInterop-"), zone.count < 100 else {
        throw SSHSyncError.invalid
      }
      let store = MobileHostStore(url: root.appendingPathComponent("live/hosts.json"))
      let backend = MobileCloudDiagnosticBackend(zone: zone, root: root)
      let cloud = MobileCloudSync(store: store, backend: backend)
      store.cloud = cloud
      let account = try await liveAccount(backend)
      guard account.hasPrefix("Development:") else { throw SSHSyncError.accountChanged }
      var checks = ["live-ios-cloudkit-account-available"]
      if phase == "live-one" {
        for attempt in 0..<12 {
          await cloud.previewJoin(secret: password, recovery: false)
          if cloud.preview != nil { break }
          guard let failure = backend.lastFailure,
            [.offline, .timeout, .serviceUnavailable, .rateLimited].contains(failure.kind),
            attempt < 11
          else { break }
          try await Task.sleep(for: .seconds(5))
        }
        guard cloud.preview?.payload.hosts.count == 4 else {
          throw MobileError.message(cloud.status)
        }
        for attempt in 0..<12 {
          await cloud.confirmJoin()
          if cloud.enabled { break }
          guard let failure = backend.lastFailure,
            [.offline, .timeout, .serviceUnavailable, .rateLimited].contains(failure.kind),
            attempt < 11
          else { break }
          try await Task.sleep(for: .seconds(5))
        }
        guard cloud.enabled, store.hosts.count == 4 else { throw MobileError.message(cloud.status) }
        checks.append("live-mac-cloudkit-vault-downloaded-on-ios")
        var host = store.hosts.first { $0.alias == "mac-shared" }!
        host.name = "Edited on iPhone"
        host.favorite = true
        try store.save(host)
        try store.save(
          MobileHost(
            name: "Created on iPhone", hostname: "192.0.2.99", username: "mobile",
            alias: "mobile-created"))
        await cloud.synchronize()
        guard cloud.lastSuccess != nil, cloud.conflicts.isEmpty else {
          throw MobileError.message(cloud.status)
        }
        checks.append("live-ios-edits-created-and-uploaded-to-cloudkit")
      } else {
        await cloud.unlock(password: password)
        await cloud.synchronize()
        guard
          store.hosts.first(where: { $0.alias == "mobile-created" })?.name == "Mac received iPhone",
          !store.hosts.contains(where: { $0.alias == "mac-local" })
        else { throw MobileError.message(cloud.status) }
        checks.append("live-mac-received-ios-and-ios-received-mac-reply-delete")
      }
      cloud.suspend()
      store.vault.lock()
      return checks
    }
    static func run(root: URL, phase: String) async throws -> [String] {
      let manager = FileManager.default
      let store = MobileHostStore(url: root.appendingPathComponent("hosts.json"))
      let backend = MobileCloudFixtureBackend(url: root.appendingPathComponent("remote.json"))
      let cloud = MobileCloudSync(store: store, backend: backend)
      store.cloud = cloud
      var passed: [String] = []
      func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw MobileError.message(name + " · " + cloud.status) }
        passed.append(name)
        try JSONEncoder().encode(passed).write(
          to: root.appendingPathComponent("cloud-checkpoint.json"), options: .atomic)
      }
      if phase == "one" {
        await cloud.previewJoin(secret: "wrong password", recovery: false)
        try check(cloud.preview == nil && !store.vault.exists, "wrong-password-preserves-local")
        await cloud.previewJoin(secret: password, recovery: false)
        try check(
          cloud.preview?.payload.hosts.count == 4 && !store.vault.exists,
          "mac-encrypted-v1-preview-on-mobile")
        await cloud.confirmJoin()
        try check(cloud.enabled && store.hosts.count == 4, "mobile-joins-existing-mac-vault")
        let privateHost = store.hosts.first { $0.alias == "mac-private" }!
        try check(
          privateHost.authentication == "privateKey" && privateHost.connectionIssue != nil,
          "private-key-requires-device-binding")
        let unsupported = store.hosts.first { $0.alias == "mac-agent" }!
        try check(
          unsupported.proxyJump == "jump-fixture" && unsupported.authentication == "agent"
            && unsupported.connectionIssue != nil, "unsupported-fields-preserved")
        let shared = store.hosts.first { $0.alias == "mac-shared" }!
        try check(
          try store.password(for: shared) == "fixture-shared-password",
          "opted-in-password-downloads")
        let local = store.hosts.first { $0.alias == "mac-local" }!
        try check(try store.password(for: local) == nil, "local-only-mac-password-excluded")
        try check(
          shared.group == "Production / Servers" && shared.tags == ["linux", "fixture"],
          "nested-groups-and-tags-download")
        var edited = shared
        edited.name = "Edited on iPhone"
        edited.favorite = true
        try store.save(edited)
        let mobile = MobileHost(
          name: "Created on iPhone", hostname: "192.0.2.99", username: "mobile",
          alias: "mobile-created")
        try store.save(mobile)
        await cloud.synchronize()
        try check(
          cloud.conflicts.isEmpty && cloud.lastSuccess != nil && cloud.enabled,
          "mobile-edits-and-create-upload")
        let remote = try await backend.fetch(account: backend.accountID)!
        let (_, document) = try store.vault.openSync(remote.bytes)
        let bodies = try SSHSyncCodec.project(store.vault.payload!)
        try check(
          document.entries["host:" + shared.id.uuidString]?.body
            == bodies["host:" + shared.id.uuidString], "mobile-upload-uses-mac-projection")
        let plaintext = String(data: try SSHSyncCodec.encode(document), encoding: .utf8)!
        try check(
          !plaintext.contains("/Users/") && !plaintext.contains("BEGIN OPENSSH")
            && !plaintext.contains("fontSize"), "paths-private-key-terminal-settings-excluded")
        let before = try store.vault.encryptedSnapshot()
        cloud.lock()
        try check(store.hosts.isEmpty && !store.vault.unlocked, "locking-hides-mobile-vault")
        await cloud.unlock(password: password)
        try check(
          store.hosts.count == 5 && before == (try store.vault.encryptedSnapshot()),
          "unlock-retains-sync-state")
      } else {
        await cloud.unlock(password: password)
        await cloud.synchronize()
        try check(
          store.hosts.first { $0.alias == "mobile-created" }?.name == "Mac received iPhone",
          "mac-reads-mobile-then-mobile-reads-mac")
        try check(
          !store.hosts.contains { $0.alias == "mac-local" }, "mac-delete-downloads-on-mobile")
        var mobile = store.hosts.first { $0.alias == "mobile-created" }!
        mobile.hostname = "192.0.2.100"
        try store.save(mobile)
        backend.timeoutAfterSave = true
        await cloud.synchronize()
        try check(store.vault.payload?.sync?.pending != nil, "uncertain-upload-persists-pending")
        await cloud.synchronize()
        try check(
          store.vault.payload?.sync?.pending == nil && cloud.conflicts.isEmpty,
          "uncertain-upload-reconciles-without-conflict")
        // Simulate a concurrent edit made after the common base on another device.
        let remote = try await backend.fetch(account: backend.accountID)!
        let (header, document) = try store.vault.openSync(remote.bytes)
        var remoteDocument = document
        let id = "host:" + mobile.id.uuidString
        var remoteHost = try JSONDecoder().decode(
          SSHSyncHost.self, from: remoteDocument.entries[id]!.body!)
        remoteHost.displayName = "Concurrent Mac version"
        remoteDocument.entries[id] = SSHSyncEntry(body: try SSHSyncCodec.encode(remoteHost))
        try await backend.save(
          store.vault.sealSync(remoteDocument, header: header), replacing: remote.revision,
          account: backend.accountID)
        mobile.name = "Concurrent iPhone version"
        try store.save(mobile)
        await cloud.synchronize()
        try check(cloud.conflicts.count == 1, "concurrent-record-edit-requires-review")
        cloud.choices[id] = true
        await cloud.synchronize()
        try check(
          cloud.conflicts.isEmpty && store.hosts.first { $0.id == mobile.id }?.name == mobile.name,
          "explicit-conflict-choice-syncs")
        let before = try Data(contentsOf: backend.url)
        backend.accountID = "Development:another-fixture-account"
        await cloud.synchronize()
        try check(before == (try Data(contentsOf: backend.url)), "account-switch-cannot-upload")
        backend.accountID = "Development:ion-cloud-fixture-account"
        let newLink = MobileHostStore(url: root.appendingPathComponent("new-empty/hosts.json"))
        let newCloud = MobileCloudSync(store: newLink, backend: backend)
        await newCloud.create(password: password)
        try check(
          !newLink.vault.exists && before == (try Data(contentsOf: backend.url)),
          "empty-device-cannot-overwrite-cloud")
        let stale = remote
        do {
          try await backend.save(stale.bytes, replacing: stale.revision, account: backend.accountID)
          throw MobileError.message("stale save accepted")
        } catch SSHSyncError.remoteChanged {
          passed.append("conditional-save-rejects-stale-revision")
        }
        try manager.removeItem(at: backend.url)
        await cloud.synchronize()
        try check(
          !manager.fileExists(atPath: backend.url.path) && !store.hosts.isEmpty,
          "deleted-cloud-vault-not-recreated")
        try before.write(to: backend.url, options: .atomic)
        // Exercise migration of an existing local JSON record and device-only password.
        let migrationRoot = root.appendingPathComponent("migration")
        let migrated = MobileHostStore(url: migrationRoot.appendingPathComponent("hosts.json"))
        let transport = MobileCloudFixtureBackend(
          url: migrationRoot.appendingPathComponent("remote.json"))
        let migrationCloud = MobileCloudSync(store: migrated, backend: transport)
        migrated.cloud = migrationCloud
        let legacy = MobileHost(
          name: "Legacy mobile", hostname: "192.0.2.70", username: "legacy", group: "Work")
        defer { try? MobileSecrets.remove(legacy.credentialAccount + ".password") }
        try migrated.saveConnection(
          legacy, password: "device-only-fixture", key: nil, importedKey: false)
        await migrationCloud.create(password: password)
        try check(
          migrated.hosts.first?.id == legacy.id
            && (try migrated.password(for: migrated.hosts[0])) == "device-only-fixture",
          "legacy-json-and-keychain-password-migrate")
        await migrationCloud.enable()
        try check(
          !FileManager.default.fileExists(atPath: transport.url.path)
            && migrationCloud.recoveryKey != nil,
          "recovery-confirmation-required-before-first-upload")
        guard let originalRecovery = migrationCloud.recoveryKey else {
          throw MobileError.message(migrationCloud.status)
        }
        migrationCloud.suspend()
        await migrationCloud.renewRecovery()
        guard let newRecovery = migrationCloud.recoveryKey else {
          throw MobileError.message(migrationCloud.status)
        }
        try check(
          originalRecovery != newRecovery && migrationCloud.recoveryUnconfirmed,
          "interrupted-recovery-setup-can-reissue-key")
        migrationCloud.acknowledgeRecovery()
        await migrationCloud.enable()
        try check(
          migrationCloud.enabled && FileManager.default.fileExists(atPath: transport.url.path),
          "confirmed-new-mobile-vault-can-sync")
        var migratedHost = migrated.hosts[0]
        migratedHost.syncCredentials = true
        try migrated.saveConnection(
          migratedHost, password: "explicitly-shared-fixture", key: nil, importedKey: false)
        await migrationCloud.synchronize()
        let uploaded = try await transport.fetch(account: transport.accountID)!
        let (_, uploadedDocument) = try migrated.vault.openSync(uploaded.bytes)
        let synced = try JSONDecoder().decode(
          SSHSyncHost.self, from: uploadedDocument.entries["host:" + legacy.id.uuidString]!.body!)
        try check(
          synced.shareCredentials && synced.password == "explicitly-shared-fixture",
          "mobile-per-host-opt-in-shares-only-saved-password")
        migratedHost.hostname = "192.0.2.71"
        try migrated.save(migratedHost)
        try check(
          try migrated.password(for: migrated.hosts[0]) == nil,
          "destination-edit-clears-previous-password")
        let snapshot = try migrated.vault.encryptedSnapshot()
        migrationCloud.disable()
        try check(
          !migrationCloud.enabled && migrated.vault.exists && !migrated.hosts.isEmpty
            && snapshot != (try migrated.vault.encryptedSnapshot()), "disable-sync-keeps-local-data"
        )
        migrationCloud.suspend()
        migrated.vault.lock()

      }
      cloud.suspend()
      store.vault.lock()
      return passed
    }
  }

  #if os(iOS)
    import SwiftUI
    struct MobileCloudValidationView: View {
      @State private var message = "正在验证 SSH 云端同步；若出现系统联网提示，请允许 Ion Sync Test 联网。"
      var body: some View {
        Text(message).padding().task {
          guard Bundle.main.bundleIdentifier == "io.mamahuhu.ion.ios.cloud-validation" else {
            return
          }
          let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
          let phase = ProcessInfo.processInfo.environment["ION_CLOUD_PHASE"] ?? "one"
          do {
            let passed: [String]
            if phase.hasPrefix("webdav-") {
              passed = try await MobileWebDAVValidation.run(root: root, phase: phase)
            } else if phase.hasPrefix("live-") {
              passed = try await MobileCloudValidation.runLive(root: root, phase: phase)
            } else {
              passed = try await MobileCloudValidation.run(root: root, phase: phase)
            }
            let result = try JSONEncoder().encode(passed)
            try result.write(
              to: root.appendingPathComponent("cloud-" + phase + "-results.json"), options: .atomic)
            message = "Passed \(passed.count) checks"
          } catch {
            message = error.localizedDescription
            try? Data(message.utf8).write(
              to: root.appendingPathComponent("cloud-error.txt"), options: .atomic)
          }
        }
      }
    }
  #endif
#endif

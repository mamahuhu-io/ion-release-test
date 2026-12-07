#if os(iOS) && ION_CLOUD_VALIDATION
  import Foundation
  import Security
  import SwiftUI

  @MainActor enum MobileWebDAVValidation {
    private static let password = "PUBLIC-ios-webdav-vault-password"
    private static let servicePassword = "synthetic-password"

    static func run(root: URL, phase: String) async throws -> [String] {
      guard let endpoint = ProcessInfo.processInfo.environment["ION_WEBDAV_FIXTURE"] else {
        throw SSHSyncError.invalid
      }
      if phase.hasPrefix("webdav-matrix-") {
        return try await runMatrix(root: root, phase: phase, endpoint: endpoint)
      }
      let manager = FileManager.default
      let writerRoot = root.appendingPathComponent("webdav-writer", isDirectory: true)
      try manager.createDirectory(at: writerRoot, withIntermediateDirectories: true)
      let writer = makeStore(root: writerRoot, cloudRoot: root)
      let cloud = writer.cloud
      let config = writerRoot.appendingPathComponent("sync-target-v1.json")
      var checks: [String] = []
      func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw MobileError.message(name + " · " + cloud.status) }
        checks.append(name)
      }
      if phase == "webdav-service" {
        guard let directory = ProcessInfo.processInfo.environment["ION_WEBDAV_DIRECTORY"],
          directory.hasPrefix("/"), directory.hasSuffix("/")
        else { throw SSHSyncError.invalid }
        await configure(cloud, endpoint: endpoint, directory: directory)
        guard let target = cloud.savedWebDAV else { throw MobileError.message(cloud.status) }
        try writer.save(MobileHost(name: "iPhone fixture", hostname: "192.0.2.40", username: "fixture"))
        await cloud.create(password: password)
        try check(cloud.recoveryKey != nil, "real-service-create-local")
        cloud.acknowledgeRecovery()
        await cloud.enable()
        let remote = try await fetch(target)
        try check(cloud.enabled && remote != nil && writer.vault.payload?.sync?.pending == nil,
                  "real-service-conditional-upload")
        let readerRoot = root.appendingPathComponent("webdav-service-reader", isDirectory: true)
        try manager.createDirectory(at: readerRoot, withIntermediateDirectories: true)
        let reader = makeStore(root: readerRoot, cloudRoot: root)
        await configure(reader.cloud, endpoint: endpoint, directory: directory)
        await reader.cloud.previewJoin(secret: password, recovery: false)
        try check(reader.cloud.preview?.payload.hosts.count == 1 && !reader.vault.exists,
                  "real-service-preview")
        await reader.cloud.confirmJoin()
        try check(reader.cloud.enabled && reader.hosts.count == 1, "real-service-join")
        reader.cloud.lock()
        cloud.lock()
        return checks
      }
      if phase == "webdav-one" {
        try check(cloud.provider == .icloud && !manager.fileExists(atPath: config.path), "legacy-icloud-default")
        await cloud.configureWebDAV(
          endpoint: "http://127.0.0.1/", directory: "/", username: "fixture", password: servicePassword)
        try check(cloud.provider == .icloud && !manager.fileExists(atPath: config.path), "reject-http-without-selection")
        await cloud.configureWebDAV(
          endpoint: endpoint, directory: "/drop-after-save/", username: "fixture", password: "wrong")
        try check(cloud.provider == .icloud && !manager.fileExists(atPath: config.path), "reject-auth-without-selection")
        await configure(cloud, endpoint: endpoint, directory: "/drop-after-save/")
        guard let target = cloud.savedWebDAV else { throw MobileError.message(cloud.status) }
        try check(cloud.provider == .webdav, "valid-https-selects-webdav")
        let keychainAccount = try target.credentialAccount()
        try check(
          try MobileSecrets.read(keychainAccount) == servicePassword &&
            MobileSecrets.query(keychainAccount)[kSecAttrSynchronizable as String] as? Bool == false,
          "device-only-keychain-round-trip")
        try check(try Data(contentsOf: config).range(of: Data(servicePassword.utf8)) == nil, "metadata-has-no-password")
        try writer.save(MobileHost(name: "iPhone fixture", hostname: "192.0.2.40", username: "fixture"))
        await cloud.create(password: password)
        try check(writer.vault.exists && cloud.recoveryKey != nil, "create-local-encrypted-vault")
        cloud.acknowledgeRecovery()
        await cloud.enable()
        try check(
          cloud.enabled && writer.vault.payload?.sync?.targetID == target.id &&
            writer.vault.payload?.sync?.pending != nil, "unknown-write-retains-pending")
        let remote = try await fetch(target)
        try check(remote != nil, "remote-committed-before-dropped-reply")
        cloud.setForeground(false)
        try check(!writer.vault.unlocked, "background-locks-vault")
        return checks
      }
      guard phase == "webdav-two", let target = cloud.savedWebDAV else { throw SSHSyncError.invalid }
      try check(cloud.provider == .webdav && !writer.vault.unlocked, "restart-loads-selected-target")
      await cloud.unlock(password: password)
      try check(writer.vault.payload?.sync?.pending != nil, "restart-retains-pending")
      let originalRemote = try await fetch(target)
      await cloud.synchronize()
      let recoveredRemote = try await fetch(target)
      try check(
        cloud.enabled && writer.vault.payload?.sync?.pending == nil &&
          originalRemote?.revision == recoveredRemote?.revision &&
          originalRemote?.bytes == recoveredRemote?.bytes, "reconcile-without-reupload")

      // The fixture closes only after committing. A synthetic administrator
      // can now clear the retained lock without touching the vault bytes.
      let transport = SharedDAVHTTPS()
      guard let folder = URL(string: endpoint + "/drop-after-save/IonVault/" + target.namespace + "/") else {
        throw SSHSyncError.invalid
      }
      let auth = Data("fixture:\(servicePassword)".utf8).base64EncodedString()
      let unlock = await transport.send(
        SharedDAVRequest(
          id: 1, method: "IONTESTUNLOCK", url: folder, headers: [], body: Data(),
          limit: 4096, deadline: SharedDAVClient.now() + 3000),
        authorization: "Basic " + auth)
      await transport.finish()
      try check(unlock.status == 204, "administrator-clears-retained-fixture-lock")

      let readerRoot = root.appendingPathComponent("webdav-reader", isDirectory: true)
      try manager.createDirectory(at: readerRoot, withIntermediateDirectories: true)
      let reader = makeStore(root: readerRoot, cloudRoot: root)
      await configure(reader.cloud, endpoint: endpoint, directory: "/drop-after-save/")
      await reader.cloud.previewJoin(secret: "wrong vault password", recovery: false)
      try check(reader.cloud.preview == nil && !reader.vault.exists, "wrong-vault-password-preserves-local")
      await reader.cloud.previewJoin(secret: password, recovery: false)
      try check(reader.cloud.preview?.payload.hosts.count == 1 && !reader.vault.exists, "join-is-preview-first")
      await reader.cloud.confirmJoin()
      try check(reader.cloud.enabled && reader.hosts.count == 1, "join-adopts-webdav-vault")
      reader.cloud.lock()

      await cloud.selectProvider(.icloud)
      try check(cloud.provider == .webdav && cloud.enabled, "switch-requires-disable")
      cloud.disable()
      let oldVault = try writer.vault.encryptedSnapshot()
      await cloud.selectProvider(.icloud)
      try check(cloud.provider == .icloud && !cloud.enabled, "explicit-switch-selects-icloud")
      try check(try writer.vault.encryptedSnapshot() == oldVault, "selection-does-not-rewrite-vault")
      await cloud.enable()
      try check(
        cloud.enabled && writer.vault.payload?.sync?.targetID == SSHSyncTargetProfile.icloud.id,
        "switch-links-only-new-target")
      let backup = try manager.contentsOfDirectory(at: writerRoot, includingPropertiesForKeys: nil)
        .first { $0.lastPathComponent.contains("before-sync-target-") }
      try check(try backup.map { try Data(contentsOf: $0) == oldVault } == true, "switch-retains-old-encrypted-backup")
      let afterSwitch = try await fetch(target)
      try check(afterSwitch?.revision == originalRemote?.revision, "switch-leaves-old-webdav-untouched")
      cloud.disable()
      await cloud.selectProvider(.webdav)
      let beforeEnable = try writer.vault.encryptedSnapshot()
      await cloud.enable()
      try check(
        try !cloud.enabled && writer.vault.encryptedSnapshot() == beforeEnable,
        "existing-target-requires-join-instead-of-enable")

      await configure(cloud, endpoint: endpoint, directory: "/background/")
      let beforeBackground = try writer.vault.encryptedSnapshot()
      let pending = Task { await cloud.previewJoin(secret: password, recovery: false) }
      try await Task.sleep(for: .milliseconds(500))
      try check(cloud.busy, "background-test-has-inflight-request")
      let start = ContinuousClock.now
      cloud.setForeground(false)
      await pending.value
      try check(
        !cloud.busy && !writer.vault.unlocked && cloud.preview == nil &&
          start.duration(to: .now) < .seconds(2), "background-cancels-inflight-request")
      try check(try Data(contentsOf: writer.vault.url) == beforeBackground, "background-leaves-encrypted-vault-intact")
      cloud.setForeground(true)
      await cloud.unlock(password: password)
      try check(writer.vault.unlocked && !cloud.enabled, "foreground-does-not-enable-disabled-target")
      return checks
    }

    private static func runMatrix(root: URL, phase: String, endpoint: String) async throws -> [String] {
      let input = root.appendingPathComponent(phase + "-input.json")
      let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: input)) as? [[String: Any]] ?? []
      guard !rows.isEmpty && rows.count <= 8 else { throw SSHSyncError.invalid }
      var results: [[String: Any]] = []
      for row in rows {
        guard let id = row["id"] as? String, let rawKind = row["kind"] as? UInt32,
          let kind = SharedDAVClient.Kind(rawValue: rawKind),
          let target = row["target"] as? [String: Any],
          let base = target["endpoint"] as? String, base.hasPrefix(endpoint + "/"),
          let username = target["username"] as? String
        else { throw SSHSyncError.invalid }
        let ciphertext = (row["ciphertext"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
        let revision = Data((row["revision"] as? String ?? "").utf8)
        let reply = try await SharedDAVClient.run(
          kind: kind, target: JSONSerialization.data(withJSONObject: target), ciphertext: ciphertext,
          revision: revision, username: username, password: "test-only")
        results.append([
          "id": id, "error": reply.errorCode ?? "", "flags": reply.flags,
          "body": reply.body.base64EncodedString(), "revision": String(bytes: reply.revision, encoding: .utf8) ?? ""
        ])
      }
      try JSONSerialization.data(withJSONObject: results).write(
        to: root.appendingPathComponent(phase + "-reply.json"), options: .atomic)
      return results.compactMap { $0["id"] as? String }
    }

    static func prepareGUI(root: URL) async throws -> MobileHostStore {
      let env = ProcessInfo.processInfo.environment
      guard let endpoint = env["ION_WEBDAV_FIXTURE"], let directory = env["ION_WEBDAV_DIRECTORY"],
        ["/dav/acceptance/", "/dav/acceptance/中文 space/"].contains(directory) else {
        throw MobileError.message("Missing isolated P6 fixture")
      }
      let secret = env["ION_P6_TEST_PASSWORD"] ?? "PUBLIC-p6-start-pass"
      let checkpoint = root.appendingPathComponent("p6-gui-local.txt")
      if env["ION_P6_GUI_RESUME"] == "1" {
        let name = try String(contentsOf: checkpoint, encoding: .utf8)
        guard UUID(uuidString: name) != nil else { throw SSHSyncError.invalid }
        let local = makeStore(root: root.appendingPathComponent(name), cloudRoot: root)
        await local.cloud.unlock(password: secret)
        guard local.vault.unlocked, local.cloud.enabled else { throw MobileError.message(local.cloud.status) }
        return local
      }
      let localRoot = root.appendingPathComponent(UUID().uuidString)
      let peerRoot = root.appendingPathComponent(UUID().uuidString)
      for folder in [localRoot, peerRoot] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      }
      let local = makeStore(root: localRoot, cloudRoot: root)
      let peer = makeStore(root: peerRoot, cloudRoot: root)
      await configure(local.cloud, endpoint: endpoint, directory: directory)
      guard let target = local.cloud.savedWebDAV else { throw MobileError.message("P6 WebDAV setup: " + local.cloud.status) }
      let remote = try await fetch(target)
      if remote == nil && env["ION_P6_TEST_SEED"] == "1" {
        try local.save(MobileHost(name: "P6 baseline", hostname: "192.0.2.40", username: "fixture"))
        await local.cloud.create(password: secret)
        local.cloud.acknowledgeRecovery()
        await local.cloud.enable()
      } else {
        await local.cloud.previewJoin(secret: secret, recovery: false)
        await local.cloud.confirmJoin()
      }
      guard local.cloud.enabled, local.vault.payload?.hosts.count == 1 else {
        throw MobileError.message(local.cloud.status)
      }
      if env["ION_P6_TEST_READBACK"] == "1" { return local }
      await configure(peer.cloud, endpoint: endpoint, directory: directory)
      await peer.cloud.previewJoin(secret: secret, recovery: false)
      await peer.cloud.confirmJoin()
      guard peer.cloud.enabled, peer.vault.payload?.hosts.count == 1 else {
        throw MobileError.message(peer.cloud.status)
      }
      try local.vault.update { $0.hosts[0].connection.hostname = "192.0.2.41" }
      try peer.vault.update { $0.hosts[0].connection.hostname = "192.0.2.42" }
      await peer.cloud.synchronize()
      guard peer.vault.payload?.sync?.pending == nil else { throw MobileError.message(peer.cloud.status) }
      try Data(localRoot.lastPathComponent.utf8).write(to: checkpoint, options: .atomic)
      return local
    }

    private static func makeStore(root: URL, cloudRoot: URL) -> MobileHostStore {
      let store = MobileHostStore(url: root.appendingPathComponent("hosts.json"))
      store.cloud = MobileCloudSync(store: store, backend: MobileCloudFixtureBackend(
        url: cloudRoot.appendingPathComponent("webdav-test-cloudkit.json")))
      return store
    }

    private static func configure(_ cloud: MobileCloudSync, endpoint: String, directory: String) async {
      // A physical iPhone can return an offline path while the Local Network
      // prompt is still awaiting the operator. Allow time before failing.
      for attempt in 0..<10 {
        await cloud.configureWebDAV(
          endpoint: endpoint, directory: directory, username: "fixture", password: servicePassword)
        if cloud.provider == .webdav && cloud.savedWebDAV?.directory == directory { return }
        if attempt < 9 { try? await Task.sleep(for: .seconds(3)) }
      }
    }

    private static func fetch(_ target: MobileWebDAVTarget) async throws -> SSHSyncRemote? {
      let backend = MobileWebDAVBackend(target: target)
      return try await backend.fetch(account: backend.account())
    }
  }
  struct MobileWebDAVGUIValidationView: View {
    @State private var store: MobileHostStore?
    @State private var message = "Preparing isolated P6 vault"
    var body: some View {
      NavigationStack {
        if let store {
          MobileCloudView(store: store, cloud: store.cloud)
        } else {
          Text(message).task {
            let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            do {
              store = try await MobileWebDAVValidation.prepareGUI(root: root)
              if let name = store?.vault.payload?.hosts.first?.connection.hostname {
                try Data(name.utf8).write(to: root.appendingPathComponent("p6-gui-ready.txt"), options: .atomic)
              }
            } catch {
              message = error.localizedDescription
              try? Data(message.utf8).write(to: root.appendingPathComponent("p6-gui-error.txt"), options: .atomic)
            }
          }
        }
      }
    }
  }
#endif

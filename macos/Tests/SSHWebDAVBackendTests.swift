import Foundation
import Testing
@testable import Ghostty

@MainActor
struct SSHWebDAVBackendTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ION_P6_CANONICAL_ENDPOINT"] != nil))
    func readsPeerWriteAndSynchronizesToTheSameFixtureVault() async throws {
        let endpoint = try #require(ProcessInfo.processInfo.environment["ION_P6_CANONICAL_ENDPOINT"])
        let expected = ProcessInfo.processInfo.environment["ION_P6_CANONICAL_EXPECTED"] ?? "192.0.2.46"
        let url = try #require(URL(string: endpoint))
        #expect(url.scheme == "https" && url.port == 58723)
        guard url.scheme == "https", url.port == 58723 else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Ion-canonical-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = SSHHostRepository(
            store: SSHHostStore(homeDirectory: root, isolatedConfiguration: true),
            catalog: SSHHostCatalog(url: root.appendingPathComponent("catalog.json")))
        let registry = SSHSyncExtensionRegistry(directory: root.appendingPathComponent("sync"), namespace: "development")
        let profile = SSHSyncTargetProfile(id: UUID(), provider: SSHWebDAVBackend.provider, displayName: "Fixture")
        try registry.configure(.init(profileID: profile.id, provider: profile.provider, endpoint: endpoint,
            username: "fixture", directory: "/dav/acceptance/中文 space/", namespace: "development", authentication: "password"))
        try registry.registerBuiltInWebDAV(profile)
        let targets = SSHSyncTargetStore(url: root.appendingPathComponent("sync-target-v1.json"))
        try targets.save(profile)
        let backend = try SSHWebDAVBackend(profile: profile, registry: registry, credential: { "synthetic-password" })
        let sync = SSHVaultSyncController(repository: repository, backend: backend, targets: targets)
        defer { sync.stop() }
        await sync.previewJoin(password: "PUBLIC-p6-start-pass")
        await sync.confirmJoin()
        try #require(sync.enabled, "(sync.status)")
        try #require(repository.vault.payload?.hosts.map(\.connection.hostname) == [expected])
        try repository.vault.update { $0.hosts[0].connection.hostname = "192.0.2.47" }
        await sync.synchronize()
        #expect(repository.vault.payload?.sync?.pending == nil, "(sync.status)")
        let remote = try await backend.fetch(account: backend.account())
        #expect(remote != nil)
    }

    private func withDestination(_ run: (SSHSyncExtensionRegistry, SSHSyncTargetProfile, SSHSyncExtensionConfiguration) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-webdav-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = SSHSyncExtensionRegistry(directory: root, namespace: "development")
        let profile = SSHSyncTargetProfile(id: UUID(), provider: SSHWebDAVBackend.provider, displayName: "WebDAV")
        let configuration = SSHSyncExtensionConfiguration(profileID: profile.id, provider: profile.provider,
            endpoint: "https://fixture.invalid/dav", username: "fixture", directory: "/Backups", namespace: "development",
            authentication: "password")
        try registry.stage(configuration)
        try await run(registry, profile, configuration)
    }

    @Test func selectedBackendRequiresAnApprovedCanonicalDestination() async throws {
        try await withDestination { registry, profile, _ in
            let selected = try SSHWebDAVBackend(profile: profile, registry: registry, credential: { "fixture" })
            let draft = try SSHWebDAVBackend(profile: profile, registry: registry, reviewingDraft: true, credential: { "fixture" })
            await #expect(throws: SSHSyncFailure.self) { _ = try await selected.account() }
            let account = try await draft.account()
            #expect(try registry.webDAVRoute(profile) == nil)
            try registry.registerBuiltInWebDAV(profile)
            let route = try #require(try registry.webDAVRoute(profile))
            let fields = try #require(JSONSerialization.jsonObject(with: route.target()) as? [String: Any])
            #expect(fields["policy"] as? String == "canonical-v1")
            #expect(fields["profile_id"] as? String == profile.id.uuidString)
            #expect(try await selected.account() == account)
        }
    }

    @Test func outdatedDestinationReceiptIsRejected() async throws {
        try await withDestination { registry, profile, _ in
            try registry.registerBuiltInWebDAV(profile)
            let url = registry.directory.appendingPathComponent("webdav-route-\(profile.id.uuidString).json")
            var fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            fields["legacyBase"] = "https://fixture.invalid/old/"
            try JSONSerialization.data(withJSONObject: fields).write(to: url)
            let backend = try SSHWebDAVBackend(profile: profile, registry: registry, credential: { "fixture" })
            await #expect(throws: SSHSyncFailure.self) { _ = try await backend.account() }
        }
    }
}

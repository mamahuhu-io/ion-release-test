#if os(macOS) && DEBUG && ION_DAV_TESTING
import AppKit
import SwiftUI

/// Test-only host for the unmodified Personal SSH Vault interface.
@MainActor enum SSHWebDAVAcceptance {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 940, height: 760),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Ion P6 Isolated Vault"
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Fixture().frame(minWidth: 900, minHeight: 720))
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        app.activate(ignoringOtherApps: true)
        withExtendedLifetime(window) { app.run() }
    }

    private struct Fixture: View {
        @State private var repository: SSHHostRepository?
        @State private var message = "Preparing isolated P6 vault"
        var body: some View {
            if let repository {
                SSHVaultView(repository: repository, passwordSettingsExpanded: true,
                             done: { NSApplication.shared.terminate(nil) })
                    .environment(\.locale, L10n.locale)
                    .padding(16)
            } else {
                Text(message).task {
                    do { repository = try await prepare() } catch {
                        message = error.localizedDescription
                        FileHandle.standardError.write(Data(("P6 setup: " + message + "\n").utf8))
                    }
                }
            }
        }
    }

    private static func prepare() async throws -> SSHHostRepository {
        let environment = ProcessInfo.processInfo.environment
        guard let secret = environment["ION_P6_TEST_PASSWORD"] else { throw SSHSyncError.invalid }
        let endpoint = "https://localhost:58723"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Ion-P6-" + UUID().uuidString)
        defer { if !FileManager.default.fileExists(atPath: root.appendingPathComponent("local/vault-v1.json").path) {
            try? FileManager.default.removeItem(at: root)
        } }
        let local = try await join(root: root.appendingPathComponent("local"), endpoint: endpoint, secret: secret)
        if environment["ION_P6_RECORD_DONE"] == "1" { return local }
        let peer = try await join(root: root.appendingPathComponent("peer"), endpoint: endpoint, secret: secret)
        let baseline = local.vault.payload?.hosts.first?.connection.hostname
        let localHost = baseline == "192.0.2.43" ? "192.0.2.48" : "192.0.2.43"
        let remoteHost = baseline == "192.0.2.44" ? "192.0.2.47" : "192.0.2.44"
        try local.vault.update { $0.hosts[0].connection.hostname = localHost }
        try peer.vault.update { $0.hosts[0].connection.hostname = remoteHost }
        await peer.vaultSync.synchronize()
        guard peer.vault.payload?.sync?.pending == nil else { throw SSHSyncError.invalid }
        return local
    }

    private static func join(root: URL, endpoint: String, secret: String) async throws -> SSHHostRepository {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = SSHHostRepository(
            store: SSHHostStore(homeDirectory: root, isolatedConfiguration: true),
            catalog: SSHHostCatalog(url: root.appendingPathComponent("catalog.json")))
        let profile = SSHSyncTargetProfile(id: UUID(), provider: SSHWebDAVBackend.provider, displayName: "WebDAV")
        let registry = repository.syncExtensions
        try registry.configure(.init(profileID: profile.id, provider: profile.provider, endpoint: endpoint,
                                     username: "fixture", directory: "/dav/acceptance/", namespace: "development",
                                     authentication: "password"))
        try registry.registerBuiltInWebDAV(profile)
        let target = SSHSyncTargetStore(url: root.appendingPathComponent("sync-target-v1.json"))
        try target.save(profile)
        let backend = try SSHWebDAVBackend(profile: profile, registry: registry, credential: { "synthetic-password" })
        repository.vaultSync = SSHVaultSyncController(repository: repository, backend: backend, targets: target)
        await repository.vaultSync.previewJoin(password: secret)
        await repository.vaultSync.confirmJoin()
        guard repository.vaultSync.enabled, repository.vault.payload?.hosts.count == 1 else {
            throw SSHSyncFailure(kind: .invalid, detail: repository.vaultSync.status)
        }
        return repository
    }
}
#endif

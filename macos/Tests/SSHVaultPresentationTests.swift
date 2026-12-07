import AppKit
import SwiftUI
import Testing
@testable import Ghostty

@MainActor private final class VaultPageEvents {
    var appeared: [SSHVaultPage: Int] = [:]
    var disappeared: [SSHVaultPage: Int] = [:]
    var fields: [SSHVaultPage: Binding<String>] = [:]
}

private struct VaultPageFieldProbe: NSViewRepresentable {
    let page: SSHVaultPage
    @Binding var text: String
    let events: VaultPageEvents
    func makeNSView(context: Context) -> NSView { events.fields[page] = $text; return NSView() }
    func updateNSView(_ view: NSView, context: Context) { events.fields[page] = $text }
}

private struct StatefulVaultPageProbe: View {
    let page: SSHVaultPage
    let events: VaultPageEvents
    @State private var text = ""
    var body: some View {
        VStack {
            SecureField(page.title, text: $text)
            VaultPageFieldProbe(page: page, text: $text, events: events).frame(width: 1, height: 1)
        }
        .onAppear { events.appeared[page, default: 0] += 1 }
        .onDisappear { events.disappeared[page, default: 0] += 1 }
    }
}

private final class VaultLayoutKeys: SSHVaultKeyStore {
    private var keys: [UUID: Data] = [:]
    func read(id: UUID) throws -> Data? { keys[id] }
    func write(_ key: Data, id: UUID) throws { keys[id] = key }
    func remove(id: UUID) throws { keys.removeValue(forKey: id) }
}

@MainActor private final class VaultLayoutCloud: SSHVaultSyncBackend {
    let identifier = "icloud-v1"
    var bytes: Data?
    var revision = 0
    var writes = 0
    func account() async throws -> String { "layout-fixture" }
    func fetch(account: String) async throws -> SSHSyncRemote? {
        bytes.map { SSHSyncRemote(bytes: $0, revision: Data(String(revision).utf8)) }
    }
    func save(_ bytes: Data, replacing expected: Data?, account: String) async throws {
        guard expected == (self.bytes == nil ? nil : Data(String(revision).utf8)) else { throw SSHSyncError.remoteChanged }
        self.bytes = bytes; revision += 1; writes += 1
    }
}

@MainActor @Suite(.serialized) struct SSHVaultPresentationTests {
    private func window(_ content: AnyView) -> (NSWindow, NSHostingView<AnyView>) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 580), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content)
        window.contentView = host
        return (window, host)
    }

    private func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
        host.layoutSubtreeIfNeeded()
    }

    private func repository(_ root: URL) throws -> SSHHostRepository {
        let catalog = SSHHostCatalog(url: root.appendingPathComponent("catalog.json"))
        try catalog.load()
        return SSHHostRepository(store: SSHHostStore(homeDirectory: root), catalog: catalog,
            vault: SSHVault(url: root.appendingPathComponent("vault.json"), keys: VaultLayoutKeys()))
    }

    @Test func switchingPagesKeepsSecureInputAndChildLifecycle() async throws {
        let events = VaultPageEvents()
        func content(_ selection: SSHVaultPage) -> AnyView {
            AnyView(SSHVaultPageDeck(selection: selection) { page in StatefulVaultPageProbe(page: page, events: events) })
        }
        let (window, host) = window(content(.overview))
        defer { window.close() }
        try await settle(host)
        for page in SSHVaultPage.allCases {
            let field = try #require(events.fields[page])
            field.wrappedValue = "synthetic input for " + page.rawValue
        }
        for page in SSHVaultPage.allCases.reversed() {
            host.rootView = content(page)
            try await settle(host)
            for retained in SSHVaultPage.allCases {
                #expect(events.fields[retained]?.wrappedValue == "synthetic input for " + retained.rawValue)
                #expect(events.appeared[retained] == 1)
                #expect(events.disappeared[retained, default: 0] == 0)
            }
        }
        host.rootView = AnyView(Text("Closed"))
        try await settle(host)
        #expect(SSHVaultPage.allCases.allSatisfy { events.disappeared[$0] == 1 })
    }

    @Test func switchingPagesDoesNotCancelRealJoinPreviewOrWriteCloud() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-vault-layout-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try repository(root.appendingPathComponent("source")), cloud = VaultLayoutCloud()
        _ = try await source.migrate(password: "layout test password 42")
        let upload = SSHVaultSyncController(repository: source, backend: cloud)
        await upload.enable()
        let destination = try repository(root.appendingPathComponent("destination"))
        let sync = SSHVaultSyncController(repository: destination, backend: cloud)
        await sync.previewJoin(password: "layout test password 42")
        #expect(sync.joinPreview != nil)
        let writes = cloud.writes
        func content(_ selection: SSHVaultPage) -> AnyView {
            AnyView(SSHVaultPageDeck(selection: selection) { page in
                if page == .sync { SSHVaultSyncView(controller: sync, hasVault: false, joining: .constant(true)) } else { Text(page.title) }
            })
        }
        let (window, host) = window(content(.sync))
        defer { window.close(); sync.stop(); upload.stop() }
        try await settle(host)
        for page in SSHVaultPage.allCases {
            host.rootView = content(page)
            try await settle(host)
            #expect(sync.joinPreview != nil && sync.hasJoinInProgress)
            #expect(!destination.vault.exists && cloud.writes == writes)
        }
        host.rootView = AnyView(Text("Closed"))
        try await settle(host)
        #expect(sync.joinPreview == nil && !sync.hasJoinInProgress)
        #expect(!destination.vault.exists && cloud.writes == writes)
    }

    @Test func actualVaultPagesRetainUnlockInputAcrossTabsAndAppearances() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-vault-pages-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(root)
        _ = try await repo.migrate(password: "layout test password 42")
        let (window, host) = window(AnyView(SSHVaultView(repository: repo) {}))
        defer { window.close(); repo.vaultSync.stop() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        try await settle(host)
        let picker = try #require(descendants(host).compactMap { $0 as? NSSegmentedControl }.first)
        #expect(picker.segmentCount == SSHVaultPage.allCases.count)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            host.appearance = NSAppearance(named: appearance)
            for (index, page) in SSHVaultPage.allCases.enumerated() {
                picker.selectedSegment = index
                #expect(picker.sendAction(picker.action, to: picker.target))
                try await settle(host)
                #expect(host.bounds.size == NSSize(width: 620, height: 580))

            }
        }
        repo.vault.lock()
        picker.selectedSegment = 0
        picker.sendAction(picker.action, to: picker.target)
        try await settle(host)
        let input = try #require(descendants(host).compactMap { $0 as? NSSecureTextField }.first { $0.isEnabled })
        input.stringValue = "synthetic unlock input"
        input.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: input))
        for index in [1, 2, 3, 0] {
            picker.selectedSegment = index
            picker.sendAction(picker.action, to: picker.target)
            try await settle(host)
        }
        #expect(input.stringValue == "synthetic unlock input")
        #expect(!repo.vault.unlocked)
    }

    @Test func creationReviewSurvivesTabsAndRecoveryCannotBeSkipped() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-vault-create-ui-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(root), setup = SSHVaultSetup(repository: repo)
        let (window, host) = window(AnyView(SSHVaultView(repository: repo, setup: setup) {}))
        defer { window.close(); repo.vaultSync.stop() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        try await settle(host)
        #expect(setup.creationStep == .welcome && !repo.vault.exists)
        setup.beginCreation()
        setup.creationPassword = "synthetic setup input 42"; setup.confirmation = setup.creationPassword
        setup.reviewCreation()
        try await settle(host)
        let picker = try #require(descendants(host).compactMap { $0 as? NSSegmentedControl }.first)
        for index in [1, 2, 3, 0] {
            picker.selectedSegment = index; picker.sendAction(picker.action, to: picker.target)
            try await settle(host)
        }
        #expect(setup.creationStep == .review && setup.creationPassword == "synthetic setup input 42")
        #expect(!repo.vault.exists)
        try await setup.create()
        try await settle(host)
        #expect(setup.recoveryKey != nil && !picker.isEnabled)
        #expect(throws: Error.self) { try setup.finishCreation() }
        setup.savedRecovery = true
        try setup.finishCreation()
        try await settle(host)
        #expect(setup.creationStep == .complete && picker.isEnabled)
        #expect(repo.vault.payload?.sync == nil)
    }

    @Test func reviewedBackupAndReplacementChoiceSurviveTabsUntilExplicitRestore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-vault-restore-ui-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(root), setup = SSHVaultSetup(repository: repo)
        _ = try await repo.migrate(password: "synthetic backup password 42")
        let backup = root.appendingPathComponent("fixture-backup.json")
        try repo.vault.backup(to: backup)
        let before = try repo.vault.encryptedSnapshot()
        setup.selectBackup(backup); setup.backupPassword = "synthetic backup password 42"
        try await setup.validateBackup(); setup.confirmReplacement = true
        let digest = try #require(setup.backupPreview?.digest)
        let (window, host) = window(AnyView(SSHVaultView(repository: repo, setup: setup) {}))
        defer { window.close(); repo.vaultSync.stop() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        try await settle(host)
        let picker = try #require(descendants(host).compactMap { $0 as? NSSegmentedControl }.first)
        for index in [3, 0, 1, 2, 3] {
            picker.selectedSegment = index; picker.sendAction(picker.action, to: picker.target)
            try await settle(host)
        }
        #expect(setup.backupPreview?.digest == digest && setup.confirmReplacement)
        #expect(setup.backupPassword == "synthetic backup password 42")
        #expect(try repo.vault.encryptedSnapshot() == before)
        try await setup.restoreBackup()
        try await settle(host)
        #expect(setup.backupStep == .complete && setup.backupPassword.isEmpty)
        #expect(repo.vault.payload?.sync?.enabled != true)
    }
}

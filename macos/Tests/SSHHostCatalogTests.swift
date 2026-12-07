import Foundation
import Testing
@testable import Ghostty

@MainActor
struct SSHHostCatalogTests {
    private func fixture() throws -> (URL, SSHHostRepository) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-catalog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let catalog = SSHHostCatalog(url: root.appendingPathComponent("metadata/catalog.json")); try catalog.load()
        return (root, SSHHostRepository(store: SSHHostStore(homeDirectory: root), catalog: catalog))
    }

    @Test func stableIdentitySurvivesRenameAndOrganizationNeverChangesCredentials() async throws {
        let (root, repository) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let group = SSHHostGroup(name: "Production")
        try repository.catalog.saveGroup(group)
        let host = SSHManagedHost(alias: "dev", hostname: "192.0.2.1", user: "deploy", identityFile: "~/.ssh/id_ed25519")
        try await repository.save(host, replacing: nil, organization: nil)
        let loaded = try #require(repository.store.load().first)
        let id = try #require(repository.catalog.record(for: loaded)?.id)
        try repository.catalog.update(id) { $0.favorite = true; $0.tags = ["prod"]; $0.groupID = group.id; $0.lastConnected = Date(timeIntervalSince1970: 123) }
        let originalConfig = try Data(contentsOf: repository.store.managedConfigURL)
        try repository.catalog.assign([id], group: nil)
        #expect(try Data(contentsOf: repository.store.managedConfigURL) == originalConfig)
        var changed = host; changed.alias = "renamed"
        try await repository.save(changed, replacing: "dev", organization: nil)
        let record = try #require(repository.catalog.document.hosts.first)
        #expect(record.id == id && record.favorite && record.tags == ["prod"])
        #expect(record.lastConnected == Date(timeIntervalSince1970: 123))
        #expect(repository.store.loadManagedHosts().first?.identityFile == host.identityFile)
        try repository.catalog.load()
        #expect(repository.catalog.document.hosts.first?.id == id)
    }

    @Test func debugPlaintextConnectionsUseOnlyIsolatedConfiguration() async throws {
        let (root, repository) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let isolated = SSHHostRepository(store: SSHHostStore(homeDirectory: root, isolatedConfiguration: true), catalog: repository.catalog)
        let session = try SSHSession.create(alias: "debug-fixture")
        defer { session.removeDirectory() }
        let configured = try isolated.configure(session)
        let empty = try #require(configured.configurationFile)
        #expect(empty.deletingLastPathComponent() == session.directory)
        #expect(try FileManager.default.attributesOfItem(atPath: empty.path)[.posixPermissions] as? Int == 0o600)
        _ = try configured.interactiveInputCommand()
        let overlay = session.directory.appendingPathComponent("interactive.conf")
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-G", "-F", overlay.path, "--", session.alias]
        process.standardOutput = FileHandle.nullDevice; process.standardError = errors
        try process.run(); process.waitUntilExit()
        let message = String(bytes: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Non-UTF-8 SSH error"
        #expect(process.terminationStatus == 0, "Generated SSH overlay was rejected: \(message)")
        #expect(!message.contains("Bad owner or permissions"))
        try await isolated.save(.init(alias: "debug-fixture", hostname: "192.0.2.10", user: "fixture"), replacing: nil, organization: nil)
        #expect(try isolated.configure(session).configurationFile == isolated.store.mainConfigURL)
        let host = try #require(isolated.store.load().first)
        let record = try #require(isolated.catalog.record(for: host))
        let moved = SSHHost(alias: host.alias, source: root.appendingPathComponent("previous/ion.conf"), managed: true)
        #expect(isolated.catalog.record(for: moved)?.id == record.id)
    }

    @Test func nestedGroupsRejectCyclesAndDeleteReparentsWithoutDeletingHosts() throws {
        let (root, repository) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let parent = SSHHostGroup(name: "Client"), child = SSHHostGroup(name: "Production", parentID: parent.id)
        try repository.catalog.saveGroup(parent); try repository.catalog.saveGroup(child)
        var cyclic = parent; cyclic.parentID = child.id
        #expect(throws: (any Error).self) { try repository.catalog.saveGroup(cyclic) }
        #expect(repository.catalog.groupPath(child.id) == "Client / Production")
        try repository.catalog.deleteGroup(parent.id)
        #expect(repository.catalog.document.groups.first?.parentID == nil)
        #expect(repository.catalog.groupPath(child.id) == "Production")
    }

    @Test func externalMetadataAndLegacyPreferencesPersistIndependently() throws {
        let (root, repository) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let external = SSHHost(alias: "external", source: root.appendingPathComponent("external-config"))
        try repository.catalog.reconcile([external], favorites: ["external"], recent: ["external"])
        let record = try #require(repository.catalog.record(for: external))
        #expect(record.origin == .external && record.favorite && record.lastConnected != nil)
        try repository.catalog.setTags([record.id], tags: "Prod, database, prod, , Database")
        try repository.catalog.update(record.id) { $0.displayName = "Primary database"; $0.favorite = false }
        try repository.catalog.reconcile([external], favorites: ["external"], recent: [])
        #expect(repository.catalog.record(for: external)?.favorite == false)
        #expect(repository.catalog.record(for: external)?.tags == ["database", "Prod"])
        #expect(!FileManager.default.fileExists(atPath: external.source.path))
    }

    @Test func corruptFutureOrExternallyModifiedCatalogIsNotOverwritten() throws {
        let (root, repository) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try repository.catalog.saveGroup(.init(name: "Original"))
        let invalid = Data("{\"version\":99}".utf8)
        try invalid.write(to: repository.catalog.url)
        #expect(throws: (any Error).self) { try repository.catalog.saveGroup(.init(name: "Other")) }
        #expect(throws: (any Error).self) { try repository.catalog.load() }
        #expect(try Data(contentsOf: repository.catalog.url) == invalid)
    }

    @Test func conservativeImportNeverExecutesOrDropsComplexRulesSilently() throws {
        let simple = try SSHHostImportPreview(text: "Host web\n HostName 192.0.2.2\n User root\n Port 2222\n")
        #expect(simple.rows.count == 1 && simple.rows[0].selected && simple.rows[0].warning == nil)
        for text in ["Host web\n HostName example.com\n ProxyCommand touch /tmp/never-run\n", "Include other\nHost web\n HostName example.com\n", "Host web\n HostName example.com\nHost *\n User root\n", "Host web\n HostName example.com\nMatch exec false\n User root\n", "Host web\n HostName example.com\n User first\n User second\n", "Host web\n HostName example.com\n IdentityFile ~/.ssh/%h\n"] {
            let preview = try SSHHostImportPreview(text: text)
            #expect(preview.rows.allSatisfy { !$0.selected && $0.warning != nil })
        }
        #expect(throws: (any Error).self) { try SSHHostImportPreview(text: String(repeating: "a", count: 1048577)) }
    }

    @Test func searchHintsRespectTheDiscoveredSourceAndNeverRunCommands() throws {
        let (root, repository) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.conf"), second = root.appendingPathComponent("second.conf")
        try "Host web\n HostName 192.0.2.1\n User first\nMatch exec false\n".write(to: first, atomically: true, encoding: .utf8)
        try "Host web\n HostName 192.0.2.2\n User second\n".write(to: second, atomically: true, encoding: .utf8)
        let hints = repository.store.searchHints([SSHHost(alias: "web", source: first)])
        #expect(hints["web"] == "192.0.2.1 first")
    }

    @Test func importsAtomicallyRejectsDuplicatesAndSupportsUndo() async throws {
        let (root, repository) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await repository.save(.init(alias: "existing", hostname: "192.0.2.1", user: ""), replacing: nil, organization: nil)
        let before = try Data(contentsOf: repository.store.managedConfigURL), metadata = repository.catalog.document
        let additions = [SSHManagedHost(alias: "web", hostname: "192.0.2.2", user: "root"), SSHManagedHost(alias: "db", hostname: "192.0.2.3", user: "admin")]
        try await repository.importHosts(additions, groupID: nil)
        #expect(repository.store.loadManagedHosts().count == 3 && repository.canUndoImport)
        try repository.revertImport()
        #expect(try Data(contentsOf: repository.store.managedConfigURL) == before)
        #expect(repository.catalog.document == metadata)
        await #expect(throws: (any Error).self) { try await repository.importHosts([additions[0], additions[0]], groupID: nil) }
        #expect(try Data(contentsOf: repository.store.managedConfigURL) == before)
    }

    @Test func metadataFailureRollsBackOpenSSHAndUndoRefusesExternalEdits() async throws {
        let (root, repository) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await repository.save(.init(alias: "one", hostname: "192.0.2.1", user: ""), replacing: nil, organization: nil)
        let before = try Data(contentsOf: repository.store.managedConfigURL)
        try Data("external edit".utf8).write(to: repository.catalog.url)
        await #expect(throws: (any Error).self) { try await repository.save(.init(alias: "two", hostname: "192.0.2.2", user: ""), replacing: nil, organization: nil) }
        #expect(try Data(contentsOf: repository.store.managedConfigURL) == before)
        // Restore only this test's known metadata, then exercise guarded undo.
        try JSONEncoder().encode(repository.catalog.document).write(to: repository.catalog.url)
        try repository.catalog.load()
        try await repository.importHosts([.init(alias: "two", hostname: "192.0.2.2", user: "")], groupID: nil)
        let external = try String(contentsOf: repository.store.mainConfigURL, encoding: .utf8) + "\n# user edit\n"
        try external.write(to: repository.store.mainConfigURL, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try repository.revertImport() }
        #expect(try String(contentsOf: repository.store.mainConfigURL, encoding: .utf8) == external)
    }
}

import Foundation
import Testing
@testable import Ghostty

struct SSHHostStoreTests {
    @Test func discoversConcreteHostsAndIncludes() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ssh = root.appendingPathComponent(".ssh", isDirectory: true)
        let configs = ssh.appendingPathComponent("config.d", isDirectory: true)
        try FileManager.default.createDirectory(at: configs, withIntermediateDirectories: true)
        try """
        Host dev *.internal !blocked
          HostName dev.example.com
        Include config.d/*
        """.write(to: ssh.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try """
        Host jump production
          User deploy
        Include ../config
        """.write(to: configs.appendingPathComponent("work"), atomically: true, encoding: .utf8)

        let hosts = SSHHostStore(homeDirectory: root, isolatedConfiguration: false).load()
        #expect(hosts.map(\.alias) == ["dev", "jump", "production"])
    }

    @Test func matchesExternalDeclarationsWithoutTreatingDefaultsAsHosts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SSHHostStore(homeDirectory: root, isolatedConfiguration: false)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".ssh/config.d"), withIntermediateDirectories: true)
        try Data("Host *\n User default-user\nHost Exact\n HostName 192.0.2.201\nHost dev-* !dev-secret\n User dev\nInclude config.d/*.conf\n".utf8).write(to: store.mainConfigURL)
        let included = root.appendingPathComponent(".ssh/config.d/external.conf")
        try Data("Host included\n HostName 192.0.2.202\n".utf8).write(to: included)
        #expect(store.externalHost(matching: "exact")?.source == store.mainConfigURL)
        #expect(store.externalHost(matching: "dev-01")?.source == store.mainConfigURL)
        #expect(store.externalHost(matching: "included")?.source == included)
        #expect(store.externalHost(matching: "dev-secret") == nil)
        #expect(store.externalHost(matching: "vault-only") == nil)
        try Data("Host vault-only\n HostName 192.0.2.203\n".utf8).write(to: store.managedConfigURL)
        try Data("Host *\nInclude config.d/*\n".utf8).write(to: store.mainConfigURL)
        #expect(store.externalHost(matching: "vault-only") == nil)
    }

    @Test func debugConfigurationIsIsolatedIncludingHomesWithSpaces() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion debug " + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let production = SSHHostStore(homeDirectory: root, isolatedConfiguration: false)
        try FileManager.default.createDirectory(at: production.mainConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("Host production-only\n HostName 192.0.2.200\n".utf8)
        try original.write(to: production.mainConfigURL)
        let debug = SSHHostStore(homeDirectory: root, isolatedConfiguration: true)
        #expect(debug.load().isEmpty)
        let unknown = try await debug.resolve(SSHHost(alias: "debug-unconfigured-fixture", source: debug.mainConfigURL))
        #expect(unknown.hostname == "debug-unconfigured-fixture")
        #expect(!FileManager.default.fileExists(atPath: debug.mainConfigURL.path))
        #expect(debug.managedConfigURL != production.managedConfigURL)
        #expect(debug.mainConfigURL != production.mainConfigURL && debug.managedBackupURL != production.managedBackupURL)
        let host = SSHManagedHost(alias: "debug-only", hostname: "192.0.2.10", user: "test")
        try await debug.saveManagedHost(host, replacing: nil)
        #expect(debug.load().map(\.alias) == ["debug-only"])
        #expect(try Data(contentsOf: production.mainConfigURL) == original)
        let resolved = try await debug.resolve(SSHHost(alias: "debug-only", source: debug.managedConfigURL, managed: true))
        #expect(resolved.hostname == "192.0.2.10")
        try await debug.deleteManagedHost(alias: "debug-only")
        #expect(debug.load().isEmpty)
        #expect(try Data(contentsOf: production.mainConfigURL) == original)
        #expect(!FileManager.default.fileExists(atPath: production.managedConfigURL.path))
    }

    @Test func buildsOnlySafeDirectCommands() throws {
        let source = URL(fileURLWithPath: "/tmp/config")
        #expect(try SSHHostStore.command(for: SSHHost(alias: "prod-01", source: source)) ==
            "/usr/bin/ssh prod-01")
        #expect(throws: SSHHostStoreError.self) {
            try SSHHostStore.command(for: SSHHost(alias: "prod; touch /tmp/pwned", source: source))
        }
        #expect(try SSHHostStore.inputCommand(for: SSHHost(alias: "prod-01", source: source)) ==
            "ssh prod-01")
        #expect(throws: SSHHostStoreError.self) {
            try SSHHostStore.inputCommand(for: SSHHost(alias: "prod\nwhoami", source: source))
        }
    }

    @Test func parsesResolvedOpenSSHConfiguration() {
        let resolved = SSHHostStore.parseResolvedConfig("""
        host prod
        hostname 10.0.0.8
        user deploy
        port 2222
        proxyjump bastion
        remotecommand tmux attach -t work
        identityfile ~/.ssh/id_ed25519
        identityfile ~/.ssh/id_rsa
        """)
        #expect(resolved.hostname == "10.0.0.8")
        #expect(resolved.user == "deploy")
        #expect(resolved.port == 2222)
        #expect(resolved.proxyJump == "bastion")
        #expect(resolved.identityFiles.count == 2)
        #expect(resolved.remoteCommand == "tmux attach -t work")
        #expect(SSHHostStore.parseResolvedConfig("remotecommand none").remoteCommand == nil)
    }

    @Test func savesManagedHostAndAddsIncludeWithBackup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ssh = root.appendingPathComponent(".ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
        let config = ssh.appendingPathComponent("config")
        try "Host existing\n    HostName example.com\n".write(
            to: config,
            atomically: true,
            encoding: .utf8
        )

        let store = SSHHostStore(homeDirectory: root, isolatedConfiguration: false)
        try await store.saveManagedHost(
            SSHManagedHost(
                alias: "ion-dev",
                hostname: "192.0.2.10",
                user: "deploy",
                port: 2222,
                identityFile: "~/.ssh/id_ed25519",
                proxyJump: "bastion"
            ),
            replacing: nil
        )

        let main = try String(contentsOf: config, encoding: .utf8)
        let managed = try String(contentsOf: store.managedConfigURL, encoding: .utf8)
        #expect(main.hasPrefix("# Added by Ion SSH Host Manager\nInclude ~/.ssh/config.d/*"))
        #expect(FileManager.default.fileExists(atPath: config.appendingPathExtension("bak").path))
        #expect(managed.contains("Host ion-dev"))
        #expect(managed.contains("Port 2222"))
        #expect(store.loadManagedHosts().first?.proxyJump == "bastion")
    }

    @Test func editsOnlyManagedHostsAndKeepsBackup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SSHHostStore(homeDirectory: root, isolatedConfiguration: false)
        try await store.saveManagedHost(
            SSHManagedHost(alias: "dev", hostname: "dev.example.com", user: "alice"),
            replacing: nil
        )
        try await store.saveManagedHost(
            SSHManagedHost(alias: "dev", hostname: "new.example.com", user: "bob"),
            replacing: "dev"
        )

        #expect(store.loadManagedHosts() == [
            SSHManagedHost(alias: "dev", hostname: "new.example.com", user: "bob")
        ])
        #expect(FileManager.default.fileExists(atPath: store.managedBackupURL.path))
        #expect(!FileManager.default.fileExists(
            atPath: store.managedConfigURL.appendingPathExtension("bak").path
        ))
        await #expect(throws: SSHHostStoreError.self) {
            try await store.saveManagedHost(
                SSHManagedHost(alias: "missing", hostname: "example.com", user: ""),
                replacing: "external"
            )
        }
    }

    @Test func rejectsInjectedManagedValues() {
        #expect(throws: SSHHostStoreError.self) {
            try SSHHostStore.validate(
                SSHManagedHost(alias: "safe", hostname: "example.com\nProxyCommand bad", user: "")
            )
        }
    }

    @Test func deletesOnlyManagedHostAndKeepsBackup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SSHHostStore(homeDirectory: root, isolatedConfiguration: false)
        try await store.saveManagedHost(
            SSHManagedHost(alias: "first", hostname: "first.example.com", user: ""),
            replacing: nil
        )
        try await store.saveManagedHost(
            SSHManagedHost(alias: "second", hostname: "second.example.com", user: ""),
            replacing: nil
        )

        try await store.deleteManagedHost(alias: "first")
        #expect(store.loadManagedHosts().map(\.alias) == ["second"])
        let backup = try String(contentsOf: store.managedBackupURL, encoding: .utf8)
        #expect(backup.contains("Host first"))
        await #expect(throws: SSHHostStoreError.self) {
            try await store.deleteManagedHost(alias: "external")
        }

        try await store.deleteManagedHost(alias: "second")
        #expect(store.loadManagedHosts().isEmpty)
        #expect(FileManager.default.fileExists(atPath: store.managedConfigURL.path))
    }
}

import Darwin
import Foundation
import Testing
@testable import Ghostty

struct SSHConfigurationRegressionTests {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-config-regression-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        return root
    }

    @Test func quotedAndEscapedIncludesDiscoverHosts() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let included = root.appendingPathComponent("space name.conf")
        try "Host quoted-host\n HostName 127.0.0.42\n".write(to: included, atomically: true, encoding: .utf8)
        let config = root.appendingPathComponent(".ssh/config")
        let store = SSHHostStore(homeDirectory: root, isolatedConfiguration: false)
        for pattern in ["\"" + included.path + "\"", included.path.replacingOccurrences(of: " ", with: "\\ ")] {
            try ("Include " + pattern + "\n").write(to: config, atomically: true, encoding: .utf8)
            #expect(store.load().map(\.alias) == ["quoted-host"])
        }
        try ("Include \"" + included.path + "\"\n").write(to: config, atomically: true, encoding: .utf8)
        let resolved = try await store.resolve(SSHHost(alias: "quoted-host", source: config), configFile: config)
        #expect(resolved.hostname == "127.0.0.42")
    }

    @Test func configurationLargerThanPipeCapacityCompletes() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent(".ssh/config")
        let text = "Host probe\n HostName 127.0.0.42\n" + (0..<12000).map { " SendEnv ION_REGRESSION_\($0)\n" }.joined()
        try text.write(to: config, atomically: true, encoding: .utf8)
        let result = try await SSHHostStore().resolve(SSHHost(alias: "probe", source: config), configFile: config)
        #expect(result.hostname == "127.0.0.42")
    }

    @Test func slowConfigurationTimesOutAndCanBeCancelled() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent(".ssh/config")
        try "Match exec \"/bin/sleep 30\"\n HostName 127.0.0.42\n".write(to: config, atomically: true, encoding: .utf8)
        let host = SSHHost(alias: "probe", source: config)
        await #expect(throws: SSHHostStoreError.self) {
            _ = try await SSHHostStore().resolve(host, configFile: config, timeout: 0.2)
        }
        let task = Task { try await SSHHostStore().resolve(host, configFile: config) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}

struct ExtensionProcessRegressionTests {
    @Test(arguments: ["timeout", "cancel", "leader-exit", "success", "output-limit"])
    func cleansDescendants(reason: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-process-regression-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pidFile = root.appendingPathComponent("child.pid")
        let tail = reason == "leader-exit" || reason == "success" ? "exit 0" : reason == "output-limit" ? "/usr/bin/yes" : "wait"
        let redirection = reason == "success" ? " >/dev/null 2>&1" : ""
        let command = "/bin/sleep 30" + redirection + " & echo $! > '" + pidFile.path + "'; " + tail
        let task = Task {
            try await ExtensionProcess.run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command],
                policy: .init(inputLimit: 0, outputLimit: 1024, timeout: 1))
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: pidFile.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        if reason == "cancel" { task.cancel() }
        do {
            _ = try await task.value
            #expect(reason == "success")
        } catch is CancellationError { #expect(reason == "cancel") } catch ExtensionProcessError.timeout {
            #expect(reason != "cancel" && reason != "success" && reason != "output-limit")
        } catch ExtensionProcessError.outputLimit {
            #expect(reason == "output-limit")
        }
        for _ in 0..<100 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }
}

#if ION_MOBILE_TESTS
@MainActor
struct MobileCredentialRegressionTests {
    private final class MemorySecrets {
        var values: [String: String] = [:]
        var storage: MobileCredentialStorage {
            .init(read: { self.values[$0] }, write: { self.values[$1] = $0 }, remove: { self.values.removeValue(forKey: $0) })
        }
    }

    @Test(arguments: [false, true])
    func newlyEnteredPasswordSurvivesEndpointEdit(vault: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-mobile-regression-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let secrets = MemorySecrets()
        let store = MobileHostStore(url: root.appendingPathComponent("hosts.json"), secrets: secrets.storage)
        if vault { _ = try await store.vault.create(.init(catalog: .init(), hosts: []), password: "test-vault-password") }
        defer { store.vault.lock() }
        var host = MobileHost(hostname: "old.example", username: "alice")
        try store.saveConnection(host, password: "old-secret", key: nil, importedKey: false)
        let oldAccount = host.credentialAccount
        host.hostname = "new.example"
        try store.saveConnection(host, password: "new-secret", key: nil, importedKey: false, passwordIsExplicit: true)
        #expect(try store.password(for: host) == "new-secret")
        #expect(secrets.values[host.credentialAccount + ".password"] == "new-secret")
        #expect(secrets.values[oldAccount + ".password"] == nil)
        // No newly supplied password must not inherit the previous endpoint's secret.
        host.port = 2222
        try store.saveConnection(host, password: "new-secret", key: nil, importedKey: false)
        #expect(try store.password(for: host) == nil)
    }

    @Test func implicitBridgeEditDoesNotCarryPasswordToNewDestination() throws {
        var payload = SSHVaultPayload(catalog: .init(), hosts: [])
        var host = MobileHost(hostname: "old.example", username: "alice")
        try MobileVaultBridge.save(host, password: "old-secret", into: &payload)
        host.hostname = "new.example"
        try MobileVaultBridge.save(host, password: "old-secret", into: &payload)
        #expect(payload.hosts.first?.password == nil)
    }
}
#endif

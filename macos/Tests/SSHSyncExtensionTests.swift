import Darwin
import Foundation
import Security
import Testing
@testable import Ghostty

@MainActor
private enum SyncFixtureProgram {
    static var cached: URL?
    static func executable() throws -> URL {
        if let cached { return cached }
        if let path = ProcessInfo.processInfo.environment["ION_SYNC_FIXTURE_EXECUTABLE"] {
            let executable = URL(fileURLWithPath: path)
            guard FileManager.default.isExecutableFile(atPath: path) else { throw SSHSyncExtensionError.unavailable }
            cached = executable
            return executable
        }
        let project = ProcessInfo.processInfo.environment["ION_PROJECT_ROOT"].map { URL(fileURLWithPath: $0) } ??
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ion-sync-fixture-build-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let executable = directory.appendingPathComponent("fixture")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["swiftc", "-swift-version", "5", project.appendingPathComponent("extensions/sync-protocol/examples/LocalFixture.swift").path, "-o", executable.path]
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SSHSyncExtensionError.failed }
        cached = executable
        return executable
    }
}

@MainActor
private struct SyncExtensionFixture {
    let root: URL
    let registry: SSHSyncExtensionRegistry
    let profile: SSHSyncTargetProfile
    let configuration: SSHSyncExtensionConfiguration
    let source: URL
    init() async throws {
        root = URL(fileURLWithPath: "/tmp/ion-sync-example-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        source = root.appendingPathComponent("selected-extension")
        try FileManager.default.copyItem(at: SyncFixtureProgram.executable(), to: source)
        registry = SSHSyncExtensionRegistry(directory: root.appendingPathComponent("registration"), namespace: "development")
        profile = .init(id: UUID(), provider: "example.local-sync", displayName: "Fixture")
        configuration = .init(profileID: profile.id, provider: profile.provider, endpoint: "https://fixture.invalid",
                              username: "", directory: root.path, namespace: "development", authentication: "none")
        await registry.select(source.path)
        _ = try #require(registry.candidate)
        #expect(registry.installations.isEmpty)
        await registry.trustAndInstall()
        _ = try #require(registry.installations.first, "\(registry.status)")
        try registry.configure(configuration)
    }
    func backend(timeout: TimeInterval = 10) throws -> SSHSyncExtensionBackend {
        try SSHSyncExtensionBackend(profile: profile, registry: registry, timeout: timeout)
    }
    func mode(_ value: String) throws { try Data(value.utf8).write(to: root.appendingPathComponent("mode"), options: .atomic) }
    func remove() { try? FileManager.default.removeItem(at: root) }
    func waitForStart() async throws {
        for _ in 0..<3000 {
            if let text = try? String(contentsOf: root.appendingPathComponent("started"), encoding: .utf8), Int32(text) != nil { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw SSHSyncExtensionError.timeout
    }
}

private final class ExtensionFixtureKeys: SSHVaultKeyStore {
    func read(id: UUID) throws -> Data? { nil }
    func write(_ key: Data, id: UUID) throws { }
    func remove(id: UUID) throws { }
}

@MainActor
struct SSHSyncExtensionTests {
    private func info() throws -> Data {
        try Data(contentsOf: project().appendingPathComponent("extensions/sync-protocol/fixtures/info.json"))
    }
    private func project() -> URL {
        ProcessInfo.processInfo.environment["ION_PROJECT_ROOT"].map { URL(fileURLWithPath: $0) } ??
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private func response(id: UUID, result: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["protocol": "ion-vault-sync", "version": 1, "id": id.uuidString, "status": "ok", "result": result], options: .sortedKeys)
    }

    @Test func remoteCompatibilityFailureDoesNotClaimTheExtensionIsMissing() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let backend = try fixture.backend()
        let failure = backend.failure(SSHSyncFailure(kind: .unsupported))
        #expect(failure.kind == .unsupported)
        #expect(failure.message(service: "Fixture").contains(L10n.tr("The sync extension could not verify this WebDAV service's directory responses, strong ETags or conditional writes. Check the server address and service compatibility. Local data was preserved.")))
        #expect(failure.detail != SSHSyncExtensionError.unavailable.localizedDescription)
        #expect(backend.failure(SSHSyncExtensionError.unavailable).detail == SSHSyncExtensionError.unavailable.localizedDescription)
        let expectedDetails = [
            "unsafe_create": L10n.tr("This WebDAV service did not enforce create-only writes. Sync is blocked to prevent overwriting an existing vault. Choose a service with reliable conditional creation. Local data was preserved."),
            "unsafe_replace": L10n.tr("This WebDAV service did not enforce version-checked writes. Sync is blocked to prevent overwriting newer changes. Local data was preserved."),
            "unsafe_conditions": L10n.tr("This WebDAV service changed data during a rejected conditional write. Sync is blocked because concurrent changes cannot be protected. Local data was preserved.")
        ]
        for code in ["unsafe_create", "unsafe_replace", "unsafe_conditions"] {
            let id = UUID()
            let data = try JSONSerialization.data(withJSONObject: ["protocol": "ion-vault-sync", "version": 1,
                "id": id.uuidString, "status": "error", "error": ["code": code, "retry_after": NSNull()]])
            do {
                _ = try SSHSyncExtensionProtocol.response(data, id: id, operation: .probe)
                Issue.record("Expected unsafe service rejection")
            } catch let failure as SSHSyncFailure {
                #expect(failure.kind == .unsupported)
                #expect(backend.failure(failure).detail == failure.detail)
                #expect(failure.detail == expectedDetails[code])
                #expect(failure.detail != SSHSyncExtensionError.unavailable.localizedDescription)
            }
        }
    }

    @Test func protocolRejectsMalformedVersionsDuplicatesAndUnsafeCapabilities() throws {
        let valid = try #require(String(data: info(), encoding: .utf8))
        #expect(try SSHSyncExtensionProtocol.info(Data(valid.utf8)).provider == "example.local-sync")
        for text in [valid.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"),
                     valid.replacingOccurrences(of: "\"version\":1", with: "\"version\":true"),
                     valid.replacingOccurrences(of: "\"version\":1", with: "\"version\":1.0"),
                     valid.replacingOccurrences(of: "\"version\":1", with: "\"version\":1,\"version\":1"),
                     valid.replacingOccurrences(of: "\"conditional_replace\":true", with: "\"conditional_replace\":false"),
                     valid + "{}", "{\"x\":\"\\ud800\"}"] {
            #expect(throws: (any Error).self) { _ = try SSHSyncExtensionProtocol.info(Data(text.utf8)) }
        }
        #expect(throws: (any Error).self) { _ = try SSHSyncExtensionProtocol.info(Data([0xff])) }
    }

    @Test func wireKeepsCredentialsInInputAndEnforcesConditionalWrites() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let target = SSHSyncExtensionConfiguration(profileID: fixture.profile.id, provider: fixture.profile.provider,
            endpoint: "https://fixture.invalid", username: "user", directory: fixture.root.path, namespace: "development", authentication: "password")
        let data = try SSHSyncExtensionProtocol.request(id: UUID(), operation: .save, target: target, password: "password-sentinel", bytes: Data("ciphertext".utf8))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((root["credentials"] as? [String: String])?["password"] == "password-sentinel")
        #expect((root["condition"] as? [String: Any])?["mode"] as? String == "create")
        #expect(throws: (any Error).self) {
            _ = try SSHSyncExtensionProtocol.request(id: UUID(), operation: .save, target: target, password: nil, bytes: Data([1]))
        }
        #expect(throws: (any Error).self) {
            _ = try SSHSyncExtensionProtocol.request(id: UUID(), operation: .fetch, target: fixture.configuration, password: nil, bytes: Data([1]))
        }
        let id = UUID(), valid = try response(id: id, result: ["exists": false, "data": NSNull(), "revision": NSNull()])
        #expect(throws: (any Error).self) { _ = try SSHSyncExtensionProtocol.response(valid, id: UUID(), operation: .fetch) }
        #expect(throws: (any Error).self) {
            _ = try SSHSyncExtensionProtocol.response(response(id: id, result: ["exists": true, "data": "YQ==", "revision": ""]), id: id, operation: .fetch)
        }
    }

    @Test func localExampleRoundTripsCiphertextWithRealCompareAndSave() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let backend = try fixture.backend(), account = try await backend.account()
        #expect(try await backend.fetch(account: account) == nil)
        try await backend.probe()
        let bytes = Data("opaque ciphertext fixture".utf8)
        try await backend.save(bytes, replacing: nil, account: account)
        let remote = try #require(try await backend.fetch(account: account))
        #expect(remote.bytes == bytes && !remote.revision.isEmpty)
        await #expect(throws: SSHSyncFailure.self) { try await backend.save(Data([2]), replacing: nil, account: account) }
        await #expect(throws: SSHSyncFailure.self) { try await backend.save(Data([2]), replacing: Data([3]), account: account) }
        try await backend.save(Data([4]), replacing: remote.revision, account: account)
        #expect(try await backend.fetch(account: account)?.bytes == Data([4]))
    }

    @Test func persistedTrustRestoresWithoutRunningAndChangesRequireVerification() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let restored = SSHSyncExtensionRegistry(directory: fixture.registry.directory, namespace: "development")
        #expect(restored.installations.count == 1)
        let backend = try SSHSyncExtensionBackend(profile: fixture.profile, registry: restored)
        _ = try await backend.account()
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("started").path))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.source.path)
        let handle = try FileHandle(forWritingTo: fixture.source); defer { try? handle.close() }
        try handle.seekToEnd(); try handle.write(contentsOf: Data([0]))
        await #expect(throws: (any Error).self) { _ = try await backend.account() }
    }

    @Test func concurrentCreationHasExactlyOneWinner() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let backend = try fixture.backend(), account = try await backend.account()
        func attempt(_ byte: UInt8) async -> Bool {
            do {
                try await backend.save(Data([byte]), replacing: nil, account: account)
                return true
            } catch let failure as SSHSyncFailure {
                #expect(failure.kind == .remoteChanged)
                return false
            } catch {
                Issue.record("Unexpected competing creation failure: \(error)")
                return false
            }
        }
        let first = Task { await attempt(1) }, second = Task { await attempt(2) }
        let results = await (first.value, second.value)
        #expect(results.0 != results.1)
        #expect(try await backend.fetch(account: account)?.bytes == Data([results.0 ? 1 : 2]))
    }

    @Test func removalAndNamespaceMismatchKeepDataButBlockExecution() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let backend = try fixture.backend()
        let account = try await backend.account()
        try await backend.save(Data([7]), replacing: nil, account: account)
        let production = SSHSyncExtensionRegistry(directory: fixture.registry.directory, namespace: "production")
        #expect(throws: (any Error).self) { _ = try SSHSyncExtensionBackend(profile: fixture.profile, registry: production) }
        try fixture.registry.remove(fixture.profile.provider)
        await #expect(throws: (any Error).self) { _ = try await backend.fetch(account: account) }
        #expect(try Data(contentsOf: fixture.root.appendingPathComponent("vault-development.enc")) == Data([7]))
    }

    @Test func cancellationTerminatesTheChildAndDoesNotReturnAResult() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let backend = try fixture.backend(), account = try await backend.account()
        try fixture.mode("hang")
        let task = Task { try await backend.fetch(account: account) }
        try await fixture.waitForStart()
        let start = Date(); task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(Date().timeIntervalSince(start) < 3)
        let pid = try #require(Int32(String(contentsOf: fixture.root.appendingPathComponent("started"), encoding: .utf8)))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func targetChangedDuringRequestDiscardsTheResponse() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let backend = try fixture.backend(), account = try await backend.account()
        try fixture.mode("delay")
        let task = Task { try await backend.fetch(account: account) }
        try await fixture.waitForStart()
        let changed = SSHSyncExtensionConfiguration(profileID: fixture.profile.id, provider: fixture.profile.provider,
            endpoint: "https://other.invalid", username: "", directory: fixture.root.path, namespace: "development", authentication: "none")
        try fixture.registry.configure(changed)
        await #expect(throws: (any Error).self) { _ = try await task.value }
    }

    @Test func invalidResponsesDoNotChangeTheLocalVault() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let catalog = SSHHostCatalog(url: fixture.root.appendingPathComponent("catalog.json")); try catalog.load()
        let repo = SSHHostRepository(store: SSHHostStore(homeDirectory: fixture.root), catalog: catalog,
            vault: SSHVault(url: fixture.root.appendingPathComponent("vault-local.json"), keys: ExtensionFixtureKeys()))
        try await repo.save(.init(alias: "fixture", hostname: "192.0.2.1", user: "fixture-user"), replacing: nil, organization: nil)
        _ = try await repo.migrate(password: "controlled extension password")
        let targets = SSHSyncTargetStore(url: fixture.root.appendingPathComponent("selection.json")); try targets.save(fixture.profile)
        let sync = SSHVaultSyncController(repository: repo, backend: try fixture.backend(), targets: targets)
        await sync.enable(); _ = try #require(sync.lastSuccess)
        let before = try repo.vault.encryptedSnapshot()
        for mode in ["wrong-id", "malformed", "empty", "nonzero"] {
            try fixture.mode(mode); await sync.synchronize()
            #expect(try repo.vault.encryptedSnapshot() == before)
            #expect(sync.lastFailure != nil)
        }
    }

    @Test func committedWriteWithMissingResponseRetainsPendingAndReconciles() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let catalog = SSHHostCatalog(url: fixture.root.appendingPathComponent("catalog.json")); try catalog.load()
        let repo = SSHHostRepository(store: SSHHostStore(homeDirectory: fixture.root), catalog: catalog,
            vault: SSHVault(url: fixture.root.appendingPathComponent("vault-local.json"), keys: ExtensionFixtureKeys()))
        try await repo.save(.init(alias: "fixture", hostname: "192.0.2.1", user: "fixture-user"), replacing: nil, organization: nil)
        _ = try await repo.migrate(password: "controlled extension password")
        let targets = SSHSyncTargetStore(url: fixture.root.appendingPathComponent("sync-target-v1.json")); try targets.save(fixture.profile)
        repo.syncExtensions = fixture.registry
        let sync = repo.vaultSync // Exercise the production repository/factory path.
        await sync.enable(); _ = try #require(sync.lastSuccess)
        try repo.vault.update { $0.hosts[0].connection.hostname = "192.0.2.2" }
        try fixture.mode("drop-after-save"); await sync.synchronize()
        #expect(repo.vault.payload?.sync?.pending != nil)
        let remote = try Data(contentsOf: fixture.root.appendingPathComponent("vault-development.enc"))
        try fixture.mode("normal"); await sync.synchronize()
        #expect(repo.vault.payload?.sync?.pending == nil && sync.lastFailure == nil)
        #expect(try Data(contentsOf: fixture.root.appendingPathComponent("vault-development.enc")) == remote)
        #expect(repo.managedHost(alias: "fixture")?.hostname == "192.0.2.2")
    }

    @Test func processLimitsTimeoutAndMinimalEnvironment() async throws {
        let output = try await SSHSyncExtensionProcess.run(executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf '%s' \"${SSH_AUTH_SOCK-unset}:${ION_PROJECT_ROOT-unset}\""], limit: 128, timeout: 1)
        #expect(String(data: output, encoding: .utf8) == "unset:unset")
        for command in ["exec /bin/sleep 60", "exec /usr/bin/yes", "exec /usr/bin/yes >&2", "exit 7"] {
            let start = Date()
            await #expect(throws: (any Error).self) {
                _ = try await SSHSyncExtensionProcess.run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command],
                    limit: 128, timeout: 0.1, terminationGrace: 0.1)
            }
            #expect(Date().timeIntervalSince(start) < 2)
        }
    }

    @Test func ignoredTerminationIsKilledAfterTheGracePeriod() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let backend = try fixture.backend(timeout: 0.15), account = try await backend.account()
        try fixture.mode("ignore-term")
        let start = Date()
        await #expect(throws: SSHSyncExtensionError.self) { _ = try await backend.fetch(account: account) }
        #expect(Date().timeIntervalSince(start) < 4)
        let pid = try #require(Int32(String(contentsOf: fixture.root.appendingPathComponent("started"), encoding: .utf8)))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func explicitDevelopmentAndProductionTargetsNeverShareAnObject() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let development = try fixture.backend(), developmentAccount = try await development.account()
        try await development.save(Data([1]), replacing: nil, account: developmentAccount)
        let registry = SSHSyncExtensionRegistry(directory: fixture.registry.directory, namespace: "production")
        let profile = SSHSyncTargetProfile(id: UUID(), provider: fixture.profile.provider, displayName: "Production fixture")
        try registry.configure(.init(profileID: profile.id, provider: profile.provider, endpoint: "https://fixture.invalid",
                                     username: "", directory: fixture.root.path, namespace: "production", authentication: "none"))
        let production = try SSHSyncExtensionBackend(profile: profile, registry: registry), account = try await production.account()
        #expect(try await production.fetch(account: account) == nil)
        try await production.save(Data([2]), replacing: nil, account: account)
        #expect(try await development.fetch(account: developmentAccount)?.bytes == Data([1]))
        #expect(try await production.fetch(account: account)?.bytes == Data([2]))
    }

    @Test func responseFixturesAndInvalidFieldsAreCheckedAgainstTheirOperation() throws {
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        for (name, operation) in [("fetch-empty", SSHSyncExtensionProtocol.Operation.fetch), ("fetch-present", .fetch), ("probe-ok", .probe), ("save-ok", .save)] {
            let data = try Data(contentsOf: project().appendingPathComponent("extensions/sync-protocol/fixtures/\(name).json"))
            _ = try SSHSyncExtensionProtocol.response(data, id: id, operation: operation)
        }
        let conflict = try Data(contentsOf: project().appendingPathComponent("extensions/sync-protocol/fixtures/error-conflict.json"))
        #expect(throws: SSHSyncFailure.self) { _ = try SSHSyncExtensionProtocol.response(conflict, id: id, operation: .save) }
        let valid = try #require(String(data: response(id: id, result: ["revision": "djE="]), encoding: .utf8))
        for text in [valid.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"),
                     valid.replacingOccurrences(of: "\"version\":1", with: "\"version\":18446744073709551617"),
                     valid.replacingOccurrences(of: "\"version\":1", with: "\"version\":1,\"extra\":true"),
                     valid.replacingOccurrences(of: "djE=", with: "not base64"), valid + "{}"] {
            #expect(throws: (any Error).self) { _ = try SSHSyncExtensionProtocol.response(Data(text.utf8), id: id, operation: .save) }
        }
    }

    @Test func selectionRejectsScriptsWithoutExecutingAndUnknownProgramsStayUntrusted() async throws {
        let root = URL(fileURLWithPath: "/tmp/ion-sync-example-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("untrusted.sh"), marker = root.appendingPathComponent("executed")
        try Data("#!/bin/sh\ntouch '\(marker.path)'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let registry = SSHSyncExtensionRegistry(directory: root.appendingPathComponent("registration"))
        await registry.select(script.path)
        #expect(registry.candidate == nil && !FileManager.default.fileExists(atPath: marker.path))
        let profile = SSHSyncTargetProfile(id: UUID(), provider: "missing", displayName: "Missing")
        #expect(throws: (any Error).self) { _ = try SSHSyncExtensionBackend(profile: profile, registry: registry) }
    }
}

private final class SyncCredentialFixture {
    var items: [String: Data] = [:]
    var queries: [[String: Any]] = []
    var denied = false

    func store(service: String = "ion.test.sync-credentials") -> SSHSyncExtensionCredentials {
        SSHSyncExtensionCredentials(service: service, copy: { [self] query, result in
            let query = (query as NSDictionary as? [String: Any]) ?? [:]
            queries.append(query)
            if denied { return errSecInteractionNotAllowed }
            guard let data = items[key(query)] else { return errSecItemNotFound }
            result?.pointee = data as CFData
            return errSecSuccess
        }, add: { [self] query, _ in
            let query = (query as NSDictionary as? [String: Any]) ?? [:]
            queries.append(query)
            if denied { return errSecAuthFailed }
            guard items[key(query)] == nil else { return errSecDuplicateItem }
            items[key(query)] = query[kSecValueData as String] as? Data
            return errSecSuccess
        }, update: { [self] query, values in
            let query = (query as NSDictionary as? [String: Any]) ?? [:]
            queries.append(query)
            if denied { return errSecAuthFailed }
            items[key(query)] = (values as NSDictionary)[kSecValueData as String] as? Data
            return errSecSuccess
        }, delete: { [self] query in
            let query = (query as NSDictionary as? [String: Any]) ?? [:]
            queries.append(query)
            if denied { return errSecAuthFailed }
            return items.removeValue(forKey: key(query)) == nil ? errSecItemNotFound : errSecSuccess
        })
    }
    private func key(_ query: [String: Any]) -> String {
        (query[kSecAttrService as String] as? String ?? "") + ":" + (query[kSecAttrAccount as String] as? String ?? "")
    }
}

@MainActor
struct SSHSyncExtensionCredentialTests {
    private func target(endpoint: String = "https://fixture.invalid", namespace: String = "development",
                        id: UUID = UUID(uuidString: "B8CE23B4-A8BB-4EE1-9CA7-435507B3549B")!) -> SSHSyncExtensionConfiguration {
        .init(profileID: id, provider: SSHWebDAVBackend.provider, endpoint: endpoint,
              username: "fixture", directory: "/", namespace: namespace, authentication: "password")
    }

    @Test func credentialsWorkBeforeAVaultExistsAndRotateInPlace() throws {
        let fixture = SyncCredentialFixture(), store = fixture.store(), target = target()
        #expect(try store.read(target) == nil)
        try store.write("synthetic-secret", target: target)
        #expect(try store.read(target) == "synthetic-secret")
        try store.write("replacement", target: target)
        #expect(try store.read(target) == "replacement")
        #expect(fixture.items.count == 1)
        try store.remove(target)
        try store.remove(target)
        #expect(try store.read(target) == nil)
    }

    @Test func credentialsAreBoundToDestinationProfileNamespaceAndApp() throws {
        let fixture = SyncCredentialFixture(), store = fixture.store()
        try store.write("synthetic-secret", target: target())
        #expect(try store.read(target(endpoint: "https://other.invalid")) == nil)
        #expect(try store.read(target(namespace: "production")) == nil)
        #expect(try store.read(target(id: UUID())) == nil)
        #expect(try fixture.store(service: "ion.other.sync-credentials").read(target()) == nil)
        #expect(try store.read(target()) == "synthetic-secret")
        for query in fixture.queries {
            #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
            #expect(query[kSecUseDataProtectionKeychain as String] as? Bool == true)
            #expect(!(query[kSecAttrAccount as String] as? String ?? "").contains("fixture"))
        }
        let added = try #require(fixture.queries.first { $0[kSecValueData as String] != nil })
        #expect(added[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        let read = try #require(fixture.queries.first { $0[kSecReturnData as String] != nil })
        #expect(read[kSecUseAuthenticationUI as String] as? String == kSecUseAuthenticationUIFail as String)
        #expect(!String(data: try SSHSyncCodec.encode(target()), encoding: .utf8)!.contains("synthetic-secret"))
    }

    @Test func keychainFailuresNeverExposeSecretsAndInvalidSecretsAreRejected() throws {
        let fixture = SyncCredentialFixture(), store = fixture.store()
        for password in ["", "has\0null", String(repeating: "x", count: 4097)] {
            #expect(throws: (any Error).self) { try store.write(password, target: target()) }
        }
        #expect(fixture.queries.isEmpty)
        try store.write("synthetic-secret", target: target())
        fixture.denied = true
        do { _ = try store.read(target()); Issue.record("Expected unavailable credentials") } catch let failure as SSHSyncFailure {
            #expect(failure.kind == .authentication)
            #expect(!failure.localizedDescription.contains("synthetic-secret"))
        }
        #expect(throws: (any Error).self) { try store.write("replacement", target: target()) }
        #expect(throws: (any Error).self) { try store.remove(target()) }
        fixture.denied = false
        #expect(try store.read(target()) == "synthetic-secret")
    }

}

private final class SetupMemoryCredentials: SSHSyncCredentialStore {
    var values: [UUID: String] = [:]
    var failWrites = false
    var afterWrite: (() throws -> Void)?
    func read(_ target: SSHSyncExtensionConfiguration) throws -> String? { values[target.profileID] }
    func write(_ password: String, target: SSHSyncExtensionConfiguration) throws {
        if failWrites { throw SSHSyncFailure(kind: .authentication) }
        values[target.profileID] = password
        try afterWrite?()
    }
    func remove(_ target: SSHSyncExtensionConfiguration) throws { values.removeValue(forKey: target.profileID) }
}

@MainActor
private final class SetupEmptyCloud: SSHVaultSyncBackend {
    let identifier: String
    init(identifier: String = "icloud-v1") { self.identifier = identifier }
    func account() async throws -> String { "controlled-account" }
    func fetch(account: String) async throws -> SSHSyncRemote? { nil }
    func save(_ bytes: Data, replacing revision: Data?, account: String) async throws { throw SSHSyncError.unavailable }
}

@MainActor
struct SSHSyncTargetSetupTests {
    private func repository(_ fixture: SyncExtensionFixture) throws -> SSHHostRepository {
        let root = fixture.root.appendingPathComponent("repository")
        let catalog = SSHHostCatalog(url: root.appendingPathComponent("catalog.json")); try catalog.load()
        return SSHHostRepository(store: SSHHostStore(homeDirectory: root), catalog: catalog,
            vault: SSHVault(url: root.appendingPathComponent("vault.json"), keys: ExtensionFixtureKeys()))
    }
    private func controller(_ repo: SSHHostRepository, fixture: SyncExtensionFixture, credentials: SetupMemoryCredentials) -> SSHVaultSyncController {
        SSHVaultSyncController(repository: repo, backend: SetupEmptyCloud(), factory: SSHSyncBackendFactory(makeExtension: { profile in
            let target = try fixture.registry.configuration(profile)
            return try SSHSyncExtensionBackend(profile: profile, registry: fixture.registry, password: { try credentials.read(target) })
        }))
    }
    private func fill(_ model: SSHSyncTargetSetup, fixture: SyncExtensionFixture) {
        model.provider = fixture.profile.provider; model.endpoint = "https://fixture.invalid/"
        model.username = "fixture"; model.directory = fixture.root.path; model.password = "synthetic-service-password"
    }

    @Test func explicitWebDAVSetupReplacesAnUnapprovedProfileWithAFreshOne() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let repo = try repository(fixture), credentials = SetupMemoryCredentials()
        let profile = SSHSyncTargetProfile(id: UUID(), provider: SSHWebDAVBackend.provider, displayName: "WebDAV")
        let old = SSHSyncExtensionConfiguration(profileID: profile.id, provider: profile.provider,
            endpoint: "https://fixture.invalid/", username: "fixture", directory: "/", namespace: "development",
            authentication: "password")
        try fixture.registry.configure(old)
        let store = SSHSyncTargetStore(url: repo.vault.url.deletingLastPathComponent().appendingPathComponent("sync-target-v1.json"))
        try store.save(profile)
        let sync = SSHVaultSyncController(repository: repo, targets: store,
            factory: SSHSyncBackendFactory(makeExtension: { SetupEmptyCloud(identifier: $0.provider) }))
        let model = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials,
            makeBackend: { profile, _ in SetupEmptyCloud(identifier: profile.provider) })
        model.open()
        model.password = "test-only"
        await model.test()
        let reviewed = try #require(model.review?.profile)
        #expect(reviewed.id != profile.id)
        #expect(try fixture.registry.webDAVRoute(reviewed) == nil)
        await model.confirm()
        #expect(model.finished && sync.target == reviewed)
        #expect(try fixture.registry.webDAVRoute(reviewed) != nil)
        #expect(try fixture.registry.configuration(profile) == old)
    }

    @Test func configurationTestDoesNotSavePasswordOrSelectAndConfirmationSurvivesReload() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let repo = try repository(fixture), credentials = SetupMemoryCredentials()
        let sync = controller(repo, fixture: fixture, credentials: credentials)
        let model = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        model.open()
        #expect(model.canTest) // Built-in iCloud also has a usable Test Connection button.
        fill(model, fixture: fixture)
        await model.test()
        #expect(model.review?.remoteExists == false && model.error == nil, "\(model.error ?? "No review")")
        #expect(credentials.values.isEmpty && sync.target == .icloud && !repo.vault.exists)
        await model.confirm()
        #expect(model.finished && model.password.isEmpty && !sync.enabled && sync.target.provider == fixture.profile.provider)
        let configuration = try fixture.registry.configuration(sync.target)
        #expect(try credentials.read(configuration) == "synthetic-service-password")
        #expect(!String(data: try SSHSyncCodec.encode(configuration), encoding: .utf8)!.contains("synthetic-service-password"))
        let restored = SSHVaultSyncController(repository: repo, factory: SSHSyncBackendFactory(makeExtension: { profile in
            let target = try fixture.registry.configuration(profile)
            return try SSHSyncExtensionBackend(profile: profile, registry: fixture.registry, password: { try credentials.read(target) })
        }))
        let reopened = SSHSyncTargetSetup(controller: restored, registry: fixture.registry, credentials: credentials)
        reopened.open()
        #expect(reopened.password.isEmpty && reopened.endpoint == configuration.endpoint && reopened.username == "fixture")
        await reopened.test()
        #expect(reopened.review != nil && reopened.review?.relinks == false)
        reopened.cancel()
    }

    @Test func cancelledOrInvalidDraftKeepsSelectedTargetAndCredentials() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let repo = try repository(fixture), credentials = SetupMemoryCredentials()
        let sync = controller(repo, fixture: fixture, credentials: credentials)
        let model = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        model.open(); fill(model, fixture: fixture)
        model.endpoint = "http://fixture.invalid"
        await model.test()
        #expect(model.review == nil && model.error != nil && credentials.values.isEmpty && sync.target == .icloud)
        model.endpoint = "https://fixture.invalid/"
        await model.test()
        let profile = try #require(model.review?.profile)
        #expect((try? fixture.registry.configuration(profile)) != nil)
        model.directory += "/changed"
        #expect(model.review == nil && (try? fixture.registry.configuration(profile)) == nil)
        model.cancel()
        #expect(!sync.configuringTarget && model.password.isEmpty && sync.target == .icloud && credentials.values.isEmpty)
    }

    @Test func credentialFailureLeavesOldSelectionAndCanBeRetriedWithoutLosingInput() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let repo = try repository(fixture), credentials = SetupMemoryCredentials()
        let sync = controller(repo, fixture: fixture, credentials: credentials)
        let model = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        model.open(); fill(model, fixture: fixture); await model.test()
        credentials.failWrites = true
        await model.confirm()
        #expect(!model.finished && model.error != nil && sync.target == .icloud && credentials.values.isEmpty)
        #expect(model.password == "synthetic-service-password" && model.review != nil)
        credentials.failWrites = false
        await model.confirm()
        #expect(model.finished && !sync.configuringTarget)
    }

    @Test func cancellationStopsAnInFlightExtensionAndDiscardsOnlyItsDraft() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let repo = try repository(fixture), credentials = SetupMemoryCredentials()
        let sync = controller(repo, fixture: fixture, credentials: credentials)
        let model = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        model.open(); fill(model, fixture: fixture)
        try fixture.mode("hang")
        let task = Task { await model.test() }
        try await fixture.waitForStart()
        model.cancel()
        await task.value
        #expect(!model.busy && !sync.busy && !sync.configuringTarget && model.review == nil)
        #expect(sync.target == .icloud && !repo.vault.exists && credentials.values.isEmpty)
        #expect(try fixture.registry.configuration(fixture.profile) == fixture.configuration)
    }

    @Test func passwordRotationAndSameProviderRetargetPreserveTheRightHistory() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let repo = try repository(fixture), credentials = SetupMemoryCredentials()
        try await repo.save(.init(alias: "fixture-host", hostname: "192.0.2.1", user: "fixture"), replacing: nil, organization: nil)
        _ = try await repo.migrate(password: "controlled vault password")
        let sync = controller(repo, fixture: fixture, credentials: credentials)
        let initial = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        initial.open(); fill(initial, fixture: fixture); await initial.test(); await initial.confirm()
        await sync.enable()
        #expect(sync.enabled && sync.lastSuccess != nil)
        sync.start()
        let before = try repo.vault.encryptedSnapshot(), selected = sync.target
        let rotation = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        rotation.open(); rotation.password = "rotated-service-password"
        await rotation.test()
        #expect(rotation.review?.relinks == false && rotation.review?.remoteExists == true)
        await rotation.confirm()
        #expect(rotation.finished && rotation.backup == nil && sync.enabled && sync.target == selected)
        #expect(try repo.vault.encryptedSnapshot() == before)
        #expect(credentials.values[selected.id] == "rotated-service-password")
        let retarget = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        retarget.open(); retarget.endpoint = "https://fixture.invalid/new-endpoint/"; retarget.password = "new-target-password"
        await retarget.test()
        #expect(retarget.review?.relinks == true && retarget.review?.remoteExists == true, "\(retarget.error ?? "No review")")
        await retarget.confirm()
        #expect(retarget.finished && retarget.backup != nil && !sync.enabled && sync.target.id != selected.id)
        #expect(credentials.values[selected.id] == "rotated-service-password")
        #expect(repo.managedHost(alias: "fixture-host") != nil)
        sync.stop()
    }
}

extension SSHSyncTargetSetupTests {
    @Test func failedSelectionRollsBackNewPasswordAndRetainsTheForm() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let repo = try repository(fixture), credentials = SetupMemoryCredentials()
        let folder = repo.vault.url.deletingLastPathComponent()
        let targets = SSHSyncTargetStore(url: folder.appendingPathComponent("sync-target-v1.json"))
        try targets.save(.icloud)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let sync = controller(repo, fixture: fixture, credentials: credentials)
        let model = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        model.open(); fill(model, fixture: fixture); await model.test()
        credentials.afterWrite = { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) }
        await model.confirm()
        #expect(!model.finished && model.error != nil && sync.target == .icloud && credentials.values.isEmpty)
        #expect(model.password == "synthetic-service-password" && model.review != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        credentials.afterWrite = nil
        await model.confirm()
        #expect(model.finished && credentials.values.count == 1)
    }
}

extension SSHSyncTargetSetupTests {
    @Test func restoredCheckpointCanRecoverItsPreviousTargetAndPendingHistory() async throws {
        let fixture = try await SyncExtensionFixture(); defer { fixture.remove() }
        let repo = try repository(fixture), credentials = SetupMemoryCredentials()
        try await repo.save(.init(alias: "fixture-host", hostname: "192.0.2.1", user: "fixture"), replacing: nil, organization: nil)
        _ = try await repo.migrate(password: "controlled vault password")
        let sync = controller(repo, fixture: fixture, credentials: credentials)
        let initial = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        initial.open(); fill(initial, fixture: fixture); await initial.test(); await initial.confirm()
        await sync.enable()
        let previous = sync.target
        try repo.vault.update { value in let base = value.sync?.base; value.sync?.pending = base }
        let checkpoint = try repo.vault.encryptedSnapshot()
        let change = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        change.open(); change.endpoint = "https://fixture.invalid/other/"; change.password = "other-target-password"
        await change.test(); change.preservePending = true; await change.confirm()
        #expect(change.finished && sync.target.id != previous.id && !sync.enabled)
        try repo.vault.restoreEncryptedSnapshot(checkpoint)
        let restore = SSHSyncTargetSetup(controller: sync, registry: fixture.registry, credentials: credentials)
        restore.open(); restore.loadLinkedTarget()
        #expect(restore.password.isEmpty && restore.endpoint == "https://fixture.invalid/")
        await restore.test()
        #expect(restore.review?.profile.id == previous.id && restore.review?.relinks == false)
        await restore.confirm()
        #expect(restore.finished && sync.target.id == previous.id && sync.target.provider == previous.provider && sync.enabled)
        #expect(repo.vault.payload?.sync?.pending != nil)
        #expect(try repo.vault.encryptedSnapshot() == checkpoint)
        sync.stop()
    }
}

struct ExtensionFileBoundaryTests {
    @Test func installationRejectsDirectoryAndFileSymlinksWithoutTouchingTargets() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-extension-links-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real"), alias = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        let digest = String(repeating: "a", count: 64), bytes = Data("synthetic fixture".utf8)
        let sync = SSHSyncExtensionIdentity(path: "fixture", resolved: "fixture", digest: digest)
        let highlighter = SFTPHighlighterIdentity(path: "fixture", resolved: "fixture", digest: digest, official: false)
        await #expect(throws: SSHSyncExtensionError.self) { _ = try await SSHSyncExtensionTrust.install(bytes, identity: sync, directory: alias) }
        await #expect(throws: SFTPHighlighterError.self) { _ = try await SFTPHighlighterTrust.install(bytes, identity: highlighter, directory: alias) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: real.path).isEmpty)
        let target = root.appendingPathComponent("sentinel")
        try bytes.write(to: target)
        let link = real.appendingPathComponent(digest)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        await #expect(throws: SSHSyncExtensionError.self) { _ = try await SSHSyncExtensionTrust.install(Data([0]), identity: sync, directory: real) }
        await #expect(throws: SFTPHighlighterError.self) { _ = try await SFTPHighlighterTrust.install(Data([0]), identity: highlighter, directory: real) }
        await #expect(throws: (any Error).self) {
            try await ExtensionFileTrust.verifyCopy(link, digest: digest, official: false, requirementText: SFTPHighlighterTrust.officialRequirement)
        }
        #expect(try Data(contentsOf: target) == bytes)
    }
}

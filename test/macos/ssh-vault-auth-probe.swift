import Foundation

private struct ProbeKeys: SSHVaultKeyStore {
    func read(id: UUID) throws -> Data? { nil }
    func write(_ key: Data, id: UUID) throws { }
    func remove(id: UUID) throws { }
}

@main struct VaultAuthProbe {
    @MainActor static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data("Vault authentication fixture failed: \(error.localizedDescription)\n".utf8)); exit(1)
        }
    }
    @MainActor static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 5 else { throw SSHVaultError.invalidFormat }
        let root = URL(fileURLWithPath: args[1]), port = Int(args[2])!, helper = URL(fileURLWithPath: args[3]), jumpPort = Int(args[4])!
        let catalog = SSHHostCatalog(url: root.appendingPathComponent("state/catalog.json"))
        try catalog.load()
        let vault = SSHVault(url: root.appendingPathComponent("state/vault.json"), keys: ProbeKeys())
        let repo = SSHHostRepository(store: SSHHostStore(homeDirectory: root), catalog: catalog, vault: vault)
        let host = SSHManagedHost(alias: "vault-fixture", hostname: "127.0.0.1", user: "fixture", port: port)
        try await repo.save(host, replacing: nil, organization: nil)
        _ = try await repo.migrate(password: "fixture-only vault password")
        try repo.removeMigratedPlaintext()
        var prompts = 0, activeCase = ""
        SSHAskpassBroker.shared.interactivePrompt = { _, challenge in
            prompts += 1
            if activeCase == "multifactor" && challenge.contains("Verification code:") { return "123456" }
            if activeCase == "jump" && challenge.contains("password:") { return "fixture-only-jump" }
            return nil
        }
        defer { SSHAskpassBroker.shared.shutdown(); vault.lock() }
        for label in ["password", "privateKey", "multifactor", "jump"] {
            activeCase = label
            let mode: SSHVaultHost.Authentication = label == "password" || label == "jump" ? .password : .privateKey
            var connection = host
            if label == "multifactor" { connection.user = "mfa" }
            if label == "jump" {
                let jump = SSHManagedHost(alias: "vault-jump", hostname: "127.0.0.1", user: "fixture", port: jumpPort)
                try await repo.save(jump, replacing: nil, organization: nil, profile: SSHVaultHost(connection: jump, authentication: .password, password: "not-auto-sent"))
                connection.proxyJump = "vault-jump"
            }
            if mode == .privateKey { connection.identityFile = root.appendingPathComponent("client 'key'").path }
            let profile = SSHVaultHost(connection: connection, authentication: mode,
                password: mode == .password ? "fixture-only-login" : nil,
                keyPassphrase: mode == .privateKey ? "fixture-only-key-passphrase" : nil)
            try await repo.save(connection, replacing: host.alias, organization: nil, profile: profile)
            // Exercise the ordinary `ssh alias` routing, not only GUI selection.
            let request = SSHHost(alias: host.alias, source: repo.store.mainConfigURL)
            let managed = repo.commandLineHost(request)
            guard managed.managed else { throw SSHSessionError.connectionUnavailable }
            let destination = try await repo.resolveAlias(managed)
            var session = try SSHSession.create(alias: host.alias)
            session.destination = destination
            session = try repo.configure(session, askpassExecutable: helper)
            defer { SSHAskpassBroker.shared.remove(session.id); SSHMultiplexTransport.stop(session) }
            let command = try session.interactiveInputCommand()
            for file in try FileManager.default.contentsOfDirectory(at: session.directory, includingPropertiesForKeys: [.isRegularFileKey])
            where (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                let data = try Data(contentsOf: file)
                guard data.range(of: Data("fixture-only-login".utf8)) == nil,
                      data.range(of: Data("fixture-only-key-passphrase".utf8)) == nil else { throw SSHVaultError.invalidFormat }
            }
            let output = Pipe(), errors = Pipe(), input = Pipe(), process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.standardOutput = output; process.standardError = errors; process.standardInput = input
            process.environment = ProcessInfo.processInfo.environment.merging(["LLVM_PROFILE_FILE": root.appendingPathComponent("helper-%p.profraw").path]) { _, value in value }
            try process.run()
            var available = false
            for _ in 0..<200 {
                if SSHMultiplexTransport.isAvailable(session) { available = true; break }
                if !process.isRunning { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            guard available else {
                if process.isRunning { process.terminate() }
                let errorText = String(data: errors.fileHandleForReading.availableData, encoding: .utf8) ?? ""
                throw SSHCatalogError.invalid("Authentication did not establish the controlled master: " + errorText)
            }
            session.state = .ready
            // Same-UID clients which are not the app's ssh-owned helper are rejected.
            let socketPath = session.authenticationEnvironment["ION_SSH_ASKPASS_SOCKET"]!
            let unauthorized = await Task.detached { () -> Bool in
                do { _ = try SSHAskpassWire.client(path: socketPath, challenge: "fixture@127.0.0.1's password:"); return false } catch { return true }
            }.value
            guard unauthorized else { throw SSHVaultError.invalidFormat }
            let sftp = try await SFTPConnection.connect(session: session, timeout: 5)
            await sftp.close()
            vault.lock()
            if mode == .privateKey {
                let agent = session.directory.appendingPathComponent("key-agent.socket")
                for _ in 0..<100 {
                    if !FileManager.default.fileExists(atPath: agent.path) { break }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                guard !FileManager.default.fileExists(atPath: agent.path) else { throw SSHCatalogError.invalid("Session key agent survived vault locking.") }
            }
            guard SSHMultiplexTransport.isAvailable(session) else { throw SSHVaultError.invalidFormat }
            let existing = try await SFTPConnection.connect(session: session, timeout: 5)
            await existing.close()
            try input.fileHandleForWriting.write(contentsOf: Data("exit\n".utf8)); try input.fileHandleForWriting.close()
            for _ in 0..<100 { if !process.isRunning { break }; try await Task.sleep(nanoseconds: 20_000_000) }
            if process.isRunning { process.terminate() }
            SSHAskpassBroker.shared.remove(session.id); SSHMultiplexTransport.stop(session)
            try await vault.unlock(password: "fixture-only vault password"); try catalog.load()
            print("AUTH_OK " + label)
        }
        guard prompts == 2 else { throw SSHCatalogError.invalid("Unexpected interactive fallback in saved-secret fixture.") }
        print("PEER_REJECTION_OK; LOCKED_EXISTING_SFTP_OK; EXPECTED_MFA_AND_JUMP_PROMPTS_ONLY")
    }
}
private extension Optional {
    func unwrap() throws -> Wrapped { guard let self else { throw SSHVaultError.invalidFormat }; return self }
}

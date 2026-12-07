import Foundation
import CryptoKit

@MainActor
extension SSHHostRepository {
    func resolve(_ host: SSHHost) async throws -> SSHResolvedHost {
        // The selected source is authoritative, even when both sources share an alias.
        guard host.managed, vault.exists else { return try await store.resolve(host) }
        guard vault.unlocked else { throw SSHVaultError.locked }
        guard let selectedProfile = profile(alias: host.alias) else { throw SSHSessionError.connectionUnavailable }
        if selectedProfile.requiresKeyBinding == true, selectedProfile.connection.identityFile.isEmpty {
            throw SSHCatalogError.invalid(L10n.tr("This connection needs a private key on this Mac. Edit the host and choose its local Identity file."))
        }
        let temporary = try SSHSession.create(alias: host.alias)
        defer { temporary.removeDirectory() }
        guard let identity = try profile(alias: host.alias).map({ try configurationIdentity($0) }) else { throw SSHVaultError.locked }
        let file = try writeConnectionConfig(for: host.alias, directory: temporary.directory)
        var destination = try await store.resolve(host, configFile: file)
        guard let current = profile(alias: host.alias), try configurationIdentity(current) == identity else { throw SSHVaultError.changed }
        destination.vaultConfigurationIdentity = identity
        return destination
    }
    /// External declarations win collisions. An otherwise unknown simple alias
    /// may belong to a locked vault, whose encrypted names cannot be inspected yet.
    func commandLineHost(_ request: SSHHost) -> SSHHost {
        if request.managed { return request }
        if let external = store.externalHost(matching: request.alias) {
            return external
        }
        guard vault.exists else { return request }
        return SSHHost(alias: request.alias, source: store.managedConfigURL, managed: true)
    }

    func resolveAlias(_ host: SSHHost) async throws -> SSHResolvedHost {
        if host.managed {
            guard vault.exists else { throw SSHSessionError.connectionUnavailable }
            guard vault.unlocked else { throw SSHVaultError.locked }
            guard profile(alias: host.alias) != nil else { throw SSHSessionError.connectionUnavailable }
        }
        return try await resolve(host)
    }
    func configure(_ session: SSHSession, askpassExecutable: URL? = Bundle.main.executableURL) throws -> SSHSession {
        // The resolved destination carries the source through preparation. Never
        // infer a vault connection from its alias when configuring an external one.
        guard session.destination?.vaultConfigurationIdentity != nil else {
            if store.isolatedConfiguration {
                var result = session
                result.configurationFile = FileManager.default.fileExists(atPath: store.mainConfigURL.path)
                    ? store.mainConfigURL : try session.emptyConfiguration()
                return result
            }
            return session
        }
        guard vault.unlocked else { throw SSHVaultError.locked }
        guard vault.exists, let profile = profile(alias: session.alias) else { throw SSHVaultError.changed }
        guard session.destination?.vaultConfigurationIdentity == (try configurationIdentity(profile)) else { throw SSHVaultError.changed }
        var result = session
        result.configurationFile = try writeConnectionConfig(for: session.alias, directory: session.directory)
        if profile.authentication == .privateKey || profile.authentication == .password, let destination = session.destination {
            result.authenticationEnvironment = try SSHAskpassBroker.shared.install(session: result, destination: destination, vault: vault, profile: profile, executable: askpassExecutable)
        }
        if profile.authentication == .privateKey && profile.keyPassphrase != nil {
            func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
            let socket = session.directory.appendingPathComponent("key-agent.socket").path
            let pidFile = session.directory.appendingPathComponent("key-agent.pid").path
            result.authenticationEnvironment["SSH_AUTH_SOCK"] = socket
            let environment = result.authenticationEnvironment.sorted { $0.key < $1.key }.map { $0.key + "=" + quote($0.value) }.joined(separator: " ")
            let key = (profile.connection.identityFile as NSString).expandingTildeInPath
            result.authenticationPrelude = """
            umask 077
            /usr/bin/ssh-agent -D -a \(quote(socket)) >/dev/null 2>&1 &
            _ion_agent_pid=$!
            printf '%s' "$_ion_agent_pid" > \(quote(pidFile))
            _ion_agent_wait=0
            while [ ! -S \(quote(socket)) ]; do
              _ion_agent_wait=$((_ion_agent_wait + 1))
              [ "$_ion_agent_wait" -lt 100 ] || exit 1
              /bin/sleep 0.02
            done
            /usr/bin/env \(environment) /usr/bin/ssh-add -t 120 \(quote(key)) >/dev/null 2>&1 || exit 1

            """
            if let askpassExecutable {
                result.authenticationCleanup = "/usr/bin/env LLVM_PROFILE_FILE=" + quote(session.directory.appendingPathComponent("helper-%p.profraw").path) + " " + quote(askpassExecutable.path) + " --ion-ssh-clean-agent " + quote(session.directory.path) + " >/dev/null 2>&1; "
            }
        }
        return result
    }
    private func configurationIdentity(_ profile: SSHVaultHost) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(profile.connection) + Data(profile.authentication.rawValue.utf8)))
    }
    private func writeConnectionConfig(for alias: String, directory: URL) throws -> URL {
        guard vault.unlocked else { throw SSHVaultError.locked }
        var content = "# Temporary Ion vault connection configuration; contains no passwords.\n"
        var visited = Set<String>(), pending = [alias]
        while let name = pending.popLast() {
            guard visited.count < 32 else { throw SSHCatalogError.invalid(L10n.tr("Too many jump-host references.")) }
            if !visited.insert(name).inserted { continue }
            guard let profile = profile(alias: name) else { continue }
            var host = profile.connection
            if profile.authentication == .agent { host.identityFile = "" }
            content += SSHHostStore.renderManagedHosts([host])
            if host.port == 22 { content += "    Port 22\n" }
            switch profile.authentication {
            case .automatic: break
            case .agent: content += "    IdentityFile none\n    PreferredAuthentications publickey,keyboard-interactive,password\n"
            case .privateKey:
                guard !host.identityFile.isEmpty else { throw SSHCatalogError.invalid(L10n.tr("Choose a local private-key file.")) }
                content += "    IdentitiesOnly yes\n    PreferredAuthentications publickey,keyboard-interactive,password\n"
            case .password: content += "    PubkeyAuthentication no\n    PreferredAuthentications password,keyboard-interactive\n"
            }
            for jump in host.proxyJump.split(separator: ",") {
                let token = jump.split(separator: "@").last?.split(separator: ":").first.map(String.init) ?? ""
                if SSHHostStore.isSafeAlias(token) { pending.append(token) }
            }
        }
        func quoted(_ path: String) -> String {
            let quote = "\"", slash = "\\"
            return quote + path.replacingOccurrences(of: slash, with: slash + slash).replacingOccurrences(of: quote, with: slash + quote) + quote
        }
        content += "\nHost *\nInclude " + quoted(store.mainConfigURL.path) + "\nInclude /etc/ssh/ssh_config\n"
        let file = directory.appendingPathComponent("connection.conf")
        try Data(content.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }
}

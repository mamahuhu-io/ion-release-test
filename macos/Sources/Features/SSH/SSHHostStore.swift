import Foundation

struct SSHHost: Identifiable, Hashable {
    let alias: String
    let source: URL
    let managed: Bool

    init(alias: String, source: URL, managed: Bool = false) {
        self.alias = alias
        self.source = source
        self.managed = managed
    }

    var id: String { (managed ? "managed:" : "external:") + source.standardizedFileURL.path + "\n" + alias }
}

struct SSHResolvedHost: Equatable, Sendable {
    let hostname: String
    let user: String
    let port: Int
    let proxyJump: String?
    let identityFiles: [String]
    var remoteCommand: String?
    var permitsCommandLineIntegration = true
    var vaultConfigurationIdentity: Data?
}

struct SSHHostStore {
    private let fileManager: FileManager
    private let homeDirectory: URL
    let isolatedConfiguration: Bool

    init(
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isolatedConfiguration: Bool = Bundle.main.bundleIdentifier == "io.mamahuhu.ion.debug"
    ) {
        self.fileManager = fileManager
        self.homeDirectory = homeDirectory
        self.isolatedConfiguration = isolatedConfiguration
    }

    private var configurationDirectory: URL {
        homeDirectory.appendingPathComponent(isolatedConfiguration ? ".ssh/ion-debug" : ".ssh")
    }

    var managedConfigURL: URL {
        configurationDirectory.appendingPathComponent("config.d/ion.conf")
    }

    var mainConfigURL: URL {
        configurationDirectory.appendingPathComponent("config")
    }

    var managedBackupURL: URL {
        configurationDirectory.appendingPathComponent("ion-backups/ion.conf.bak")
    }

    func load(includeManaged: Bool = true) -> [SSHHost] {
        var visited = Set<URL>()
        var hosts: [SSHHost] = []
        // Read the owned file directly as well: the wrapper uses a quoted
        // absolute Include so OpenSSH does not resolve it against ~/.ssh.
        if isolatedConfiguration { parse(managedConfigURL, visited: &visited, hosts: &hosts) }
        parse(mainConfigURL, visited: &visited, hosts: &hosts)

        var seen = Set<String>()
        return hosts
            // Filter before alias deduplication: retained legacy managed files
            // must not hide an external host with the same name.
            .filter { includeManaged || !$0.managed }
            .filter { seen.insert($0.alias).inserted }
            .sorted { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }
    }

    /// Find an external declaration without executing Match exec. Host * is
    /// defaults, not evidence that an encrypted alias is externally configured.
    func externalHost(matching alias: String) -> SSHHost? {
        var visited = Set<URL>(), hosts: [SSHHost] = []
        parse(mainConfigURL, visited: &visited, hosts: &hosts, matchingAlias: alias)
        return hosts.first { !$0.managed }
    }

    private static func hostPattern(_ pattern: String, matches alias: String) -> Bool {
        let expression = "^" + NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*")
            .replacingOccurrences(of: "\\?", with: ".") + "$"
        return alias.range(of: expression, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Search explicit values without executing Match exec or resolving remote configuration.
    func searchHints(_ hosts: [SSHHost]) -> [String: String] {
        var hints: [String: String] = [:]
        for (url, entries) in Dictionary(grouping: hosts, by: \.source) {
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1024 * 1024,
                  let text = try? String(contentsOf: url, encoding: .utf8),
                  let preview = try? SSHHostImportPreview(text: text) else { continue }
            let aliases = Set(entries.map(\.alias))
            for row in preview.rows where aliases.contains(row.host.alias) { hints[row.host.alias] = row.host.hostname + " " + row.host.user }
        }
        return hints
    }

    func resolve(_ host: SSHHost, configFile: URL? = nil, timeout: TimeInterval = 10) async throws -> SSHResolvedHost {
        guard Self.isSafeAlias(host.alias) else { throw SSHHostStoreError.invalidAlias }

        let temporary = configFile == nil && isolatedConfiguration && !fileManager.fileExists(atPath: mainConfigURL.path)
            ? try SSHSession.create(alias: "ion-debug-resolve") : nil
        defer { temporary?.removeDirectory() }
        let configuration = try configFile ?? (isolatedConfiguration ? (temporary?.emptyConfiguration() ?? mainConfigURL) : nil)
        do {
            let data = try await ExtensionProcess.run(executable: URL(fileURLWithPath: "/usr/bin/ssh"),
                arguments: (configuration.map { ["-F", $0.path] } ?? []) + ["-G", "--", host.alias],
                policy: .init(inputLimit: 0, outputLimit: 4 * 1024 * 1024, timeout: timeout),
                environment: ProcessInfo.processInfo.environment,
                workingDirectory: URL(fileURLWithPath: fileManager.currentDirectoryPath))
            return Self.parseResolvedConfig(String(data: data, encoding: .utf8) ?? "")
        } catch is CancellationError { throw CancellationError() } catch {
            throw SSHHostStoreError.sshFailed("SSH configuration resolution failed: \(error)")
        }
    }

    func managedHost(alias: String) -> SSHManagedHost? {
        loadManagedHosts().first { $0.alias == alias }
    }

    func loadManagedHosts() -> [SSHManagedHost] {
        guard let contents = try? String(contentsOf: managedConfigURL, encoding: .utf8) else { return [] }
        var result: [SSHManagedHost] = []
        var current: SSHManagedHost?

        for rawLine in contents.split(whereSeparator: \Character.isNewline) {
            let fields = rawLine.trimmingCharacters(in: .whitespaces)
                .split(maxSplits: 1, whereSeparator: \Character.isWhitespace)
                .map(String.init)
            guard !fields.isEmpty, !fields[0].hasPrefix("#") else { continue }
            let keyword = fields[0].lowercased()
            if keyword == "host" {
                if let current { result.append(current) }
                current = fields.count == 2 ? SSHManagedHost(alias: fields[1], hostname: "", user: "") : nil
                continue
            }
            guard fields.count == 2, current != nil else { continue }
            switch keyword {
            case "hostname": current?.hostname = fields[1]
            case "user": current?.user = fields[1]
            case "port": current?.port = Int(fields[1]) ?? 22
            case "identityfile": current?.identityFile = (try? JSONDecoder().decode(String.self, from: Data(fields[1].utf8))) ?? fields[1]
            case "proxyjump": current?.proxyJump = fields[1]
            default: break
            }
        }
        if let current { result.append(current) }
        return result
    }

    func saveManagedHost(_ host: SSHManagedHost, replacing originalAlias: String?) async throws {
        try Self.validate(host)
        var hosts = loadManagedHosts()
        if let originalAlias {
            guard let index = hosts.firstIndex(where: { $0.alias == originalAlias }) else {
                throw SSHHostStoreError.unmanagedHost
            }
            if host.alias != originalAlias,
               hosts.contains(where: { $0.alias == host.alias }) ||
               load().contains(where: { $0.alias == host.alias }) {
                throw SSHHostStoreError.duplicateAlias
            }
            hosts[index] = host
        } else {
            guard !hosts.contains(where: { $0.alias == host.alias }),
                  !load().contains(where: { $0.alias == host.alias }) else {
                throw SSHHostStoreError.duplicateAlias
            }
            hosts.append(host)
        }

        let candidate = Self.renderManagedHosts(hosts)
        try await validateCandidate(candidate, alias: host.alias)
        try ensureManagedInclude()
        try writeManagedConfig(candidate)

        let resolved = SSHHost(alias: host.alias, source: managedConfigURL, managed: true)
        _ = try await resolve(resolved)
    }

    /// Validate the whole import before the first write. The repository owns rollback.
    func importManagedHosts(_ additions: [SSHManagedHost]) async throws {
        guard !additions.isEmpty else { throw SSHCatalogError.invalid(L10n.tr("Select at least one host to import.")) }
        var aliases = Set(load().map(\.alias))
        for host in additions {
            try Self.validate(host)
            guard aliases.insert(host.alias).inserted else { throw SSHHostStoreError.duplicateAlias }
        }
        let candidate = Self.renderManagedHosts(loadManagedHosts() + additions)
        try await validateCandidate(candidate, alias: additions[0].alias)
        try ensureManagedInclude()
        try writeManagedConfig(candidate)
    }

    func deleteManagedHost(alias: String) async throws {
        guard Self.isSafeAlias(alias) else { throw SSHHostStoreError.invalidAlias }
        var hosts = loadManagedHosts()
        guard let index = hosts.firstIndex(where: { $0.alias == alias }) else {
            throw SSHHostStoreError.unmanagedHost
        }
        hosts.remove(at: index)

        let candidate = Self.renderManagedHosts(hosts)
        try await validateCandidate(candidate, alias: hosts.first?.alias ?? "ion-validation")
        try writeManagedConfig(candidate)
    }

    static func command(for host: SSHHost) throws -> String {
        guard isSafeAlias(host.alias) else { throw SSHHostStoreError.invalidAlias }
        // SurfaceConfiguration.command is already passed to the terminal's
        // command launcher. The `direct:` prefix is only valid in config files.
        return "/usr/bin/ssh \(host.alias)"
    }

    static func inputCommand(for host: SSHHost) throws -> String {
        guard isSafeAlias(host.alias) else { throw SSHHostStoreError.invalidAlias }
        // Use the shell command so Ion's SSH shell integration remains active.
        return "ssh \(host.alias)"
    }

    static func validate(_ host: SSHManagedHost) throws { try SSHConnectionValidation.validate(host) }

    static func renderManagedHosts(_ hosts: [SSHManagedHost]) -> String {
        var lines = ["# Managed by Ion. Edit through SSH Host Manager.", ""]
        for host in hosts.sorted(by: { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }) {
            lines.append("Host \(host.alias)")
            lines.append("    HostName \(host.hostname)")
            if !host.user.isEmpty { lines.append("    User \(host.user)") }
            if host.port != 22 { lines.append("    Port \(host.port)") }
            if !host.identityFile.isEmpty {
                let quote = "\"", slash = "\\"
                let path = host.identityFile.replacingOccurrences(of: slash, with: slash + slash).replacingOccurrences(of: quote, with: slash + quote)
                lines.append("    IdentityFile " + quote + path + quote)
            }
            if !host.proxyJump.isEmpty { lines.append("    ProxyJump \(host.proxyJump)") }
            lines.append("")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func parseResolvedConfig(_ text: String) -> SSHResolvedHost {
        var values: [String: [String]] = [:]
        for rawLine in text.split(whereSeparator: \Character.isNewline) {
            let parts = rawLine.split(maxSplits: 1, whereSeparator: \Character.isWhitespace)
            guard parts.count == 2 else { continue }
            values[String(parts[0]), default: []].append(String(parts[1]))
        }
        return SSHResolvedHost(
            hostname: values["hostname"]?.first ?? "",
            user: values["user"]?.first ?? "",
            port: Int(values["port"]?.first ?? "") ?? 22,
            proxyJump: values["proxyjump"]?.first.flatMap { $0 == "none" ? nil : $0 },
            identityFiles: values["identityfile"] ?? [],
            remoteCommand: values["remotecommand"]?.first.flatMap { $0 == "none" ? nil : $0 },
            permitsCommandLineIntegration: (values["remotecommand"]?.first ?? "none") == "none" &&
                (values["sessiontype"]?.first ?? "default") == "default" &&
                (values["requesttty"]?.first ?? "auto") != "false" &&
                (values["stdinnull"]?.first ?? "no") == "no" &&
                (values["forkafterauthentication"]?.first ?? "no") == "no"
        )
    }

    /// OpenSSH configuration words support quotes and escaped separators.
    /// Invalid quoting is ignored here; ssh -G remains the authority at connection time.
    private static func configurationFields(_ line: String) -> [String]? {
        var fields: [String] = [], word = ""
        var quote: Character?, escaped = false, started = false
        for character in line {
            if escaped { word.append(character); escaped = false; started = true; continue }
            if character == "\\" { escaped = true; started = true; continue }
            if let active = quote {
                if character == active { quote = nil } else { word.append(character) }
                continue
            }
            if character == "\"" || character == "'" { quote = character; started = true; continue }
            if character == "#", !started { break }
            if character.isWhitespace {
                if started { fields.append(word); word = ""; started = false }
            } else { word.append(character); started = true }
        }
        guard quote == nil, !escaped else { return nil }
        if started { fields.append(word) }
        return fields
    }

    private func parse(_ inputURL: URL, visited: inout Set<URL>, hosts: inout [SSHHost], matchingAlias: String? = nil) {
        let url = inputURL.standardizedFileURL
        guard visited.insert(url).inserted,
              let contents = try? String(contentsOf: url, encoding: .utf8)
        else { return }

        for rawLine in contents.split(whereSeparator: \Character.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let fields = Self.configurationFields(line) else { continue }
            guard let keyword = fields.first?.lowercased() else { continue }

            if keyword == "host" {
                let patterns = Array(fields.dropFirst())
                let aliases: [String]
                if let matchingAlias {
                    let positive = patterns.contains { !$0.hasPrefix("!") && $0 != "*" && Self.hostPattern($0, matches: matchingAlias) }
                    let excluded = patterns.contains { $0.hasPrefix("!") && Self.hostPattern(String($0.dropFirst()), matches: matchingAlias) }
                    aliases = positive && !excluded ? [matchingAlias] : []
                } else {
                    aliases = patterns.filter { Self.isConcreteAlias($0) }
                }
                for alias in aliases {
                    hosts.append(SSHHost(
                        alias: alias,
                        source: url,
                        managed: url == managedConfigURL.standardizedFileURL
                    ))
                }
            } else if keyword == "include" {
                for pattern in fields.dropFirst() {
                    for includeURL in expandInclude(pattern, relativeTo: url.deletingLastPathComponent()) {
                        parse(includeURL, visited: &visited, hosts: &hosts, matchingAlias: matchingAlias)
                    }
                }
            }
        }
    }

    private func expandInclude(_ pattern: String, relativeTo base: URL) -> [URL] {
        let expanded = pattern.hasPrefix("~/")
            ? homeDirectory.appendingPathComponent(String(pattern.dropFirst(2))).path
            : (pattern as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : base.appendingPathComponent(expanded).path
        guard absolute.contains("*") || absolute.contains("?") else {
            return [URL(fileURLWithPath: absolute)]
        }

        let directory = URL(fileURLWithPath: absolute).deletingLastPathComponent()
        let filenamePattern = URL(fileURLWithPath: absolute).lastPathComponent
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        let regexPattern = "^" + NSRegularExpression.escapedPattern(for: filenamePattern)
            .replacingOccurrences(of: "\\*", with: ".*")
            .replacingOccurrences(of: "\\?", with: ".") + "$"
        guard let regex = try? NSRegularExpression(pattern: regexPattern) else { return [] }
        return names.filter {
            regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil
        }.sorted().map { directory.appendingPathComponent($0) }
    }

    private static func isConcreteAlias(_ alias: String) -> Bool {
        !alias.hasPrefix("!") && !alias.contains("*") && !alias.contains("?") && isSafeAlias(alias)
    }

    static func isSafeAlias(_ alias: String) -> Bool { SSHConnectionValidation.isSafeAlias(alias) }

    private func validateCandidate(_ contents: String, alias: String) async throws {
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }
        let candidate = directory.appendingPathComponent("ion.conf")
        try contents.write(to: candidate, atomically: true, encoding: .utf8)

        let process = Process()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-F", candidate.path, "-G", "--", alias]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = stderr.fileHandleForReading.readDataToEndOfFile()
            throw SSHHostStoreError.sshFailed((String(bytes: data, encoding: .utf8) ?? ""))
        }
    }

    private func ensureManagedInclude() throws {
        let sshDirectory = mainConfigURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: sshDirectory, withIntermediateDirectories: true)
        var contents = (try? String(contentsOf: mainConfigURL, encoding: .utf8)) ?? ""
        let isolatedInclude = "Include \"" + managedConfigURL.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        if isolatedConfiguration {
            guard !contents.split(whereSeparator: \Character.isNewline).contains(where: { $0.trimmingCharacters(in: .whitespaces) == isolatedInclude }) else { return }
            contents = "# Added by Ion Debug SSH Host Manager\n" + isolatedInclude + "\n\n" + contents
            try atomicWrite(contents, to: mainConfigURL, backupURL: mainConfigURL.appendingPathExtension("bak"))
            return
        }
        let hasInclude = contents.split(whereSeparator: \Character.isNewline).contains { rawLine in
            let fields = rawLine.trimmingCharacters(in: .whitespaces)
                .split(whereSeparator: \Character.isWhitespace).map(String.init)
            guard fields.first?.lowercased() == "include" else { return false }
            return fields.dropFirst().contains {
                $0 == "~/.ssh/config.d/*" || $0 == "config.d/*" || $0 == managedConfigURL.path
            }
        }
        guard !hasInclude else { return }
        let include = "# Added by Ion SSH Host Manager\nInclude ~/.ssh/config.d/*\n\n"
        contents = include + contents
        try atomicWrite(contents, to: mainConfigURL, backupURL: mainConfigURL.appendingPathExtension("bak"))
    }

    private func writeManagedConfig(_ contents: String) throws {
        try fileManager.createDirectory(
            at: managedConfigURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: managedConfigURL.deletingLastPathComponent().path
        )
        try fileManager.createDirectory(
            at: managedBackupURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: managedBackupURL.deletingLastPathComponent().path
        )
        try atomicWrite(contents, to: managedConfigURL, backupURL: managedBackupURL)
    }

    private func atomicWrite(_ contents: String, to url: URL, backupURL: URL?) throws {
        if let backupURL, fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: backupURL)
            try fileManager.copyItem(at: url, to: backupURL)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
        }
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

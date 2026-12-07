#if os(macOS)
import Darwin
import Foundation

/// A private, per-terminal rendezvous. No terminal escape sequences can register a connection.
@MainActor
final class SSHCommandLineBridge {
    typealias Resolve = (SSHHost) async throws -> SSHResolvedHost
    typealias Unlock = (SSHHost) async throws -> Void
    private struct Pending {
        let surfaceID: UUID
        let sessionID: UUID
        let createdAt: ContinuousClock.Instant
    }
    private weak var manager: SSHSessionManager?
    private let resolve: Resolve
    private let route: ((SSHHost) -> SSHHost)?
    private let unlock: Unlock?
    private let requiresUnlock: (() -> Bool)?
    private let authenticationTimeout: Duration
    private let preparationTimeout: Duration
    private let configure: ((SSHSession) throws -> SSHSession)?
    private let denyFallback: (() -> Bool)?
    private let configFile: URL?
    private let monitorsAutomatically: Bool
    private var directories: [UUID: SSHSession] = [:]
    private var requests: [URL: Task<Void, Never>] = [:]
    private var requestDeadlines: [URL: ContinuousClock.Instant] = [:]
    private var pending: [URL: Pending] = [:]
    private var watchers: [UUID: DispatchSourceFileSystemObject] = [:]
    private var monitor: Task<Void, Never>?

    init(manager: SSHSessionManager, monitorsAutomatically: Bool = true,
         configFile: URL? = nil, resolve: Resolve? = nil, configure: ((SSHSession) throws -> SSHSession)? = nil, denyFallback: (() -> Bool)? = nil,
         requiresUnlock: (() -> Bool)? = nil, unlock: Unlock? = nil, route: ((SSHHost) -> SSHHost)? = nil,
         authenticationTimeout: Duration = .seconds(120), preparationTimeout: Duration = .seconds(3)) {
        self.manager = manager
        self.monitorsAutomatically = monitorsAutomatically
        self.resolve = resolve ?? { try await SSHHostStore().resolve($0, configFile: configFile) }
        self.configFile = configFile
        self.configure = configure
        self.denyFallback = denyFallback
        self.requiresUnlock = requiresUnlock; self.unlock = unlock; self.route = route
        self.authenticationTimeout = authenticationTimeout; self.preparationTimeout = preparationTimeout
    }

    func environment(surfaceID: UUID) throws -> [String: String] {
        if let directory = directories[surfaceID] { return ["ION_SSH_BRIDGE": directory.directory.path] }
        let directory = try SSHSession.create(alias: "ion-cli-bridge")
        directories[surfaceID] = directory
        if monitorsAutomatically {
            let descriptor = open(directory.directory.path, O_EVTONLY | O_CLOEXEC)
            guard descriptor >= 0 else { directory.removeDirectory(); directories.removeValue(forKey: surfaceID); throw POSIXError(.EACCES) }
            let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write], queue: .main)
            watcher.setEventHandler { [weak self] in Task { @MainActor in self?.poll() } }
            watcher.setCancelHandler { close(descriptor) }
            watchers[surfaceID] = watcher
            watcher.resume()
        }
        return ["ION_SSH_BRIDGE": directory.directory.path]
    }

    func release(surfaceID: UUID) {
        guard let directory = directories.removeValue(forKey: surfaceID) else { return }
        watchers.removeValue(forKey: surfaceID)?.cancel()
        for (url, task) in requests where url.deletingLastPathComponent().standardizedFileURL.path == directory.directory.standardizedFileURL.path {
            task.cancel(); requests.removeValue(forKey: url); requestDeadlines.removeValue(forKey: url)
        }
        for (url, item) in pending where item.surfaceID == surfaceID {
            manager?.discard(sessionID: item.sessionID); pending.removeValue(forKey: url)
        }
        directory.removeDirectory()
        if directories.isEmpty { monitor?.cancel(); monitor = nil }
    }

    func shutdown() {
        for surfaceID in Array(directories.keys) { release(surfaceID: surfaceID) }
    }

    private func monitorAcknowledgements() {
        guard monitorsAutomatically, monitor == nil, !pending.isEmpty || !requests.isEmpty else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.pending.isEmpty || !self.requests.isEmpty else { break }
                self.poll()
                try? await Task.sleep(for: .milliseconds(100))
            }
            if !Task.isCancelled { self?.monitor = nil }
        }
    }

    func poll() {
        for (url, task) in requests {
            if !FileManager.default.fileExists(atPath: url.path) {
                task.cancel(); requestDeadlines.removeValue(forKey: url)
            } else if let deadline = requestDeadlines[url], ContinuousClock.now >= deadline {
                fail(url, reason: "timed-out"); task.cancel(); requestDeadlines.removeValue(forKey: url)
            }
        }
        for (url, item) in pending {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("accepted").path) {
                pending.removeValue(forKey: url)
                try? FileManager.default.removeItem(at: url)
            } else if !FileManager.default.fileExists(atPath: url.path) || ContinuousClock.now >= item.createdAt.advanced(by: .seconds(10)) {
                pending.removeValue(forKey: url)
                manager?.discard(sessionID: item.sessionID)
                try? FileManager.default.removeItem(at: url)
            }
        }
        for (surfaceID, directory) in directories {
            guard (try? directory.validateDirectory()) != nil,
                  let children = try? FileManager.default.contentsOfDirectory(at: directory.directory,
                    includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for url in children.prefix(64) where url.lastPathComponent.hasPrefix("request-") && requests[url] == nil && pending[url] == nil && requests.count < 16 &&
                !FileManager.default.fileExists(atPath: url.appendingPathComponent("fallback").path) &&
                !FileManager.default.fileExists(atPath: url.appendingPathComponent("failure").path) {
                requestDeadlines[url] = ContinuousClock.now.advanced(by: preparationTimeout)
                requests[url] = Task { [weak self] in
                    await self?.prepareRequest(url, surfaceID: surfaceID, bridgeID: directory.id)
                    self?.requests.removeValue(forKey: url); self?.requestDeadlines.removeValue(forKey: url)
                }
            }
        }
        monitorAcknowledgements()
    }

    private func fail(_ url: URL, reason: String) {
        let request = SSHSession(id: UUID(), alias: "request", directory: url, createdAt: Date())
        guard (try? request.validateDirectory()) != nil,
              !FileManager.default.fileExists(atPath: url.appendingPathComponent("failure").path) else { return }
        try? Data(reason.utf8).write(to: url.appendingPathComponent("failure"), options: .atomic)
    }

    private func prepareRequest(_ url: URL, surfaceID: UUID, bridgeID: UUID) async {
        var prepared: SSHSession?
        var vaultRequest = false
        do {
            // Refuse symlinks, foreign ownership, public directories, and unbounded input.
            let request = SSHSession(id: UUID(), alias: "request", directory: url, createdAt: Date())
            try request.validateDirectory()
            let descriptor = open(url.appendingPathComponent("alias").path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw SSHHostStoreError.invalidAlias }
            let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var metadata = stat()
            guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
                  metadata.st_size <= 256 else { try? input.close(); throw SSHHostStoreError.invalidAlias }
            defer { try? input.close() }
            let data = try input.read(upToCount: 257) ?? Data()
            guard data.count <= 256, let token = String(data: data, encoding: .utf8) else {
                throw SSHHostStoreError.invalidAlias
            }
            vaultRequest = token.hasPrefix("vault:")
            let alias = vaultRequest ? String(token.dropFirst(6)) : token
            guard SSHHostStore.isSafeAlias(alias) else {
                throw SSHHostStoreError.invalidAlias
            }
            let requestedHost = SSHHost(alias: alias, source: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config"), managed: vaultRequest)
            let host = route?(requestedHost) ?? requestedHost
            vaultRequest = host.managed
            if vaultRequest, requiresUnlock?() == true, let unlock {
                try Data("authenticating".utf8).write(to: url.appendingPathComponent("state"), options: .atomic)
                requestDeadlines[url] = ContinuousClock.now.advanced(by: authenticationTimeout)
                try await unlock(host)
                try Task.checkCancellation()
                guard directories[surfaceID]?.id == bridgeID, FileManager.default.fileExists(atPath: url.path) else { throw CancellationError() }
                try request.validateDirectory()
                try Data("preparing".utf8).write(to: url.appendingPathComponent("state"), options: .atomic)
                requestDeadlines[url] = ContinuousClock.now.advanced(by: preparationTimeout)
            }
            let destination = try await resolve(host)
            guard !Task.isCancelled, directories[surfaceID]?.id == bridgeID,
                  FileManager.default.fileExists(atPath: url.path), let manager else { return }
            try request.validateDirectory()
            guard destination.permitsCommandLineIntegration, destination.remoteCommand == nil,
                  !destination.hostname.isEmpty, !destination.user.isEmpty else { throw SSHSessionError.connectionUnavailable }
            var session = try manager.prepare(host: host, surfaceID: surfaceID, destination: destination)
            prepared = session
            if let configure { session = try configure(session) }
            _ = try session.interactiveInputCommand(configFile: configFile)
            pending[url] = Pending(surfaceID: surfaceID, sessionID: session.id, createdAt: .now)
            monitorAcknowledgements()
            try Data(session.directory.appendingPathComponent("terminal.sh").path.utf8)
                .write(to: url.appendingPathComponent("response"), options: .atomic)
        } catch {
            if let prepared { manager?.discard(sessionID: prepared.id) }
            pending.removeValue(forKey: url)
            guard directories[surfaceID]?.id == bridgeID, FileManager.default.fileExists(atPath: url.path) else { return }
            if SSHVaultLocalAuthentication.isCancellation(error) || Task.isCancelled {
                fail(url, reason: "cancelled"); return
            }
            if vaultRequest || denyFallback?() == true {
                fail(url, reason: "failed"); return
            }
            let request = SSHSession(id: UUID(), alias: "request", directory: url, createdAt: Date())
            guard (try? request.validateDirectory()) != nil else { return }
            // Preparation never launches SSH. Falling back here cannot duplicate authentication.
            try? Data().write(to: url.appendingPathComponent("fallback"), options: .atomic)
        }
    }
}
#endif

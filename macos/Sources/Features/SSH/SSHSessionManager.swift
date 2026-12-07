#if os(macOS)
import Combine
import Foundation

@MainActor
final class SSHSessionManager: ObservableObject {
    static let shared = SSHSessionManager()

    @Published private(set) var sessions: [UUID: SSHSession] = [:]
    private var monitor: Task<Void, Never>?
    private var refreshGeneration = 0
    private var commandLineBridge: SSHCommandLineBridge?
    private let registry: SFTPActivityRegistry

    private let monitorsAutomatically: Bool
    init(registry: SFTPActivityRegistry? = nil, monitorsAutomatically: Bool = true) {
        self.registry = registry ?? .shared
        self.monitorsAutomatically = monitorsAutomatically
    }

    func commandLineEnvironment(surfaceID: UUID) throws -> [String: String] {
        if let commandLineBridge { return try commandLineBridge.environment(surfaceID: surfaceID) }
        let bridge = SSHCommandLineBridge(manager: self,
            resolve: { try await SSHHostRepository.shared.resolveAlias($0) },
            configure: { [weak self] session in
                guard let self else { throw SSHSessionError.connectionUnavailable }
                return try self.attachConfiguration(SSHHostRepository.shared.configure(session))
            },
            requiresUnlock: { SSHHostRepository.shared.vault.exists && !SSHHostRepository.shared.vault.unlocked },
            unlock: { host in
                try await SSHVaultUnlockCoordinator.shared.unlock(SSHHostRepository.shared.vault,
                    reason: L10n.tr("Unlock your SSH vault to connect to ") + host.alias)
            }, route: { SSHHostRepository.shared.commandLineHost($0) })
        commandLineBridge = bridge
        return try bridge.environment(surfaceID: surfaceID)
    }

    func prepare(host: SSHHost, surfaceID: UUID? = nil, destination: SSHResolvedHost? = nil) throws -> SSHSession {
        if let surfaceID, sessions.values.contains(where: { $0.surfaceID == surfaceID && $0.state != .disconnected && !$0.isTerminalEnded }) {
            throw SSHSessionError.surfaceAlreadyConnected
        }
        if let surfaceID {
            // Preserve earlier draining work, including ownership for terminal-close cancellation.
            let obsolete = sessions.values.filter { $0.surfaceID == surfaceID && !$0.isTerminalEnded }
            for session in obsolete { discard(sessionID: session.id) }
        }
        var session = try SSHSession.create(alias: host.alias)
        session.surfaceID = surfaceID
        session.destination = destination
        sessions[session.id] = session
        if monitorsAutomatically { startMonitoring() }
        Task {
            guard destination == nil else { return }
            let resolved = try? await SSHHostStore().resolve(host)
            guard sessions[session.id] != nil else { return }
            sessions[session.id]?.destination = resolved
        }
        return session
    }

    func attachConfiguration(_ session: SSHSession) -> SSHSession {
        if sessions[session.id] != nil { sessions[session.id] = session }
        return session
    }

    func bind(sessionID: UUID, surfaceID: UUID) {
        guard sessions[sessionID] != nil else { return }
        sessions[sessionID]?.surfaceID = surfaceID
    }

    func session(for surfaceID: UUID) -> SSHSession? {
        sessions.values.filter { $0.surfaceID == surfaceID && (!$0.isTerminalEnded || $0.state == .draining) }.max { $0.createdAt < $1.createdAt }
    }

    func discard(sessionID: UUID) {
        SSHAskpassBroker.shared.remove(sessionID)
        guard let session = sessions.removeValue(forKey: sessionID) else { return }
        registry.cancel(sessionID: session.id)
        Task.detached { SSHMultiplexTransport.stop(session) }
    }

    func release(surfaceID: UUID) {
        commandLineBridge?.release(surfaceID: surfaceID)
        let owned = sessions.values.filter { $0.surfaceID == surfaceID }
        for session in owned {
            SSHAskpassBroker.shared.remove(session.id)
            sessions.removeValue(forKey: session.id)
            registry.cancel(sessionID: session.id)
            Task.detached { SSHMultiplexTransport.stop(session) }
        }
    }

    func shutdown() {
        SSHAskpassBroker.shared.shutdown()
        commandLineBridge?.shutdown()
        monitor?.cancel()
        monitor = nil
        let owned = Array(sessions.values)
        for session in owned { registry.cancel(sessionID: session.id) }
        sessions.removeAll()
        // Application termination must not leave background masters behind.
        DispatchQueue.concurrentPerform(iterations: owned.count) { index in
            SSHMultiplexTransport.stop(owned[index])
        }
    }

    private func startMonitoring() {
        SSHAskpassBroker.shared.prune()
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.sessions.isEmpty else { break }
                await self.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
            if !Task.isCancelled { self?.monitor = nil }
        }
    }

    func refresh() async {
        SSHAskpassBroker.shared.prune()
        refreshGeneration += 1
        let generation = refreshGeneration
        let snapshot = sessions.values.filter { $0.state != .ended }
        let availability = await Task.detached {
            snapshot.map { ($0.id, SSHMultiplexTransport.isAvailable($0)) }
        }.value
        // A slower earlier probe must not overwrite a newer connection state.
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        for (id, available) in availability {
            guard var session = sessions[id] else { continue }
            session.hasEstablishedConnection = session.hasEstablishedConnection || session.state == .ready || available || registry.hasActivity(sessionID: id)
            if session.isTerminalEnded {
                if !session.hasEstablishedConnection && !registry.hasActivity(sessionID: id) {
                    discard(sessionID: id)
                    continue
                }
                registry.terminalExited(sessionID: id)
                if registry.hasActivity(sessionID: id) {
                    session.state = .draining
                } else if session.state != .ended {
                    session.state = .ended
                    Task.detached { SSHMultiplexTransport.stop(session) }
                }
            } else if available {
                session.state = .ready
            } else if session.state == .ready {
                registry.cancel(sessionID: session.id)
                session.state = .disconnected
                session.removeDirectory()
            } else if session.surfaceID == nil && Date().timeIntervalSince(session.createdAt) > 30 {
                discard(sessionID: id)
                continue
            } else if session.state == .connecting && Date().timeIntervalSince(session.createdAt) > 180 {
                // A slow interactive login may still become available on a later probe.
                session.state = .failed
            }
            sessions[id] = session
        }
    }
}
#endif

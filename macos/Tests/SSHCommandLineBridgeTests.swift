import Foundation
import Testing
@testable import Ghostty

@MainActor
struct SSHCommandLineBridgeTests {
    private func destination(_ config: String = "") -> SSHResolvedHost {
        SSHHostStore.parseResolvedConfig("hostname server.example\nuser tester\nport 22\n" + config)
    }
    private func request(_ environment: [String: String], alias: String) throws -> URL {
        let root = URL(fileURLWithPath: environment["ION_SSH_BRIDGE"]!)
        let url = root.appendingPathComponent("request-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data(alias.utf8).write(to: url.appendingPathComponent("alias"))
        return url
    }
    private func waitFor(_ predicate: () async -> Bool) async throws {
        for _ in 0..<2000 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw SFTPError.timeout
    }
    @Test func registersOnlyRequestingTerminalAndKeepsSameHostSessionsIndependent() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false, resolve: { _ in destination() })
        defer { bridge.shutdown(); manager.shutdown() }
        let first = UUID(), second = UUID()
        let environment = try bridge.environment(surfaceID: first)
        let other = try bridge.environment(surfaceID: second)
        #expect(environment != other)
        let one = try request(environment, alias: "A1"), two = try request(other, alias: "A1")
        bridge.poll()
        try await waitFor { FileManager.default.fileExists(atPath: one.appendingPathComponent("response").path) &&
            FileManager.default.fileExists(atPath: two.appendingPathComponent("response").path) }
        let session = try #require(manager.session(for: first))
        let otherSession = try #require(manager.session(for: second))
        #expect(session.id != otherSession.id && session.controlPath != otherSession.controlPath)
        #expect(session.alias == "A1" && session.destination?.user == "tester")
        let path = try String(contentsOf: one.appendingPathComponent("response"), encoding: .utf8)
        #expect(path == session.directory.appendingPathComponent("terminal.sh").path)
        let script = try String(contentsOfFile: path, encoding: .utf8)
        #expect(script.contains("terminal-exited") && script.contains(session.controlPath))
        try Data().write(to: one.appendingPathComponent("accepted"))
        bridge.poll()
        #expect(!FileManager.default.fileExists(atPath: one.path))
        #expect(manager.session(for: first)?.id == session.id)
        try FileManager.default.removeItem(at: two)
        bridge.poll()
        #expect(manager.session(for: second) == nil)
        #expect(manager.session(for: first)?.id == session.id)
    }
    @Test func unsafeAliasesAndNoninteractiveConfigurationsFallBackWithoutCreatingSession() async throws {
        for config in ["remotecommand uptime", "sessiontype none", "stdinnull yes", "forkafterauthentication yes", "requesttty false"] {
            #expect(!destination(config).permitsCommandLineIntegration)
            let manager = SSHSessionManager(monitorsAutomatically: false)
            let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false, resolve: { _ in destination(config) })
            let environment = try bridge.environment(surfaceID: UUID())
            let url = try request(environment, alias: "A1")
            bridge.poll()
            try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathComponent("fallback").path) }
            #expect(manager.sessions.isEmpty)
            bridge.shutdown(); manager.shutdown()
        }
        let manager = SSHSessionManager(monitorsAutomatically: false)
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false, resolve: { _ in destination() })
        defer { bridge.shutdown(); manager.shutdown() }
        let url = try request(bridge.environment(surfaceID: UUID()), alias: "A1;touch bad")
        bridge.poll()
        try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathComponent("fallback").path) }
        #expect(manager.sessions.isEmpty)
    }
    @Test func externalRequestNeverUnlocksEvenWhenVaultIsLocked() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false,
            resolve: { host in
                #expect(!host.managed && host.alias == "same-name")
                return destination()
            }, requiresUnlock: { true }, unlock: { _ in Issue.record("External connection requested vault unlock") })
        defer { bridge.shutdown(); manager.shutdown() }
        let surface = UUID(), url = try request(bridge.environment(surfaceID: surface), alias: "same-name")
        bridge.poll()
        try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathComponent("response").path) }
        #expect(manager.session(for: surface) != nil)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("state").path))
    }

    @Test func explicitVaultFailureNeverFallsBackEvenWithoutFallbackPolicy() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false,
            resolve: { host in
                #expect(host.managed && host.alias == "same-name")
                throw SSHSessionError.connectionUnavailable
            })
        defer { bridge.shutdown(); manager.shutdown() }
        let url = try request(bridge.environment(surfaceID: UUID()), alias: "vault:same-name")
        bridge.poll()
        try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathComponent("failure").path) }
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("fallback").path))
        #expect(manager.sessions.isEmpty)
    }

    @Test func cancelledRequestCannotCreateALateSession() async throws {
        let gate = CommandLineResolutionGate()
        let manager = SSHSessionManager(monitorsAutomatically: false)
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false, resolve: { _ in await gate.resolve() })
        defer { bridge.shutdown(); manager.shutdown() }
        let url = try request(bridge.environment(surfaceID: UUID()), alias: "A1")
        bridge.poll()
        try await waitFor { await gate.waiting }
        try FileManager.default.removeItem(at: url)
        await gate.finish(destination())
        try await Task.sleep(for: .milliseconds(20))
        #expect(manager.sessions.isEmpty)
    }

    @Test func lockedVaultReturnsExplicitFailureInsteadOfStandardSSHFallback() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false,
            resolve: { _ in throw SSHVaultError.locked }, denyFallback: { true })
        defer { bridge.shutdown(); manager.shutdown() }
        let url = try request(bridge.environment(surfaceID: UUID()), alias: "vault:encrypted-host")
        bridge.poll()
        try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathComponent("failure").path) }
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("fallback").path))
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("response").path))
        #expect(try String(contentsOf: url.appendingPathComponent("failure"), encoding: .utf8) == "failed")
        #expect(manager.sessions.isEmpty)
    }

    @Test func terminalWaitsForUnlockBeforeResolvingOrCreatingSession() async throws {
        let gate = CommandLineResolutionGate()
        let manager = SSHSessionManager(monitorsAutomatically: false)
        var resolved = false
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false,
            resolve: { _ in resolved = true; return destination() }, denyFallback: { true },
            requiresUnlock: { true }, unlock: { _ in _ = await gate.resolve() })
        defer { bridge.shutdown(); manager.shutdown() }
        let surface = UUID(), url = try request(bridge.environment(surfaceID: surface), alias: "vault:A3")
        bridge.poll()
        try await waitFor { await gate.waiting }
        #expect(try String(contentsOf: url.appendingPathComponent("state"), encoding: .utf8) == "authenticating")
        #expect(!resolved && manager.sessions.isEmpty)
        await gate.finish(destination())
        try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathComponent("response").path) }
        #expect(resolved && manager.session(for: surface)?.alias == "A3")
        #expect(try String(contentsOf: url.appendingPathComponent("state"), encoding: .utf8) == "preparing")
    }

    @Test func cancellingUnlockNeverResolvesOrFallsBack() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        var resolved = false
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false,
            resolve: { _ in resolved = true; return destination() }, denyFallback: { true },
            requiresUnlock: { true }, unlock: { _ in throw CancellationError() })
        defer { bridge.shutdown(); manager.shutdown() }
        let url = try request(bridge.environment(surfaceID: UUID()), alias: "vault:A3")
        bridge.poll()
        try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathComponent("failure").path) }
        #expect(try String(contentsOf: url.appendingPathComponent("failure"), encoding: .utf8) == "cancelled")
        #expect(!resolved && manager.sessions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("fallback").path))
    }

    @Test func authenticationDeadlineCancelsUnlockAndRetainsTimeoutReason() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        var cancelled = false
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false,
            resolve: { _ in Issue.record("Resolved after timeout"); return destination() }, denyFallback: { true },
            requiresUnlock: { true }, unlock: { _ in
                do { try await Task.sleep(for: .seconds(10)) } catch { cancelled = true; throw error }
            }, authenticationTimeout: .milliseconds(30))
        defer { bridge.shutdown(); manager.shutdown() }
        let url = try request(bridge.environment(surfaceID: UUID()), alias: "vault:A3")
        bridge.poll()
        try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathComponent("state").path) }
        try await Task.sleep(for: .milliseconds(50)); bridge.poll()
        try await waitFor { cancelled }
        #expect(try String(contentsOf: url.appendingPathComponent("failure"), encoding: .utf8) == "timed-out")
        #expect(manager.sessions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("fallback").path))
    }

    @Test func removedRequestAndReleasedTerminalCancelPendingAuthentication() async throws {
        for releaseTerminal in [false, true] {
            let manager = SSHSessionManager(monitorsAutomatically: false)
            var cancelled = false
            let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false,
                resolve: { _ in Issue.record("Resolved after terminal cancellation"); return destination() }, denyFallback: { true },
                requiresUnlock: { true }, unlock: { _ in
                    do { try await Task.sleep(for: .seconds(10)) } catch { cancelled = true; throw error }
                })
            let surface = UUID(), url = try request(bridge.environment(surfaceID: surface), alias: "vault:A3")
            bridge.poll()
            try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathComponent("state").path) }
            if releaseTerminal { bridge.release(surfaceID: surface) } else { try FileManager.default.removeItem(at: url); bridge.poll() }
            try await waitFor { cancelled }
            #expect(manager.sessions.isEmpty && !FileManager.default.fileExists(atPath: url.path))
            bridge.shutdown(); manager.shutdown()
        }
    }

    @Test func symlinkRequestCannotWriteOutsideBridgeOrTriggerUnlock() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("ion-bridge-outside-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: outside); manager.shutdown() }
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false,
            resolve: { _ in Issue.record("Resolved symlink request"); return destination() }, denyFallback: { true },
            requiresUnlock: { true }, unlock: { _ in Issue.record("Authenticated symlink request") })
        defer { bridge.shutdown() }
        let environment = try bridge.environment(surfaceID: UUID())
        let link = URL(fileURLWithPath: environment["ION_SSH_BRIDGE"]!).appendingPathComponent("request-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        bridge.poll(); try await Task.sleep(for: .milliseconds(30))
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(manager.sessions.isEmpty)
    }

    @Test func surfaceReleaseRemovesBridgeAndUnacknowledgedSession() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false, resolve: { _ in destination() })
        defer { bridge.shutdown(); manager.shutdown() }
        let surface = UUID(), environment = try bridge.environment(surfaceID: surface)
        let url = try request(environment, alias: "A1")
        bridge.poll()
        try await waitFor { manager.session(for: surface) != nil }
        bridge.release(surfaceID: surface)
        #expect(manager.sessions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }
}

private actor CommandLineResolutionGate {
    private var continuation: CheckedContinuation<SSHResolvedHost, Never>?
    var waiting: Bool { continuation != nil }
    func resolve() async -> SSHResolvedHost { await withCheckedContinuation { continuation = $0 } }
    func finish(_ destination: SSHResolvedHost) { continuation?.resume(returning: destination); continuation = nil }
}

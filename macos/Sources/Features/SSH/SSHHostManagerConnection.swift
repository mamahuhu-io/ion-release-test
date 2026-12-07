import AppKit

/// Application terminal bridge; organization and import logic remain independently testable.
@MainActor
extension SSHHostManagerModel {
    func connectInCurrentTerminal() {
        guard let selection else { return }
        connectInCurrentTerminal(selection)
    }

    func connectInCurrentTerminal(_ host: SSHHost) {
        guard !connecting else { return }
        guard let view = TerminalController.preferredParent?.focusedSurface else {
            errorMessage = L10n.tr("No terminal is available. Open a terminal or connect in a new window.")
            return
        }
        connecting = true; errorMessage = nil
        connectionTask = Task { [weak view] in
            defer { connecting = false; connectionTask = nil }
            let terminalMonitor = Task { [weak self, weak view] in
                while !Task.isCancelled {
                    guard view?.window != nil else { self?.cancelConnection(); return }
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
            }
            defer { terminalMonitor.cancel() }
            do {
                if host.managed {
                    try await SSHVaultUnlockCoordinator.shared.unlock(repository.vault, reason: L10n.tr("Unlock your SSH vault to connect to ") + host.alias)
                }
                try Task.checkCancellation()
                let destination = try await repository.resolve(host)
                try Task.checkCancellation()
                guard let view, view.window != nil, let surface = view.surfaceModel else {
                    errorMessage = L10n.tr("The selected terminal is no longer available.")
                    return
                }
                guard !view.commandRunning else {
                    errorMessage = L10n.tr("This terminal is running a command. Use a new window.")
                    return
                }
                var session = try SSHSessionManager.shared.prepare(host: host, surfaceID: view.id, destination: destination)
                do { session = SSHSessionManager.shared.attachConfiguration(try repository.configure(session)) } catch {
                    SSHSessionManager.shared.discard(sessionID: session.id); throw error
                }
                let command: String
                do { command = try session.interactiveInputCommand() } catch {
                    SSHSessionManager.shared.discard(sessionID: session.id)
                    throw error
                }
                surface.sendText(command)
                surface.sendKeyEvent(Ghostty.Input.KeyEvent(key: .enter))
                recordConnection(host)
                SSHHostManagerController.shared.window?.orderOut(nil)
            } catch {
                if !SSHVaultLocalAuthentication.isCancellation(error) { errorMessage = error.localizedDescription }
            }
        }
    }

    func connectInNewWindow() {
        guard let selection else { return }
        connectInNewWindow(selection)
    }

    func connectInNewWindow(_ host: SSHHost) {
        guard !connecting else { return }
        connecting = true; errorMessage = nil
        connectionTask = Task {
            defer { connecting = false; connectionTask = nil }
            do {
                if host.managed {
                    try await SSHVaultUnlockCoordinator.shared.unlock(repository.vault, reason: L10n.tr("Unlock your SSH vault to connect to ") + host.alias)
                }
                try Task.checkCancellation()
                let destination = try await repository.resolve(host)
                try Task.checkCancellation()
                var config = Ghostty.SurfaceConfiguration()
                var session = try SSHSessionManager.shared.prepare(host: host, destination: destination)
                do { session = SSHSessionManager.shared.attachConfiguration(try repository.configure(session)) } catch {
                    SSHSessionManager.shared.discard(sessionID: session.id); throw error
                }
                config.sshSessionID = session.id
                do { config.initialInput = try session.interactiveInputCommand() + "\n" } catch {
                    SSHSessionManager.shared.discard(sessionID: session.id)
                    throw error
                }
                NotificationCenter.default.post(
                    name: Ghostty.Notification.ghosttyNewWindow,
                    object: nil,
                    userInfo: [Ghostty.Notification.NewSurfaceConfigKey: config]
                )
                recordConnection(host)
            } catch {
                if !SSHVaultLocalAuthentication.isCancellation(error) { errorMessage = error.localizedDescription }
            }
        }
    }

}

@MainActor
extension Ghostty.SurfaceView {
    func handleRemoteDirectoryReport(_ report: String) {
        let directory = TitleDirectoryReport(report)
        if titleSSHIdentity != nil, titleSSHReportedHost == nil,
           let directory, directory.host.caseInsensitiveCompare(host ?? "") != .orderedSame {
            titleSSHReportedHost = directory.host
        }
        titleDirectoryReport = directory
        if let session = SSHSessionManager.shared.session(for: id) {
            remoteDirectoryReport = SFTPDirectoryReport(sessionID: session.id, url: report)
        }
    }
}

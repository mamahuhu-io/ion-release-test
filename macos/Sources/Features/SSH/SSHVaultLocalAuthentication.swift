import Foundation
#if os(macOS)
import AppKit
#endif
import LocalAuthentication
import Security

/// No system password or biometric data enters the vault or its configuration.
enum SSHVaultLocalAuthentication {
    static func error(_ status: OSStatus) -> Error {
        if status == errSecUserCanceled { return CancellationError() }
        return SSHCatalogError.invalid(L10n.tr("Local authentication is unavailable (Keychain \(status)). Use your vault password. If this persists, check this app's signing and enable local unlock again."))
    }
    static func authorize(_ context: LAContext) async throws {
        #if os(iOS) && DEBUG
        MobileVaultUnlockTrace.record("policy.availability.begin")
        #endif
        var failure: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &failure) else {
            throw failure ?? NSError(domain: LAError.errorDomain, code: LAError.biometryNotAvailable.rawValue)
        }
        #if os(iOS) && DEBUG
        MobileVaultUnlockTrace.record("policy.evaluate.begin")
        #endif
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: context.localizedReason) { success, error in
                #if os(iOS) && DEBUG
                MobileVaultUnlockTrace.record(success ? "policy.callback.success" : "policy.callback.failure")
                #endif
                if success { continuation.resume() } else if let error, isCancellation(error) { continuation.resume(throwing: CancellationError()) } else { continuation.resume(throwing: error ?? SSHVaultError.locked) }
            }
        }
    }
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let value = error as NSError
        return value.domain == LAError.errorDomain && [LAError.userCancel.rawValue, LAError.appCancel.rawValue, LAError.systemCancel.rawValue].contains(value.code)
    }
}

#if os(macOS)
/// One authentication task per vault; callers keep their own connection cancellation.
@MainActor
final class SSHVaultUnlockCoordinator {
    static let shared = SSHVaultUnlockCoordinator()
    private enum PromptAction: Error { case retry }
    typealias Password = (String?) async throws -> String
    private struct Pending { let id: UUID; let vault: SSHVault; let task: Task<Void, Error>; var users: Set<UUID> }
    private var pending: [ObjectIdentifier: Pending] = [:]

    func unlock(_ vault: SSHVault, reason: String, password: Password? = nil,
                system: ((SSHVault) async throws -> Void)? = nil) async throws {
        try Task.checkCancellation()
        guard vault.exists, !vault.unlocked else { return }
        let key = ObjectIdentifier(vault), user = UUID()
        let request: Pending
        if var current = pending[key] {
            current.users.insert(user); pending[key] = current; request = current
        } else {
            let token = vault.generation
            let task = Task { @MainActor in
                while true {
                    try Task.checkCancellation()
                    guard vault.generation == token else { throw CancellationError() }
                    var failure: String?
                    if vault.localUnlockEnabled {
                        do {
                            if let system { try await system(vault) } else { try await vault.unlockUsingLocalAuthentication(reason: reason) }
                            guard vault.unlocked, vault.generation == token else { throw CancellationError() }
                            return
                        } catch {
                            if SSHVaultLocalAuthentication.isCancellation(error) { throw CancellationError() }
                            failure = error.localizedDescription
                        }
                    }
                    try Task.checkCancellation()
                    let secret: String
                    do { secret = try await (password ?? Self.passwordPrompt)(failure) } catch PromptAction.retry { continue }
                    try Task.checkCancellation()
                    guard vault.generation == token else { throw CancellationError() }
                    try await vault.unlock(password: secret)
                    return
                }
            }
            request = Pending(id: UUID(), vault: vault, task: task, users: [user]); pending[key] = request
            vault.onLock(request.id) { task.cancel() }
        }
        defer { release(key, user: user, id: request.id) }
        try await withTaskCancellationHandler {
            try await request.task.value
            try Task.checkCancellation()
        } onCancel: {
            Task { @MainActor in self.release(key, user: user, id: request.id) }
        }
    }
    private func release(_ key: ObjectIdentifier, user: UUID, id: UUID) {
        guard var request = pending[key], request.id == id else { return }
        request.users.remove(user)
        if request.users.isEmpty { request.vault.removeLockHandler(request.id); request.task.cancel(); pending.removeValue(forKey: key) } else { pending[key] = request }
    }
    private static func passwordPrompt(_ failure: String?) async throws -> String {
        let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window)
        alert.messageText = L10n.tr("Unlock SSH Vault")
        alert.informativeText = (failure.map { $0 + "\n\n" } ?? "") + L10n.tr("Enter your vault password to continue this connection. This is not your SSH login or Mac password.")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = L10n.tr("Vault password")
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.tr("Unlock and Continue")); alert.addButton(withTitle: L10n.tr("Cancel"))
        if failure != nil { alert.addButton(withTitle: L10n.tr("Retry System Authentication")) }
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        defer { field.stringValue = "" }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let response: NSApplication.ModalResponse
            if let parent = NSApp.keyWindow ?? NSApp.mainWindow {
                response = await withCheckedContinuation { continuation in
                    alert.beginSheetModal(for: parent) { continuation.resume(returning: $0) }
                }
            } else {
                response = alert.runModal()
            }
            if response == .alertThirdButtonReturn { throw PromptAction.retry }
            guard response == .alertFirstButtonReturn else { throw CancellationError() }
            try Task.checkCancellation()
            return field.stringValue
        } onCancel: {
            DispatchQueue.main.async {
                if let parent = alert.window.sheetParent {
                    parent.endSheet(alert.window, returnCode: .abort)
                } else if NSApp.modalWindow == alert.window { NSApp.abortModal(); alert.window.orderOut(nil) }
            }
        }
    }
}

#endif

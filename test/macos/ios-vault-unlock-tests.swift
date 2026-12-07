import Foundation

@main struct MobileVaultUnlockTests {
  @MainActor static func main() async throws {
    var unlocked = false
    var systemCalls = 0
    var passwordCalls = 0
    var recoverCalls = 0
    var systemFailure: Error?
    let controller = MobileVaultUnlock(
      system: {
        systemCalls += 1
        if let systemFailure { throw systemFailure }
        unlocked = true
      },
      password: { value in
        passwordCalls += 1
        guard value == "test-vault-password" else { throw TestError.wrongPassword }
        unlocked = true
      },
      recovery: { key, password in
        guard key == "test-recovery", password.count >= 12 else { throw TestError.wrongPassword }
        recoverCalls += 1
        unlocked = true
      }, isUnlocked: { unlocked })
    func check(_ condition: Bool, _ message: String) throws {
      if !condition { throw NSError(domain: message, code: 1) }
    }
    await controller.start()?.value
    try check(controller.succeeded && systemCalls == 1 && passwordCalls == 0, "system-first")
    controller.cancel()
    unlocked = false
    systemFailure = CancellationError()
    await controller.start()?.value
    try check(
      !controller.succeeded && controller.message != nil && !controller.busy, "cancel-no-success")
    await controller.start(password: "wrong")?.value
    try check(!controller.succeeded && passwordCalls == 1, "wrong-password-retains-flow")
    await controller.start(password: "test-vault-password")?.value
    try check(controller.succeeded && passwordCalls == 2, "password-fallback")
    controller.cancel()
    unlocked = false
    await controller.start(password: "test-recovery", newPassword: "replacement-password")?.value
    try check(controller.succeeded && recoverCalls == 1, "recovery")

    var continuation: CheckedContinuation<Void, Never>?
    let delayed = MobileVaultUnlock(
      system: {
        await withCheckedContinuation { continuation = $0 }
        unlocked = true  // Deliberately emulate an API that returns after task cancellation.
      }, password: { _ in }, recovery: { _, _ in }, isUnlocked: { unlocked })
    unlocked = false
    let first = delayed.start()
    let duplicate = delayed.start()
    try check(duplicate == nil, "duplicate-ignored")
    while continuation == nil { await Task.yield() }
    delayed.cancel()
    continuation?.resume()
    await first?.value
    try check(
      !delayed.succeeded && !delayed.busy && delayed.message == nil, "late-completion-ignored")
    let stillLocked = MobileVaultUnlock(
      system: {}, password: { _ in }, recovery: { _, _ in }, isUnlocked: { false })
    await stillLocked.start()?.value
    try check(!stillLocked.succeeded, "must-actually-unlock")

    var hung: CheckedContinuation<Void, Never>?
    let bounded = MobileVaultUnlock(
      system: { await withCheckedContinuation { hung = $0 } },
      password: { value in
        guard value == "test-vault-password" else { throw TestError.wrongPassword }
        unlocked = true
      }, recovery: { _, _ in }, isUnlocked: { unlocked }, systemTimeout: .milliseconds(15))
    unlocked = false
    let expired = bounded.start()
    while hung == nil { await Task.yield() }
    try await Task.sleep(for: .milliseconds(60))
    try check(
      !bounded.busy && !bounded.succeeded && bounded.message != nil,
      "hung-system-authentication-times-out")
    await bounded.start(password: "test-vault-password")?.value
    try check(bounded.succeeded, "password-after-timeout")
    hung?.resume()
    await expired?.value
    try check(
      bounded.succeeded && bounded.message == nil,
      "late-system-result-cannot-replace-password-result")

    bounded.cancel()
    unlocked = false
    hung = nil
    let interrupted = bounded.start()
    while hung == nil { await Task.yield() }
    bounded.cancel()  // Switching to password must not wait for the system callback.
    await bounded.start(password: "test-vault-password")?.value
    try check(bounded.succeeded, "password-switch-during-pending-authentication")
    hung?.resume()
    await interrupted?.value
    try check(bounded.succeeded, "cancelled-system-cannot-overwrite-password-success")

    unlocked = false
    let slowPassword = MobileVaultUnlock(
      system: {},
      password: { _ in
        try await Task.sleep(for: .milliseconds(60))
        unlocked = true
      }, recovery: { _, _ in }, isUnlocked: { unlocked }, systemTimeout: .milliseconds(5))
    await slowPassword.start(password: "test-vault-password")?.value
    try check(slowPassword.succeeded, "system-timeout-does-not-cancel-password-work")
    print(
      "PASS: 14 unlock controller scenarios including hung authentication, timeout, immediate password fallback and stale results"
    )
  }
  enum TestError: Error { case wrongPassword }
}

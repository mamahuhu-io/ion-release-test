#if os(iOS) || ION_MOBILE_TESTS
  import Foundation
  import Combine
  import LocalAuthentication

  /// Opt-in local development diagnostics. Events never contain secrets or host data.
  enum MobileVaultUnlockTrace {
    static func record(_ event: String) {
      #if os(iOS) && DEBUG
        guard ProcessInfo.processInfo.environment["ION_UNLOCK_TRACE"] == "1" else { return }
        let line = "ION_UNLOCK \(Date().timeIntervalSince1970) \(event)\n"
        FileHandle.standardError.write(Data(line.utf8))
      #endif
    }
  }

  /// One cancellable authentication attempt. UI completion never depends on cloud availability.
  @MainActor final class MobileVaultUnlock: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var succeeded = false
    @Published private(set) var message: String?
    private var task: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private let systemTimeout: Duration
    private var attempt = UUID()
    private let system: () async throws -> Void
    private let password: (String) async throws -> Void
    private let recovery: (String, String) async throws -> Void
    private let isUnlocked: () -> Bool

    init(
      system: @escaping () async throws -> Void,
      password: @escaping (String) async throws -> Void,
      recovery: @escaping (String, String) async throws -> Void,
      isUnlocked: @escaping () -> Bool,
      systemTimeout: Duration = .seconds(30)
    ) {
      self.system = system
      self.password = password
      self.recovery = recovery
      self.isUnlocked = isUnlocked
      self.systemTimeout = systemTimeout
    }

    @discardableResult func start(password secret: String? = nil, newPassword: String? = nil)
      -> Task<Void, Never>?
    {
      guard !busy, !succeeded else { return nil }
      MobileVaultUnlockTrace.record(
        secret == nil ? "controller.start.system" : "controller.start.password")
      let token = UUID()
      attempt = token
      busy = true
      message = nil
      task = Task { [weak self] in
        guard let self else { return }
        MobileVaultUnlockTrace.record("controller.task.enter")
        do {
          if let secret, let newPassword {
            try await self.recovery(secret, newPassword)
          } else if let secret {
            try await self.password(secret)
          } else {
            try await self.system()
          }
          try Task.checkCancellation()
          guard self.attempt == token else { return }
          guard self.isUnlocked() else { throw CancellationError() }
          self.succeeded = true
          MobileVaultUnlockTrace.record("controller.success")
        } catch {
          MobileVaultUnlockTrace.record("controller.failure")
          guard self.attempt == token else { return }
          let value = error as NSError
          let cancelled =
            error is CancellationError
            || (value.domain == LAError.errorDomain
              && [
                LAError.userCancel.rawValue, LAError.appCancel.rawValue,
                LAError.systemCancel.rawValue,
              ].contains(value.code))
          self.message = cancelled ? L10n.tr("已取消解锁。可以重试或使用库密码。") : error.localizedDescription
        }
        guard self.attempt == token else { return }
        self.timeoutTask?.cancel()
        self.timeoutTask = nil
        self.busy = false
        self.task = nil
      }
      if secret == nil {
        timeoutTask = Task { [weak self, systemTimeout] in
          MobileVaultUnlockTrace.record("controller.watchdog.sleep")
          do { try await Task.sleep(for: systemTimeout) } catch { return }
          MobileVaultUnlockTrace.record("controller.watchdog.awake")
          guard let self, self.attempt == token, self.busy else { return }
          self.cancel()
          self.message = L10n.tr(
            "System authentication timed out. Retry or use your vault password.")
        }
      }
      return task
    }

    func cancel() {
      MobileVaultUnlockTrace.record("controller.cancel")
      attempt = UUID()
      task?.cancel()
      task = nil
      timeoutTask?.cancel()
      timeoutTask = nil
      busy = false
      succeeded = false
      message = nil
    }
  }
#endif

#if os(iOS)
  import SwiftUI
  import UIKit

  /// SwiftUI's task can run while its sheet is still being presented. A system
  /// authentication prompt needs the completed UIKit presentation instead.
  private struct MobileUnlockPresentation: UIViewControllerRepresentable {
    let onReady: () -> Void

    func makeUIViewController(context: Context) -> MobileUnlockPresentationController {
      let controller = MobileUnlockPresentationController()
      controller.onReady = onReady
      return controller
    }

    func updateUIViewController(_ controller: MobileUnlockPresentationController, context: Context)
    {
      controller.onReady = onReady
    }
  }

  private final class MobileUnlockPresentationController: UIViewController {
    var onReady: (() -> Void)?

    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      // Complete the enclosing sheet transition before asking iOS for another UI.
      if let coordinator = transitionCoordinator {
        let registered = coordinator.animate(alongsideTransition: nil) { [weak self] transition in
          guard !transition.isCancelled else { return }
          self?.markReady()
        }
        if !registered {
          DispatchQueue.main.async { [weak self] in self?.markReady() }
        }
      } else {
        DispatchQueue.main.async { [weak self] in self?.markReady() }
      }
    }

    private func markReady() {
      guard viewIfLoaded?.window != nil else { return }
      MobileVaultUnlockTrace.record("presentation.complete")
      onReady?()
    }
  }

  private struct MobileVaultUnlockSheet: ViewModifier {
    @ObservedObject var store: MobileHostStore
    @Binding var presented: Bool
    let completion: (Bool) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var succeeded = false

    func body(content: Content) -> some View {
      content.sheet(
        isPresented: $presented,
        onDismiss: {
          let accepted = succeeded && store.vault.unlocked && phase != .background
          succeeded = false
          completion(accepted)
        },
        content: {
          MobileVaultUnlockView(store: store) {
            succeeded = true
            presented = false
          }
        })
    }
  }

  extension View {
    func mobileVaultUnlock(
      store: MobileHostStore, presented: Binding<Bool>,
      completion: @escaping (Bool) -> Void = { _ in }
    ) -> some View {
      modifier(MobileVaultUnlockSheet(store: store, presented: presented, completion: completion))
    }
  }

  private struct MobileVaultUnlockView: View {
    @ObservedObject var store: MobileHostStore
    let onUnlocked: () -> Void
    @StateObject private var unlock: MobileVaultUnlock
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var password = ""
    @State private var confirmation = ""
    @State private var recovering = false
    @State private var passwordMode = false
    @State private var localUnlockEnabled = false
    @State private var began = false
    @State private var presentationReady = false
    @FocusState private var passwordFocused: Bool

    init(store: MobileHostStore, onUnlocked: @escaping () -> Void) {
      self.store = store
      self.onUnlocked = onUnlocked
      _unlock = StateObject(
        wrappedValue: MobileVaultUnlock(
          system: {
            try await store.vault.unlockUsingLocalAuthentication(
              reason: L10n.tr("解锁 Ion SSH 配置库以继续操作"))
          }, password: { try await store.vault.unlock(password: $0) },
          recovery: { try await store.vault.recover(recovery: $0, newPassword: $1) },
          isUnlocked: { store.vault.unlocked }))
    }

    var body: some View {
      NavigationStack {
        Form {
          Section {
            Label(L10n.tr("解锁 SSH 配置库"), systemImage: "lock.fill")
            Text(L10n.tr("解锁后继续刚才的操作。库密码不是服务器登录密码，也不是 Apple Account 密码。"))
              .font(.footnote).foregroundStyle(.secondary)
          }
          if recovering {
            Section(L10n.tr("使用恢复密钥")) {
              SecureField(L10n.tr("恢复密钥"), text: $password)
                .textContentType(.none).autocorrectionDisabled()
              SecureField(L10n.tr("新的库密码（至少 12 个字符）"), text: $confirmation)
              Text(L10n.tr("恢复会更改库密码；其他设备后续需要使用新密码解锁。"))
                .font(.footnote)
              Button(L10n.tr("恢复并继续")) { submit() }
                .disabled(password.isEmpty || confirmation.count < 12 || unlock.busy)
              Button(L10n.tr("返回普通解锁")) { changeMode(recovery: false) }
            }
          } else {
            if localUnlockEnabled {
              Section {
                Button(L10n.tr("使用 Face ID 或设备认证")) {
                  passwordFocused = false
                  unlock.start()
                }.disabled(unlock.busy)
                if !passwordMode {
                  Button(L10n.tr("使用库密码")) {
                    unlock.cancel()
                    passwordMode = true
                    passwordFocused = true
                  }
                }
              }
            }
            if passwordMode || !localUnlockEnabled {
              Section(L10n.tr("库密码")) {
                SecureField(L10n.tr("输入库密码"), text: $password)
                  .focused($passwordFocused).submitLabel(.go)
                  .onSubmit { submit() }
                  .disabled(unlock.busy)
                Button(L10n.tr("解锁并继续")) { submit() }
                  .disabled(password.isEmpty || unlock.busy)
              }
            }
            Section {
              Button(L10n.tr("忘记库密码？使用恢复密钥")) { changeMode(recovery: true) }
                .disabled(unlock.busy)
            }
          }
          if unlock.busy { ProgressView(L10n.tr("正在解锁…")) }
          if let message = unlock.message {
            Text(message).foregroundStyle(.secondary).accessibilityIdentifier(
              "vault-unlock-message")
          }
        }
        .navigationTitle(L10n.tr("解锁"))
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(L10n.tr("取消")) {
              unlock.cancel()
              clearSecrets()
              dismiss()
            }
          }
        }
      }
      .background(MobileUnlockPresentation { presentationReady = true }.allowsHitTesting(false))
      .task(id: presentationReady && phase == .active) {
        MobileVaultUnlockTrace.record("unlock.task.\(phase)")
        guard presentationReady, phase == .active, !began else { return }
        began = true
        if store.vault.unlocked {
          onUnlocked()
        } else {
          // Probe once before authentication, never during SwiftUI rendering.
          MobileVaultUnlockTrace.record("unlock.availability.begin")
          localUnlockEnabled = store.vault.localUnlockEnabled
          MobileVaultUnlockTrace.record(
            localUnlockEnabled ? "unlock.availability.enabled" : "unlock.availability.disabled")
          if localUnlockEnabled {
            unlock.start()
          } else {
            passwordFocused = true
          }
        }
      }
      .onChange(of: unlock.succeeded) { _, success in
        guard success, store.vault.unlocked, phase != .background else { return }
        clearSecrets()
        store.reloadVault()
        store.cloud.schedule()
        onUnlocked()
      }
      .onChange(of: phase) { _, value in
        if value == .background {
          unlock.cancel()
          clearSecrets()
          dismiss()
        }
      }
      .onDisappear {
        MobileVaultUnlockTrace.record("unlock.disappear")
        unlock.cancel()
        clearSecrets()
      }
    }

    private func clearSecrets() {
      password = ""
      confirmation = ""
    }
    private func changeMode(recovery: Bool) {
      clearSecrets()
      recovering = recovery
      passwordMode = true
      passwordFocused = !recovery
    }
    private func submit() {
      guard !unlock.busy, !password.isEmpty,
        !recovering || confirmation.count >= 12
      else { return }
      let secret = password
      let newPassword = recovering ? confirmation : nil
      clearSecrets()
      passwordFocused = false
      unlock.start(password: secret, newPassword: newPassword)
    }
  }
#endif

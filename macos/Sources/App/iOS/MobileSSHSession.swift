#if os(iOS)
  import Foundation
  import Combine
  import Citadel
  import NIOCore
  import NIOSSH
  import Crypto
  import GhosttyKit

  private final class MobileHostKeyValidator: NIOSSHClientServerAuthenticationDelegate,
    @unchecked Sendable {
    weak var session: MobileSSHSession?
    init(_ session: MobileSSHSession) { self.session = session }
    func validateHostKey(
      hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>
    ) {
      let encoded = String(openSSHPublicKey: hostKey)
      Task { @MainActor [weak session] in
        guard let session else {
          validationCompletePromise.fail(CancellationError())
          return
        }
        session.checkHostKey(encoded, promise: validationCompletePromise)
      }
    }
  }

  @MainActor final class MobileSSHSession: ObservableObject {
    struct TrustRequest: Identifiable {
      let id = UUID()
      let fingerprint: String
      let key: String
    }
    #if ION_MOBILE_VALIDATION
      var validationOutput: ((Data) -> Void)?
    #endif
    let host: MobileHost
    @Published private(set) var state: MobileConnectionState = .preparing
    var status: String { state.title }
    @Published var error: String?
    @Published var trust: TrustRequest?
    @Published private(set) var fontSize = MobileTerminalSettings.load().fontSize
    @Published private(set) var searchMatches = "0 / 0"
    private var searchSubscriptions: Set<AnyCancellable> = []
    private var trustDecision: CheckedContinuation<Bool, Never>?
    private var pendingTrust: TrustRequest?
    private var trustTimeout: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private var client: SSHClient?
    private var writer: TTYStdinWriter?
    private var inputContinuation: AsyncStream<Data>.Continuation?
    private var inputTask: Task<Void, Never>?
    private weak var terminal: Ghostty.SurfaceView?
    private var ended = false
    private var outputFinished = false
    private var columns = 80
    private var rows = 24

    init(host: MobileHost) { self.host = host }

    func attach(_ terminal: Ghostty.SurfaceView, password: String, passphrase: String) {
      guard task == nil, !ended else { return }
      self.terminal = terminal
      terminal.$searchTotal.combineLatest(terminal.$searchSelected).sink { [weak self] total, selected in
        self?.searchMatches = "\(selected.map { $0 + 1 } ?? 0) / \(total ?? 0)"
      }.store(in: &searchSubscriptions)
      fontSize = MobileTerminalSettings.load().fontSize
      terminal.externalWrite = { [weak self] data in self?.send(data) }
      terminal.externalResize = { [weak self] cols, rows in self?.resize(cols, rows) }
      if let size = terminal.surfaceSize {
        columns = max(1, Int(size.columns))
        rows = max(1, Int(size.rows))
      }
      task = Task { [weak self] in
        guard let self else { return }
        do {
          try host.validate()
          if let issue = host.connectionIssue { throw MobileError.message(issue) }
          state = .connecting("\(host.hostname):\(host.port)")
          let authentication: SSHAuthenticationMethod
          switch host.authentication {
          case "ed25519", "rsa":
            guard let key = try MobileSecrets.read(host.credentialAccount + ".key") else {
              throw MobileError.message(L10n.tr("请先编辑主机并导入本机私钥。"))
            }
            let imported = try MobilePrivateKey.inspect(
              Data(key.utf8), authentication: host.authentication)
            authentication = try MobileSSHAuthentication.privateKey(
              imported, username: host.username, passphrase: passphrase)
          default:
            authentication = .passwordBased(username: host.username, password: password)
          }
          let connected = try await connectWithTrust(authentication)
          guard !ended, !Task.isCancelled else {
            try? await connected.close()
            return
          }
          client = connected
          try await connected.withPTY(
            .init(
              wantReply: true, term: "xterm-256color",
              terminalCharacterWidth: columns, terminalRowHeight: rows,
              terminalPixelWidth: 0, terminalPixelHeight: 0, terminalModes: .init([:]))
          ) { [weak self] output, writer in
            guard let self else { return }
            await self.ready(writer)
            for try await chunk in output {
              try Task.checkCancellation()
              let data: Data
              switch chunk {
              case .stdout(let buffer), .stderr(let buffer): data = Data(buffer.readableBytesView)
              }
              await self.receive(data)
            }
            await self.finishOutput()
          }
          state = .ended
          await cleanup()
        } catch {
          if !ended {
            if outputFinished, let channelError = error as? ChannelError,
              channelError == .alreadyClosed || channelError == .ioOnClosedChannel
                || channelError == .eof {
              state = .ended
            } else {
              self.error = error.localizedDescription
              state = .failed
            }
          }
          await cleanup()
        }
      }
    }

    func changeFontSize(by delta: Double) {
      let next = fontSize + delta
      guard MobileTerminalSettings.fontSizeRange.contains(next),
        let surface = terminal?.surface
      else { return }
      let action = "set_font_size:\(next)"
      if action.withCString({ ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }) {
        fontSize = next
      }
    }

    func search(_ text: String) {
      guard text.utf8.count <= 1024 else { return }
      action(text.isEmpty ? "end_search" : "search:" + text)
    }
    func navigateSearch(previous: Bool) { action(previous ? "navigate_search:previous" : "navigate_search:next") }
    func textSnapshot() -> String {
      guard let surface = terminal?.surface else { return "" }
      var value = ghostty_text_s()
      let selection = ghostty_selection_s(
        top_left: .init(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
        bottom_right: .init(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0), rectangle: false)
      guard ghostty_surface_read_text(surface, selection, &value) else { return "" }
      defer { ghostty_surface_free_text(surface, &value) }
      guard value.text_len <= 16 * 1024 * 1024, let text = value.text else { return "" }
      return String(cString: text)
    }
    private func action(_ text: String) {
      guard let surface = terminal?.surface else { return }
      _ = text.withCString { ghostty_surface_binding_action(surface, $0, UInt(text.utf8.count)) }
    }

    private func finishOutput() { outputFinished = true }

    private func ready(_ writer: TTYStdinWriter) {
      guard !ended else { return }
      self.writer = writer
      state = .connected
      let stream = AsyncStream<Data>(bufferingPolicy: .bufferingOldest(256)) {
        inputContinuation = $0
      }
      inputTask = Task { [weak self] in
        do {
          for await data in stream { try await writer.write(ByteBuffer(bytes: data)) }
        } catch {
          guard let self, !self.ended else { return }
          self.error = L10n.tr("发送失败：\(error.localizedDescription)")
          self.disconnect()
        }
      }
      resize(columns, rows)
    }
    private func send(_ data: Data) {
      guard let inputContinuation else { return }
      if case .dropped = inputContinuation.yield(data) {
        error = L10n.tr("输入缓冲已满，连接已停止，避免丢失命令字符。")
        disconnect()
      }
    }
    private func receive(_ data: Data) {
      guard !ended, let surface = terminal?.surface else { return }
      #if ION_MOBILE_VALIDATION
        validationOutput?(data)
      #endif
      data.withUnsafeBytes { bytes in
        guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return }
        ghostty_surface_feed(surface, base, bytes.count)
      }
    }
    private func resize(_ columns: Int, _ rows: Int) {
      self.columns = max(1, columns)
      self.rows = max(1, rows)
      guard let writer else { return }
      Task { [weak self] in
        do {
          try await writer.changeSize(
            cols: max(1, columns), rows: max(1, rows), pixelWidth: 0, pixelHeight: 0)
        } catch {
          if self?.ended == false { self?.error = L10n.tr("终端尺寸更新失败：\(error.localizedDescription)") }
        }
      }
    }
    func checkHostKey(_ key: String, promise: EventLoopPromise<Void>) {
      guard !ended else {
        promise.fail(CancellationError())
        return
      }
      do {
        let account = "known-host." + host.endpoint
        if let known = try MobileSecrets.read(account) {
          guard known == key else {
            throw MobileError.message(L10n.tr("服务器主机密钥已变化，连接已阻止。请独立核实服务器身份，再到设置中管理信任记录。"))
          }
          promise.succeed(())
          return
        }
        let parts = key.split(separator: " ")
        guard parts.count >= 2, let raw = Data(base64Encoded: String(parts[1])) else {
          throw MobileError.message(L10n.tr("服务器返回的主机公钥格式无效。"))
        }
        let digest = Data(SHA256.hash(data: raw)).base64EncodedString().replacingOccurrences(
          of: "=", with: "")
        // End this handshake before asking the user. Citadel's handshake timer
        // must not limit the time available to independently verify a fingerprint.
        pendingTrust = .init(fingerprint: "SHA256:" + digest, key: key)
        promise.fail(MobileError.message(L10n.tr("需要确认服务器身份。")))
      } catch {
        self.error = error.localizedDescription
        promise.fail(error)
      }
    }
    private func connectWithTrust(_ authentication: SSHAuthenticationMethod) async throws
      -> SSHClient {
      for attempt in 0..<2 {
        do {
          return try await SSHClient.connect(
            host: host.hostname, port: host.port, authenticationMethod: authentication,
            hostKeyValidator: .custom(MobileHostKeyValidator(self)),
            reconnect: .never, connectTimeout: .seconds(20))
        } catch {
          guard attempt == 0, !ended, !Task.isCancelled, let request = pendingTrust else {
            throw error
          }
          pendingTrust = nil
          state = .waitingForTrust
          let accepted = await withCheckedContinuation { continuation in
            trustDecision = continuation
            trust = request
            trustTimeout = Task { [weak self] in
              try? await Task.sleep(for: .seconds(120))
              guard !Task.isCancelled else { return }
              self?.resolveTrust(false)
            }
          }
          guard accepted, !ended, !Task.isCancelled else { throw CancellationError() }
          state = .connecting("\(host.hostname):\(host.port)")
        }
      }
      throw MobileError.message(L10n.tr("服务器身份确认失败。"))
    }
    func resolveTrust(_ accepted: Bool) {
      let request = trust
      let decision = trustDecision
      trust = nil
      trustDecision = nil
      trustTimeout?.cancel()
      trustTimeout = nil
      guard let decision else { return }
      do {
        guard accepted, !ended, let request else {
          decision.resume(returning: false)
          return
        }
        try MobileSecrets.write(request.key, account: "known-host." + host.endpoint)
        decision.resume(returning: true)
      } catch {
        self.error = error.localizedDescription
        decision.resume(returning: false)
      }
    }
    func hideKeyboard() { _ = terminal?.resignFirstResponder() }
    func focusKeyboard() { _ = terminal?.becomeFirstResponder() }

    func disconnect() {
      guard !ended else { return }
      ended = true
      searchSubscriptions.removeAll()
      state = .disconnected
      resolveTrust(false)
      inputContinuation?.finish()
      inputContinuation = nil
      inputTask?.cancel()
      task?.cancel()
      let client = client
      self.client = nil
      writer = nil
      terminal?.externalWrite = nil
      terminal?.externalResize = nil
      Task { try? await client?.close() }
    }
    private func cleanup() async {
      resolveTrust(false)
      inputContinuation?.finish()
      inputContinuation = nil
      inputTask?.cancel()
      writer = nil
      let client = client
      self.client = nil
      try? await client?.close()
    }
  }
#endif

#if DEBUG && ION_MOBILE_VALIDATION
  import SwiftUI
  import GhosttyKit
  import NIOSSH

  /// Compiled only for the separate local validation app; absent from normal builds.
  struct MobileSSHValidationView: View {
    @EnvironmentObject private var app: Ghostty.App
    @State private var started = false
    @State private var message = "验证准备中"
    var body: some View {
      ScrollView { Text(message).font(.caption.monospaced()).padding() }
        .task {
          guard !started else { return }
          started = true
          message = await MobileSSHValidation.run(app)
        }
    }
  }

  @MainActor private enum MobileSSHValidation {
    struct Entry: Codable {
      let name: String
      let passed: Bool
      let detail: String
    }
    struct Report: Codable {
      var complete = false
      var entries: [Entry] = []
    }
    static func require(_ value: Bool, _ message: String) throws {
      if !value { throw MobileError.message(message) }
    }
    static func run(_ app: Ghostty.App) async -> String {
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let fixture = documents.appendingPathComponent("Fixture")
      let destination = documents.appendingPathComponent("private-key-results.json")
      var report = Report()
      func checkpoint() {
        try? JSONEncoder().encode(report).write(to: destination, options: .atomic)
      }
      func test(_ name: String, _ operation: () async throws -> Void) async {
        do {
          try await operation()
          report.entries.append(.init(name: name, passed: true, detail: "passed"))
        } catch {
          report.entries.append(
            .init(name: name, passed: false, detail: error.localizedDescription))
        }
        checkpoint()
      }
      checkpoint()
      guard Bundle.main.bundleIdentifier == "io.mamahuhu.ion.ios.validation", let pointer = app.app
      else {
        report.entries.append(
          .init(
            name: "isolation", passed: false,
            detail: "Dedicated validation bundle and terminal core required"))
        report.complete = true
        checkpoint()
        return "验证应用隔离检查失败"
      }
      await test("mobile-terminal-appearance") {
        try verifyAppearance(app, pointer: pointer)
      }
      let environment = ProcessInfo.processInfo.environment
      let fixtureHost = environment["ION_VALIDATION_HOST"] ?? "127.0.0.1"
      let port = Int(environment["ION_VALIDATION_PORT"] ?? "") ?? 22450
      var host = MobileHost()
      host.hostname = fixtureHost
      host.port = port
      host.username = "ion-test"
      let storeURL = documents.appendingPathComponent("validation-hosts.json")
      let store = MobileHostStore(url: storeURL)
      do {
        let publicText = try String(
          contentsOf: fixture.appendingPathComponent("host.pub"), encoding: .utf8)
        let publicKey = try NIOSSHPublicKey(openSSHPublicKey: publicText)
        try MobileSecrets.write(
          String(openSSHPublicKey: publicKey), account: "known-host." + host.endpoint)
      } catch {
        report.entries.append(
          .init(name: "fixture-host-key", passed: false, detail: error.localizedDescription))
      }
      for (file, type, encrypted) in [
        ("client", "ed25519", false), ("client-encrypted", "ed25519", true),
        ("rsa", "rsa", false), ("rsa-encrypted", "rsa", true),
      ] {
        host = MobileHost()
        host.hostname = fixtureHost
        host.port = port
        host.username = "ion-test"
        host.authentication = type
        host.name = file
        let current = host
        await test("file-import-" + file) {
          let key = try MobileSSHAuthentication.importedFile(
            fixture.appendingPathComponent(file), authentication: type)
          try require(key.encrypted == encrypted, "Encryption metadata mismatch")
          try store.saveConnection(current, password: nil, key: key.text, importedKey: true)
          try require(
            try MobileSecrets.read(current.credentialAccount + ".key") == key.text,
            "Keychain import mismatch")
          let reloaded = MobileHostStore(url: storeURL)
          try require(reloaded.hosts.contains(current), "Host identity lost after reload")
        }
        if encrypted {
          for phrase in ["", "incorrect-passphrase"] {
            await test("reject-passphrase-" + file + (phrase.isEmpty ? "-missing" : "-wrong")) {
              let key = try MobileSSHAuthentication.importedFile(
                fixture.appendingPathComponent(file), authentication: type)
              do {
                _ = try MobileSSHAuthentication.privateKey(
                  key, username: current.username, passphrase: phrase)
              } catch { return }
              throw MobileError.message("Invalid passphrase accepted")
            }
          }
        }
        await test("ssh-auth-and-terminal-" + file) {
          let view = Ghostty.SurfaceView(pointer, externalIO: true)
          let session = MobileSSHSession(host: current)
          var output = Data()
          session.validationOutput = { output.append($0) }
          defer { session.disconnect() }
          session.attach(view, password: "", passphrase: encrypted ? "ion-test-passphrase" : "")
          let deadline = Date().addingTimeInterval(25)
          while session.state != .connected, session.error == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
          }
          try require(session.state == .connected, session.error ?? "Authentication timed out")
          guard let surface = view.surface else {
            throw MobileError.message("Terminal surface missing")
          }
          let initialSize = view.surfaceSize
          view.sizeDidChange(CGSize(width: 480, height: 320))
          guard let size = view.surfaceSize, size.columns > 0, size.rows > 0 else {
            throw MobileError.message("Resized terminal dimensions unavailable")
          }
          try require(
            initialSize?.columns != size.columns || initialSize?.rows != size.rows,
            "Terminal dimensions did not change")
          func send(_ command: String) {
            command.withCString { ghostty_surface_text(surface, $0, UInt(command.utf8.count)) }
            view.insertText("\n")
          }
          func outputContainsLine(_ line: String) -> Bool {
            String(bytes: output, encoding: .utf8)?
              .split(whereSeparator: \.isNewline).contains { $0 == line } ?? false
          }
          @MainActor func verifyRemoteSize(_ size: ghostty_surface_size_s) async throws {
            output.removeAll()
            let expectedSize = "\(size.rows) \(size.columns)"
            let resizeDeadline = Date().addingTimeInterval(10)
            while !outputContainsLine(expectedSize), session.error == nil, Date() < resizeDeadline {
              send("stty size")
              try await Task.sleep(for: .milliseconds(300))
            }
            try require(outputContainsLine(expectedSize), "Remote PTY did not receive terminal resize")
          }
          try await verifyRemoteSize(size)
          session.changeFontSize(by: 1)
          guard let enlarged = view.surfaceSize else {
            throw MobileError.message("Zoomed terminal dimensions unavailable")
          }
          try require(enlarged.columns < size.columns, "Larger font did not reduce the number of columns")
          try await verifyRemoteSize(enlarged)
          session.changeFontSize(by: -1)
          try require(view.surfaceSize?.columns == size.columns, "Smaller font did not restore the original grid")
          try await verifyRemoteSize(size)
          for viewport in [CGSize(width: 320, height: 192), CGSize(width: 720, height: 260)] {
            view.sizeDidChange(viewport)
            guard let resized = view.surfaceSize else {
              throw MobileError.message("Terminal dimensions unavailable after viewport change")
            }
            try await verifyRemoteSize(resized)
          }
          try require(session.state == .connected, "Appearance or viewport change interrupted the session")
          send("printf '%s%s\\n' __ION_KEY_ PROBE_OK__; exit")
          let exitDeadline = Date().addingTimeInterval(10)
          while session.state != .ended, session.error == nil, Date() < exitDeadline {
            try await Task.sleep(for: .milliseconds(50))
          }
          try require(session.error == nil, session.error ?? "Unexpected SSH failure")
          try require(session.state == .ended, "Remote shell did not exit cleanly")
          try require(
            outputContainsLine("__ION_KEY_PROBE_OK__"),
            "Terminal output missing")
          withExtendedLifetime(view) {}
        }
      }
      await test("reject-mismatched-key-type") {
        do {
          _ = try MobileSSHAuthentication.importedFile(
            fixture.appendingPathComponent("client"), authentication: "rsa")
        } catch { return }
        throw MobileError.message("Mismatched key type accepted")
      }
      for file in ["malformed", "oversized", "missing"] {
        await test("reject-file-" + file) {
          do {
            _ = try MobileSSHAuthentication.importedFile(
              fixture.appendingPathComponent(file), authentication: "ed25519")
          } catch { return }
          throw MobileError.message("Invalid file accepted")
        }
      }
      await test("metadata-failure-restores-keychain") {
        let original = try MobileSSHAuthentication.importedFile(
          fixture.appendingPathComponent("client"), authentication: "ed25519")
        let replacement = try MobileSSHAuthentication.importedFile(
          fixture.appendingPathComponent("client-encrypted"), authentication: "ed25519")
        var value = MobileHost()
        value.hostname = "127.0.0.1"
        value.username = "ion-test"
        value.authentication = "ed25519"
        try MobileSecrets.write(original.text, account: value.credentialAccount + ".key")
        defer { try? MobileSecrets.remove(value.credentialAccount + ".key") }
        let blocker = documents.appendingPathComponent("blocked-parent")
        try Data("blocked".utf8).write(to: blocker)
        let blocked = MobileHostStore(url: blocker.appendingPathComponent("hosts.json"))
        do {
          try blocked.saveConnection(value, password: nil, key: replacement.text, importedKey: true)
        } catch {
          try require(
            try MobileSecrets.read(value.credentialAccount + ".key") == original.text,
            "Old key was lost after failed save")
          return
        }
        throw MobileError.message("Metadata failure was not surfaced")
      }
      await test("changed-endpoint-does-not-inherit-key") {
        guard var value = store.hosts.first else {
          throw MobileError.message("Fixture host missing")
        }
        let previous = value
        let oldKey = try MobileSecrets.read(value.credentialAccount + ".key")
        value.port += 1
        try store.saveConnection(value, password: nil, key: oldKey, importedKey: false)
        try require(
          try MobileSecrets.read(value.credentialAccount + ".key") == nil,
          "New endpoint inherited old key")
        try require(
          try MobileSecrets.read(previous.credentialAccount + ".key") == nil,
          "Old endpoint secret was not removed")
      }
      await test("metadata-does-not-contain-private-keys") {
        let text = try String(contentsOf: storeURL, encoding: .utf8)
        try require(
          !text.contains("PRIVATE KEY") && !text.contains("ion-test-passphrase"),
          "Secrets found in host metadata")
      }
      await test("delete-removes-bound-keys") {
        for value in store.hosts {
          try store.delete(value)
          try require(
            try MobileSecrets.read(value.credentialAccount + ".key") == nil,
            "Deleted host left a bound key")
        }
      }
      report.complete = true
      checkpoint()
      return report.entries.map { "\($0.passed ? "PASS" : "FAIL") \($0.name): \($0.detail)" }
        .joined(separator: "\n")
    }

    private static func verifyAppearance(_ app: Ghostty.App, pointer: ghostty_app_t) throws {
      let defaults = UserDefaults.standard
      let key = "ion.mobile.terminal.v1"
      let saved = defaults.data(forKey: key)
      defer {
        defaults.set(saved, forKey: key)
        _ = app.reloadConfig()
      }
      defaults.removeObject(forKey: key)
      try require(app.reloadConfig(), "Fresh mobile appearance could not be loaded")
      try require(MobileTerminalSettings.load().fontSize == 15, "Fresh settings do not show 15 pt")

      let viewport = CGSize(width: 360, height: 240)
      let terminal = Ghostty.SurfaceView(pointer, externalIO: true)
      terminal.sizeDidChange(viewport)
      let preview = MobileTerminalPreview.PreviewSurface(pointer, externalIO: true)
      preview.apply(.init())
      preview.sizeDidChange(viewport)
      guard let liveSize = terminal.surfaceSize, let previewSize = preview.surfaceSize else {
        throw MobileError.message("Terminal or preview dimensions unavailable")
      }
      try require(!preview.canBecomeFirstResponder, "Preview can take keyboard focus")
      try require(
        liveSize.cell_width_px == previewSize.cell_width_px && liveSize.cell_height_px == previewSize.cell_height_px,
        "Preview and fresh terminal render different cell sizes")
      guard let surface = preview.surface, let unspaced = ghostty_config_new() else {
        throw MobileError.message("Preview or comparison configuration unavailable")
      }
      defer { ghostty_config_free(unspaced) }
      ghostty_config_finalize(unspaced)
      ghostty_surface_update_config(surface, unspaced)
      let action = "set_font_size:15"
      try require(
        action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) },
        "Could not set the comparison font size")
      guard let unspacedSize = preview.surfaceSize else {
        throw MobileError.message("Comparison dimensions unavailable")
      }
      try require(
        liveSize.cell_width_px == unspacedSize.cell_width_px && liveSize.cell_height_px > unspacedSize.cell_height_px,
        "Mobile line spacing should increase height without changing width")

      let legacy = #"{"fontSize":13,"palette":"navy","cursor":"bar","blink":false}"#
      defaults.set(Data(legacy.utf8), forKey: key)
      try require(app.reloadConfig(), "Saved mobile appearance could not be loaded")
      let savedSettings = MobileTerminalSettings.load()
      try require(
        savedSettings.fontSize == 13 && savedSettings.palette == "navy"
          && savedSettings.cursor == "bar" && !savedSettings.blink,
        "Existing appearance settings were not preserved")
      let reloaded = Ghostty.SurfaceView(pointer, externalIO: true)
      reloaded.sizeDidChange(viewport)
      try require(
        (reloaded.surfaceSize?.cell_width_px ?? .max) < liveSize.cell_width_px,
        "New terminals did not use the previously saved smaller font")
    }
  }
#endif

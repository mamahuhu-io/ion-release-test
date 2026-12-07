#if os(iOS)
  import Foundation
  import Combine
  import Security
  import GhosttyKit

  struct MobileTerminalSettings: Codable, Equatable {
    static let fontSizeRange: ClosedRange<Double> = 9...32
    private static let defaultsKey = "ion.mobile.terminal.v1"

    var fontSize: Double = 15
    var palette = "dark"
    var cursor = "block"
    var blink = true

    private var isValid: Bool {
      Self.fontSizeRange.contains(fontSize) && ["dark", "light", "navy"].contains(palette)
        && ["block", "bar", "underline"].contains(cursor)
    }

    var configText: String {
      let colors: String
      switch palette {
      case "light": colors = "background = f6f6f6\nforeground = 202020\ncursor-color = 202020"
      case "navy": colors = "background = 0b1220\nforeground = dbeafe\ncursor-color = 93c5fd"
      default: colors = "background = 151515\nforeground = e6e6e6\ncursor-color = e6e6e6"
      }
      return
        "font-size = \(fontSize)\nadjust-cell-height = 5%\n\(colors)\ncursor-style = \(cursor)\ncursor-style-blink = \(blink)\n"
    }
    static func load() -> Self {
      guard let data = UserDefaults.standard.data(forKey: defaultsKey),
        let result = try? JSONDecoder().decode(Self.self, from: data), result.isValid
      else { return .init() }
      return result
    }
    func apply(to config: ghostty_config_t) throws {
      guard isValid else { throw MobileError.message(L10n.tr("终端设置无效。")) }
      let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: staged) }
      try Data(configText.utf8).write(to: staged, options: .atomic)
      staged.path.withCString { ghostty_config_load_file(config, $0) }
    }
    func previewConfig() throws -> Ghostty.Config {
      guard let config = ghostty_config_new() else { throw MobileError.message(L10n.tr("无法校验终端设置。")) }
      let owned = Ghostty.Config(config: config)
      try apply(to: config)
      ghostty_config_finalize(config)
      guard owned.errors.isEmpty else {
        throw MobileError.message(L10n.tr("终端配置校验失败，原配置已保留。"))
      }
      return owned
    }
    func save() throws {
      _ = try previewConfig()
      UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: Self.defaultsKey)
    }
  }

#endif

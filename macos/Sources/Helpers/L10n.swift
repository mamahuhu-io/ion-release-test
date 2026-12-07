import Foundation

/// Application UI preference only. Never written to the terminal config or SSH vault.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"
    case traditionalChinese = "zh-Hant"
    case german = "de"
    case french = "fr"
    case spanish = "es"
    case brazilianPortuguese = "pt-BR"
    case korean = "ko"
    case russian = "ru"

    static let preferenceKey = "ion.ui.language"
    var id: String { rawValue }

    /// Concrete languages in picker order; also read by localization validation tools.
    static var supported: [Self] { allCases.filter { $0 != .system } }

    var nativeName: String {
        switch self {
        case .system: return "System Default"
        case .simplifiedChinese: return "简体中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .traditionalChinese: return "繁體中文"
        case .german: return "Deutsch"
        case .french: return "Français"
        case .spanish: return "Español"
        case .brazilianPortuguese: return "Português (Brasil)"
        case .korean: return "한국어"
        case .russian: return "Русский"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: preferenceKey) ?? "") ?? .system
    }

    func save(to defaults: UserDefaults = .standard) {
        if self == .system {
            defaults.removeObject(forKey: Self.preferenceKey)
        } else {
            defaults.set(rawValue, forKey: Self.preferenceKey)
        }
    }

    func resolved(preferredLanguages: [String]) -> Self {
        guard self == .system else { return self }
        for identifier in preferredLanguages {
            if let language = Self.match(identifier) { return language }
        }
        return .english
    }

    private static func match(_ identifier: String) -> Self? {
        let parts = identifier.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-")
        guard let base = parts.first else { return nil }
        if base == "zh" {
            if parts.contains("hant") { return .traditionalChinese }
            if parts.contains("hans") { return .simplifiedChinese }
            return parts.contains(where: { ["tw", "hk", "mo"].contains($0) })
                ? .traditionalChinese : .simplifiedChinese
        }
        // The currently supported Portuguese localization uses Brazilian terminology.
        if base == "pt" { return .brazilianPortuguese }
        return supported.first { $0.rawValue.lowercased() == String(base) }
    }
}

enum L10n {
    // Capture before configure() installs the process-local AppleLanguages override.
    static let systemPreferredLanguages = Locale.preferredLanguages
    // Fixed for this process: saving another preference never tears down a terminal session.
    static let language = AppLanguage.load().resolved(preferredLanguages: systemPreferredLanguages)
    static let locale = Locale(identifier: language.rawValue)
    static let bundle: Bundle = {
        guard let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return englishBundle ?? .main }
        return bundle
    }()

    /// Run before loading native nibs. The override is process-local, not a persistent
    /// AppleLanguages mutation; returning to System Default leaves OS preferences intact.
    static func configure() {
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleLanguages"] = [language.rawValue]
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    static func string(_ key: String) -> String {
        localizedString(key, in: bundle, fallback: englishBundle)
    }

    private static let englishBundle: Bundle? = {
        guard let path = Bundle.main.path(forResource: "en", ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }()

    /// A sentinel distinguishes a missing key from a translation identical to its key.
    static func localizedString(_ key: String, in bundle: Bundle, fallback: Bundle?) -> String {
        let missing = "\u{E000}ion.missing.translation\u{E001}"
        let value = bundle.localizedString(forKey: key, value: missing, table: "Localizable")
        if value != missing { return value }
        return fallback?.localizedString(forKey: key, value: key, table: "Localizable") ?? key
    }

    /// Positional object placeholders retain argument order across translations.
    struct Message: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
        let key: String
        let arguments: [String]

        init(stringLiteral value: String) { key = value; arguments = [] }
        init(stringInterpolation: StringInterpolation) {
            key = stringInterpolation.key
            arguments = stringInterpolation.arguments
        }

        struct StringInterpolation: StringInterpolationProtocol {
            var key = ""
            var arguments: [String] = []
            init(literalCapacity: Int, interpolationCount: Int) {
                key.reserveCapacity(literalCapacity)
                arguments.reserveCapacity(interpolationCount)
            }
            mutating func appendLiteral(_ literal: String) {
                key += literal.replacingOccurrences(of: "%", with: "%%")
            }
            mutating func appendInterpolation<T>(_ value: T) {
                arguments.append(String(describing: value))
                key += "%\(arguments.count)$@"
            }
        }
    }

    static func tr(_ message: Message) -> String {
        let format = string(message.key)
        guard !message.arguments.isEmpty else { return format }
        return String(format: format, locale: locale, arguments: message.arguments)
    }
}

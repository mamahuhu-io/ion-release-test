import Foundation
import GhosttyKit

protocol SettingsDrafting: AnyObject {
    func set(key: String, entries: String) -> Bool
    func value(for key: String) -> String?
    func reset(key: String) -> Bool
    func resetAll()
    func validate() -> Ghostty.Settings.Draft.Validation
    func save() -> Ghostty.Settings.Draft.SaveResult
}

extension Ghostty.Settings.Draft: SettingsDrafting {}

extension Ghostty {
    enum SettingCategory: Int32, Sendable {
        case general
        case appearance
        case terminal
    }

    enum SettingValueKind: Int32, Sendable {
        case boolean
        case optionalBoolean
        case unsignedInteger
        case float
        case stringList
        case enumeration
        case flags
        case duration
        case theme
        case backgroundBlur
    }

    enum SettingEffect: Int32, Sendable {
        case unsupported = -1
        case live
        case newSurface
        case appRestart
    }

    enum SettingSource: Int32, Sendable {
        case unknown = -1
        case guiOverride
        case otherConfiguration
        case defaultOrEquivalent
    }

    struct SettingDescriptor: Identifiable, Sendable {
        let key: String
        let title: String
        let description: String
        let category: SettingCategory
        let valueKind: SettingValueKind
        let macOSEffect: SettingEffect
        let linuxEffect: SettingEffect
        let minimum: Double?
        let maximum: Double?
        let options: [String]

        var id: String { key }
    }

    struct SettingRGBColor: Equatable, Sendable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        init(_ color: ghostty_config_color_s) {
            red = color.r
            green = color.g
            blue = color.b
        }
    }

    struct ThemePreview: Equatable, Sendable {
        let background: SettingRGBColor
        let foreground: SettingRGBColor
        let cursorBackground: SettingRGBColor
        let cursorForeground: SettingRGBColor
        let selectionBackground: SettingRGBColor
        let selectionForeground: SettingRGBColor
        let palette: [SettingRGBColor]

        init(_ value: ghostty_config_theme_preview_s) {
            background = SettingRGBColor(value.background)
            foreground = SettingRGBColor(value.foreground)
            cursorBackground = SettingRGBColor(value.cursor_background)
            cursorForeground = SettingRGBColor(value.cursor_foreground)
            selectionBackground = SettingRGBColor(value.selection_background)
            selectionForeground = SettingRGBColor(value.selection_foreground)
            palette = withUnsafeBytes(of: value.palette) { buffer in
                buffer.bindMemory(to: ghostty_config_color_s.self).map {
                    SettingRGBColor($0)
                }
            }
        }
    }

    enum Settings {
        final class Draft {
            struct Validation {
                enum Status {
                    case valid
                    case invalid
                    case ioError
                }

                let status: Status
                let diagnostics: String

                var isValid: Bool { status == .valid }
            }

            enum SaveResult {
                case success
                case invalidConfiguration(String)
                case externalModification
                case ioError
                case reloadFailed
            }

            private let rawValue: ghostty_config_settings_draft_t

            init?() {
                guard let value = ghostty_config_settings_draft_new() else {
                    return nil
                }
                rawValue = value
            }

            deinit {
                ghostty_config_settings_draft_free(rawValue)
            }

            func set(key: String, entries: String) -> Bool {
                key.withCString { keyPointer in
                    entries.withCString { valuePointer in
                        ghostty_config_settings_draft_set(
                            rawValue,
                            keyPointer,
                            UInt(key.lengthOfBytes(using: .utf8)),
                            valuePointer,
                            UInt(entries.lengthOfBytes(using: .utf8))
                        )
                    }
                }
            }

            func value(for key: String) -> String? {
                var value = ghostty_string_s()
                let found = key.withCString { pointer in
                    ghostty_config_settings_draft_get(
                        rawValue,
                        pointer,
                        UInt(key.lengthOfBytes(using: .utf8)),
                        &value
                    )
                }
                return found ? AllocatedString(value).string : nil
            }

            func reset(key: String) -> Bool {
                key.withCString { pointer in
                    ghostty_config_settings_draft_reset(
                        rawValue,
                        pointer,
                        UInt(key.lengthOfBytes(using: .utf8))
                    )
                }
            }

            func resetAll() {
                ghostty_config_settings_draft_reset_all(rawValue)
            }

            func validate() -> Validation {
                var diagnostics = ghostty_string_s()
                let result = ghostty_config_settings_draft_validate(
                    rawValue,
                    &diagnostics
                )
                let status: Validation.Status
                switch result {
                case GHOSTTY_CONFIG_SETTINGS_VALIDATION_VALID:
                    status = .valid
                case GHOSTTY_CONFIG_SETTINGS_VALIDATION_INVALID:
                    status = .invalid
                default:
                    status = .ioError
                }
                return Validation(
                    status: status,
                    diagnostics: AllocatedString(diagnostics).string
                )
            }

            func save() -> SaveResult {
                var diagnostics = ghostty_string_s()
                let result = ghostty_config_settings_draft_save(
                    rawValue,
                    &diagnostics
                )
                let message = AllocatedString(diagnostics).string
                switch result {
                case GHOSTTY_CONFIG_SETTINGS_SAVE_SUCCESS:
                    return .success
                case GHOSTTY_CONFIG_SETTINGS_SAVE_INVALID_CONFIGURATION:
                    return .invalidConfiguration(message)
                case GHOSTTY_CONFIG_SETTINGS_SAVE_EXTERNAL_MODIFICATION:
                    return .externalModification
                default:
                    return .ioError
                }
            }
        }

        struct Value {
            let descriptor: SettingDescriptor
            let effective: String
            let defaultValue: String
            let guiOverride: String?
            let source: SettingSource
        }

        static func values(for descriptors: [SettingDescriptor], config: Config, draft: (any SettingsDrafting)?) -> [Value] {
            descriptors.compactMap { descriptor in
                let key = descriptor.key
                guard let effective = effectiveValue(for: key, config: config),
                      let defaultValue = defaultValue(for: key) else { return nil }
                let guiOverride = draft?.value(for: key)
                return Value(
                    descriptor: descriptor,
                    effective: effective,
                    defaultValue: defaultValue,
                    guiOverride: guiOverride,
                    source: source(effectiveValue: effective, defaultValue: defaultValue, guiValue: guiOverride)
                )
            }
        }

        static func source(
            effectiveValue: String,
            defaultValue: String,
            guiValue: String?
        ) -> Ghostty.SettingSource {
            if guiValue != nil {
                return .guiOverride
            }
            return effectiveValue == defaultValue
                ? .defaultOrEquivalent
                : .otherConfiguration
        }

        #if os(macOS)
        @MainActor
        static func save(_ draft: any SettingsDrafting, reloading app: App) -> Draft.SaveResult {
            guard app.configPath == nil else { return .ioError }
            let result = draft.save()
            guard case .success = result else { return result }
            return reload(app) ? .success : .reloadFailed
        }

        @MainActor
        static func reload(_ app: App) -> Bool {
            app.reloadConfig()
        }
        #endif

        static var descriptors: [SettingDescriptor] {
            (0..<Int(ghostty_config_settings_count())).compactMap(descriptor)
        }

        static var mainConfigPath: String {
            AllocatedString(ghostty_config_main_path()).string
        }

        static var guiConfigPath: String {
            AllocatedString(ghostty_config_gui_path()).string
        }

        static var themeNames: [String] {
            AllocatedString(ghostty_config_theme_names()).string
                .split(separator: "\n")
                .map(String.init)
        }

        static func themePreview(
            for theme: String,
            scheme: ghostty_color_scheme_e
        ) -> ThemePreview? {
            var value = ghostty_config_theme_preview_s()
            let found = theme.withCString { pointer in
                ghostty_config_theme_preview(
                    pointer,
                    UInt(theme.lengthOfBytes(using: .utf8)),
                    scheme,
                    &value
                )
            }
            return found ? ThemePreview(value) : nil
        }

        static func effectiveConfiguration(config: Config) -> String? {
            guard let rawConfig = config.config else { return nil }
            var value = ghostty_string_s()
            guard ghostty_config_format_changed(rawConfig, &value) else {
                return nil
            }
            return AllocatedString(value).string
        }

        static func effectiveValue(for key: String, config: Config) -> String? {
            guard let rawConfig = config.config else { return nil }
            var value = ghostty_string_s()
            let found = key.withCString { pointer in
                ghostty_config_get_setting_value(
                    rawConfig,
                    pointer,
                    UInt(key.lengthOfBytes(using: .utf8)),
                    &value
                )
            }
            return found ? AllocatedString(value).string : nil
        }

        static func defaultValue(for key: String) -> String? {
            var value = ghostty_string_s()
            let found = key.withCString { pointer in
                ghostty_config_get_setting_default_value(
                    pointer,
                    UInt(key.lengthOfBytes(using: .utf8)),
                    &value
                )
            }
            return found ? AllocatedString(value).string : nil
        }

        static func guiValue(for key: String) -> String? {
            var value = ghostty_string_s()
            let found = key.withCString { pointer in
                ghostty_config_get_gui_setting_value(
                    pointer,
                    UInt(key.lengthOfBytes(using: .utf8)),
                    &value
                )
            }
            return found ? AllocatedString(value).string : nil
        }

        static func source(for key: String, config: Config) -> SettingSource {
            guard let rawConfig = config.config else { return .unknown }
            let value = key.withCString { pointer in
                ghostty_config_get_setting_source(
                    rawConfig,
                    pointer,
                    UInt(key.lengthOfBytes(using: .utf8))
                )
            }
            switch value {
            case GHOSTTY_CONFIG_SETTING_SOURCE_GUI_OVERRIDE:
                return .guiOverride
            case GHOSTTY_CONFIG_SETTING_SOURCE_OTHER_CONFIGURATION:
                return .otherConfiguration
            case GHOSTTY_CONFIG_SETTING_SOURCE_DEFAULT_OR_EQUIVALENT:
                return .defaultOrEquivalent
            default:
                return .unknown
            }
        }

        private static func descriptor(at index: Int) -> SettingDescriptor? {
            var value = ghostty_config_setting_s()
            guard ghostty_config_get_setting(UInt(index), &value),
                  let category = category(value.category),
                  let valueKind = valueKind(value.value_kind),
                  let macOSEffect = effect(value.macos_effect),
                  let linuxEffect = effect(value.linux_effect)
            else {
                return nil
            }

            let options = (0..<Int(ghostty_config_setting_options_count(UInt(index)))).compactMap {
                option(setting: index, option: $0)
            }
            return SettingDescriptor(
                key: string(value.key),
                title: L10n.string(string(value.title)),
                description: L10n.string(string(value.description)),
                category: category,
                valueKind: valueKind,
                macOSEffect: macOSEffect,
                linuxEffect: linuxEffect,
                minimum: value.has_min ? value.min : nil,
                maximum: value.has_max ? value.max : nil,
                options: options
            )
        }

        private static func option(setting: Int, option: Int) -> String? {
            var value = ghostty_string_view_s()
            guard ghostty_config_get_setting_option(
                UInt(setting),
                UInt(option),
                &value
            ) else {
                return nil
            }
            return string(value)
        }

        private static func string(_ value: ghostty_string_view_s) -> String {
            guard let pointer = value.ptr else { return "" }
            let data = Data(bytes: pointer, count: Int(value.len))
            return String(data: data, encoding: .utf8) ?? ""
        }

        private static func category(
            _ value: ghostty_config_setting_category_e
        ) -> SettingCategory? {
            switch value {
            case GHOSTTY_CONFIG_SETTING_CATEGORY_GENERAL:
                return .general
            case GHOSTTY_CONFIG_SETTING_CATEGORY_APPEARANCE:
                return .appearance
            case GHOSTTY_CONFIG_SETTING_CATEGORY_TERMINAL:
                return .terminal
            default:
                return nil
            }
        }

        private static func valueKind(
            _ value: ghostty_config_setting_value_kind_e
        ) -> SettingValueKind? {
            switch value {
            case GHOSTTY_CONFIG_SETTING_VALUE_BOOLEAN:
                return .boolean
            case GHOSTTY_CONFIG_SETTING_VALUE_OPTIONAL_BOOLEAN:
                return .optionalBoolean
            case GHOSTTY_CONFIG_SETTING_VALUE_UNSIGNED_INTEGER:
                return .unsignedInteger
            case GHOSTTY_CONFIG_SETTING_VALUE_FLOAT:
                return .float
            case GHOSTTY_CONFIG_SETTING_VALUE_STRING_LIST:
                return .stringList
            case GHOSTTY_CONFIG_SETTING_VALUE_ENUMERATION:
                return .enumeration
            case GHOSTTY_CONFIG_SETTING_VALUE_FLAGS:
                return .flags
            case GHOSTTY_CONFIG_SETTING_VALUE_DURATION:
                return .duration
            case GHOSTTY_CONFIG_SETTING_VALUE_THEME:
                return .theme
            case GHOSTTY_CONFIG_SETTING_VALUE_BACKGROUND_BLUR:
                return .backgroundBlur
            default:
                return nil
            }
        }

        private static func effect(
            _ value: ghostty_config_setting_effect_e
        ) -> SettingEffect? {
            switch value {
            case GHOSTTY_CONFIG_SETTING_EFFECT_UNSUPPORTED:
                return .unsupported
            case GHOSTTY_CONFIG_SETTING_EFFECT_LIVE:
                return .live
            case GHOSTTY_CONFIG_SETTING_EFFECT_NEW_SURFACE:
                return .newSurface
            case GHOSTTY_CONFIG_SETTING_EFFECT_APP_RESTART:
                return .appRestart
            default:
                return nil
            }
        }
    }
}

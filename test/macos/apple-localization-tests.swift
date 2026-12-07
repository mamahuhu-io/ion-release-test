import Foundation

@main
struct AppleLocalizationTests {
    @MainActor static func main() throws {
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--read-preference" {
            let defaults = UserDefaults(suiteName: CommandLine.arguments[2])!
            precondition(AppLanguage.load(from: defaults).rawValue == CommandLine.arguments[3])
            return
        }
        let suite = "io.mamahuhu.ion.language-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        precondition(AppLanguage.load(from: defaults) == .system)
        defaults.set(["fr"], forKey: "AppleLanguages")
        defaults.set("keep", forKey: "ion.mobile.terminal.v1")
        for choice in AppLanguage.allCases {
            choice.save(to: defaults)
            precondition(AppLanguage.load(from: defaults) == choice)
            defaults.synchronize()
            let nextProcess = Process()
            nextProcess.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            nextProcess.arguments = ["--read-preference", suite, choice.rawValue]
            try nextProcess.run()
            nextProcess.waitUntilExit()
            precondition(nextProcess.terminationStatus == 0)
            precondition(defaults.stringArray(forKey: "AppleLanguages") == ["fr"])
            precondition(defaults.string(forKey: "ion.mobile.terminal.v1") == "keep")
        }
        AppLanguage.system.save(to: defaults)
        precondition(defaults.object(forKey: AppLanguage.preferenceKey) == nil)
        defaults.set("invalid", forKey: AppLanguage.preferenceKey)
        precondition(AppLanguage.load(from: defaults) == .system)

        let cases: [([String], AppLanguage)] = [
            ([], .english), (["en-US"], .english), (["fr-FR", "zh-Hans"], .french),
            (["ja-JP"], .japanese), (["zh-Hans"], .simplifiedChinese),
            (["zh-Hans-CN"], .simplifiedChinese), (["zh_CN"], .simplifiedChinese),
            (["zh-SG"], .simplifiedChinese), (["zh-Hans-HK"], .simplifiedChinese),
            (["zh-Hant"], .traditionalChinese), (["zh-TW"], .traditionalChinese),
            (["zh-HK"], .traditionalChinese), (["zh-MO"], .traditionalChinese),
            (["zh-Hant-CN"], .traditionalChinese), (["zh"], .simplifiedChinese),
            (["zh_Hant_TW"], .traditionalChinese), (["de-AT"], .german),
            (["fr-CA"], .french), (["es-MX"], .spanish), (["es-419"], .spanish),
            (["pt_BR"], .brazilianPortuguese), (["pt-PT"], .brazilianPortuguese),
            (["pt"], .brazilianPortuguese), (["ko-KR"], .korean), (["ru-RU"], .russian),
            (["ar", "ja-JP"], .japanese), (["en-GB", "ja"], .english),
            (["ar", "it", "de-DE"], .german), (["ar", "it"], .english),
            (["", "fr"], .french), (["system"], .english), (["french"], .english)
        ]
        for (languages, expected) in cases {
            precondition(AppLanguage.system.resolved(preferredLanguages: languages) == expected)
            for explicit in AppLanguage.supported {
                precondition(explicit.resolved(preferredLanguages: languages) == explicit)
            }
        }
        precondition(AppLanguage.supported.count == 10)
        precondition(Set(AppLanguage.allCases.map(\.rawValue)).count == AppLanguage.allCases.count)
        precondition(Set(AppLanguage.supported.map(\.nativeName)).count == AppLanguage.supported.count)
        for language in AppLanguage.supported {
            precondition(AppLanguage.system.resolved(preferredLanguages: [language.rawValue]) == language)
        }

        // Pending state survives reopening settings, and disappears after applying or reverting.
        AppLanguage.system.save(to: defaults)
        let preferences = AppLanguagePreferences(
            defaults: defaults, runningLanguage: .english, systemPreferredLanguages: ["en-US"])
        precondition(!preferences.requiresRestart)
        precondition(preferences.select(.simplifiedChinese) == .restartRequired)
        precondition(preferences.targetLanguage == .simplifiedChinese)
        let reopened = AppLanguagePreferences(
            defaults: defaults, runningLanguage: .english, systemPreferredLanguages: ["en-US"])
        precondition(reopened.requiresRestart)
        let restarted = AppLanguagePreferences(
            defaults: defaults, runningLanguage: .simplifiedChinese, systemPreferredLanguages: ["en-US"])
        precondition(!restarted.requiresRestart)
        precondition(reopened.select(.english) == .saved)
        precondition(!reopened.requiresRestart)
        precondition(reopened.select(.english) == .unchanged)
        precondition(reopened.select(.system) == .saved)
        preferences.reload()
        precondition(preferences.selection == .system && !preferences.requiresRestart)
        // Simulate an English override with an originally Chinese system. System must use the snapshot.
        let chineseSystem = AppLanguagePreferences(
            defaults: defaults, runningLanguage: .english, systemPreferredLanguages: ["zh-Hans-CN"])
        precondition(chineseSystem.select(.english) == .saved)
        precondition(chineseSystem.select(.system) == .restartRequired)
        precondition(chineseSystem.targetLanguage == .simplifiedChinese)
        precondition(defaults.stringArray(forKey: "AppleLanguages") == ["fr"])
        precondition(defaults.string(forKey: "ion.mobile.terminal.v1") == "keep")

        // Keep preference persistence checks before process language launch overrides.
        do {
            let suite = "io.mamahuhu.ion.selection-tests." + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            AppLanguage.english.save(to: defaults)
            let preferences = AppLanguagePreferences(defaults: defaults, runningLanguage: .english,
                systemPreferredLanguages: ["zh-Hans-CN"])
            precondition(preferences.systemLanguage == .simplifiedChinese)
            for choice in AppLanguage.allCases {
                _ = preferences.select(choice)
                precondition(preferences.selection == choice)
                precondition(AppLanguage.load(from: defaults) == choice)
                precondition(AppLanguage.allCases.filter { $0 == preferences.selection }.count == 1)
                precondition(preferences.runningLanguage == .english)
                precondition(preferences.requiresRestart == (preferences.targetLanguage != .english))
                let reopened = AppLanguagePreferences(defaults: defaults, runningLanguage: .english,
                    systemPreferredLanguages: ["zh-Hans-CN"])
                precondition(reopened.selection == choice)
                precondition(reopened.requiresRestart == preferences.requiresRestart)
                let relaunched = AppLanguagePreferences(defaults: defaults, runningLanguage: preferences.targetLanguage,
                    systemPreferredLanguages: ["zh-Hans-CN"])
                precondition(!relaunched.requiresRestart)
            }
        }

        UserDefaults.standard.setVolatileDomain(
            [AppLanguage.preferenceKey: CommandLine.arguments.last ?? "en"],
            forName: UserDefaults.argumentDomain)
        let originalLanguages = UserDefaults.standard.persistentDomain(
            forName: Bundle.main.bundleIdentifier ?? "apple-localization-tests")?["AppleLanguages"] as? [String]
        let selected = L10n.language
        L10n.configure()
        precondition(UserDefaults.standard.stringArray(forKey: "AppleLanguages") == [selected.rawValue])
        precondition((UserDefaults.standard.persistentDomain(
            forName: Bundle.main.bundleIdentifier ?? "apple-localization-tests")?["AppleLanguages"] as? [String]) == originalLanguages)

        let expected = LocalizationExpectations.table(for: selected.rawValue)
        for (key, value) in expected {
            precondition(L10n.string(key) == value, "\(selected.rawValue): \(key)")
        }
        precondition(SSHCloudEnvironment.forMacBundleID("io.mamahuhu.ion.debug")?.rawValue == "Development")
        precondition(SSHCloudEnvironment.forMacBundleID("io.mamahuhu.ion")?.rawValue == "Production")
        precondition(SSHCloudEnvironment.forMacBundleID("unrecognized") == nil)
        precondition(SSHCloudEnvironment(rawValue: "Development") == .development)
        precondition(SSHCloudEnvironment(rawValue: "Production") == .production)
        precondition(SSHCloudEnvironment(rawValue: "开发环境") == nil)
        precondition(L10n.string(SSHCloudEnvironment.development.rawValue) == expected["Development"])
        precondition(L10n.tr("Settings saved.") == expected["Settings saved."])
        precondition(L10n.tr("终端会话") == expected["终端会话"])
        let first = "A%1$@", second = "B中文"
        precondition(L10n.tr("Get \(first) from \(second)") ==
            String(format: expected["Get %1$@ from %2$@"]!, arguments: [first, second]))
        precondition(L10n.tr("Progress \(100)%") == "Progress 100%")
        precondition(L10n.tr("100%") == "100%")
        precondition(L10n.tr("Unknown UI fallback") == "Unknown UI fallback")
        precondition(MobileConnectionState.connected != .ended)
        precondition(MobileConnectionState.connected.title == expected["已连接"])
        precondition(MobileConnectionState.connecting("example:22").title ==
            String(format: expected["正在连接 %1$@"]!, arguments: ["example:22"]))
        // A saved choice affects the next process, never this process's state or messages.
        AppLanguage.english.save(to: defaults)
        precondition(L10n.language == selected)
        precondition(MobileConnectionState.connected.title == expected["已连接"])

        // Partial or absent translations fall back to English, including Chinese source keys.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let primaryPath = folder.appendingPathComponent("primary.lproj")
        let fallbackPath = folder.appendingPathComponent("en.lproj")
        try FileManager.default.createDirectory(at: primaryPath, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fallbackPath, withIntermediateDirectories: true)
        try #"""
        "Unchanged" = "Unchanged";
        "Existing" = "Translated";
        """#.write(to: primaryPath.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        try #"""
        "原始中文键" = "English fallback";
        "Existing" = "English existing";
        "Unchanged" = "English unchanged";
        """#.write(to: fallbackPath.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        let primary = Bundle(path: primaryPath.path)!, fallback = Bundle(path: fallbackPath.path)!
        precondition(L10n.localizedString("原始中文键", in: primary, fallback: fallback) == "English fallback")
        precondition(L10n.localizedString("Existing", in: primary, fallback: fallback) == "Translated")
        precondition(L10n.localizedString("Unchanged", in: primary, fallback: fallback) == "Unchanged")
        precondition(L10n.localizedString("Unknown", in: primary, fallback: fallback) == "Unknown")
        precondition(L10n.localizedString("Unknown", in: primary, fallback: nil) == "Unknown")
        print("PASS: \(selected.rawValue), ten-language lifecycle and persistence, \(cases.count) system-language cases, interpolation, English fallback and connection state")
    }
}

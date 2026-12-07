import Testing
import GhosttyKit
@testable import Ghostty

@MainActor
@Suite(.serialized)
struct SettingsTests {
    @Test func presentationGroupsPreserveEverySettingExactlyOnce() throws {
        let model = SettingsViewModel(draftFactory: { FakeSettingsDraft() })
        model.load(config: try TemporaryConfig(""))
        for section in [SettingsViewModel.Section.appearance, .terminal] {
            model.selectedSection = section
            let grouped = model.selectedGroups.flatMap { model.items(in: $0).map(\.id) }
            #expect(grouped.count == Set(grouped).count)
            #expect(Set(grouped) == Set(model.selectedItems.map(\.id)))
            #expect(model.selectedGroups.count == 4)
            #expect(!model.selectedGroups.contains(.other))
            #expect(SettingsViewModel.displayGroup(for: "future-setting", in: section) == .other)
        }
        #expect(SettingsViewModel.displayGroup(for: "theme", in: .appearance) == .colorsAndFonts)
        #expect(SettingsViewModel.displayGroup(for: "clipboard-read", in: .terminal) == .clipboard)
        #expect(SettingsViewModel.displayGroup(for: "confirm-close-surface", in: .terminal) == .session)
    }

    @Test func exposesAllowlistedMetadata() throws {
        let descriptors = Ghostty.Settings.descriptors

        #expect(descriptors.count == 31)
        let fontSize = try #require(
            descriptors.first(where: { $0.key == "font-size" })
        )
        #expect(fontSize.category == .appearance)
        #expect(fontSize.valueKind == .float)
        #expect(fontSize.macOSEffect == .live)
        #expect(fontSize.minimum == 1)
        #expect(fontSize.maximum == 255)
    }

    @Test func readsDefaultAndEffectiveValues() throws {
        let config = try TemporaryConfig("font-size = 14")

        #expect(
            Ghostty.Settings.defaultValue(for: "font-size")?
                .hasPrefix("font-size = ") == true
        )
        #expect(
            Ghostty.Settings.effectiveValue(for: "font-size", config: config)
                == "font-size = 14\n"
        )
    }

    @Test func exportsChangedEffectiveConfiguration() throws {
        let config = try TemporaryConfig("font-size = 14")
        let value = try #require(
            Ghostty.Settings.effectiveConfiguration(config: config)
        )

        #expect(value.contains("font-size = 14"))
    }

    @Test func exposesConfigurationPaths() {
        #expect(
            Ghostty.Settings.mainConfigPath.hasSuffix("/ion/config")
                || Ghostty.Settings.mainConfigPath.contains(
                    "/Application Support/"
                )
        )
        #expect(Ghostty.Settings.guiConfigPath.hasSuffix("/config.gui"))
    }

    @Test func exposesThemePreviewColors() throws {
        let preview = try #require(
            Ghostty.Settings.themePreview(
                for: "",
                scheme: GHOSTTY_COLOR_SCHEME_DARK
            )
        )

        #expect(preview.background == .init(.init(r: 0x28, g: 0x2C, b: 0x34)))
        #expect(preview.foreground == .init(.init(r: 0xFF, g: 0xFF, b: 0xFF)))
        #expect(preview.palette.count == 16)
    }

    @MainActor
    @Test func viewModelFormatsValuesAndSources() {
        #expect(
            SettingsViewModel.displayValue(
                "font-family = Iosevka\nfont-family = Symbols\n",
                key: "font-family"
            ) == "Iosevka, Symbols"
        )
        #expect(
            Ghostty.Settings.source(
                effectiveValue: "font-size = 13\n",
                defaultValue: "font-size = 13\n",
                guiValue: nil
            ) == .defaultOrEquivalent
        )
        #expect(
            Ghostty.Settings.source(
                effectiveValue: "font-size = 14\n",
                defaultValue: "font-size = 13\n",
                guiValue: "font-size = 14\n"
            ) == .guiOverride
        )
        #expect(
            SettingsViewModel.canonicalEntries(
                key: "cursor-style-blink",
                value: "default",
                kind: .optionalBoolean
            ) == "cursor-style-blink = \n"
        )
        #expect(
            SettingsViewModel.canonicalEntries(
                key: "font-size",
                value: "14",
                kind: .float
            ) == "font-size = 14\n"
        )
        #expect(
            SettingsViewModel.canonicalEntries(
                key: "font-family",
                value: "Iosevka",
                kind: .stringList
            ) == "font-family = \"\"\nfont-family = Iosevka\n"
        )
        let errors = SettingsViewModel.validationErrors(
            diagnostics:
                "/config.gui:2:font-size: invalid value \"large\"\n" +
                "unsupported config-version 2\n",
            keys: ["font-size", "theme"]
        )
        #expect(errors.fields["font-size"] == "invalid value \"large\"")
        #expect(errors.global == "unsupported config-version 2")
    }

    @MainActor
    @Test func viewModelParsesAndSerializesFlags() {
        let options = [
            "cursor",
            "sudo",
            "title",
            "ssh-env",
            "ssh-terminfo",
            "path",
        ]
        let enabled = SettingsViewModel.enabledFlags(
            from:
                "cursor,no-sudo,title,no-ssh-env,no-ssh-terminfo,path",
            options: options
        )

        #expect(enabled == ["cursor", "title", "path"])
        #expect(
            SettingsViewModel.flagsValue(
                enabled: enabled.union(["ssh-env"]),
                options: options
        ) ==
                "cursor,no-sudo,title,ssh-env,no-ssh-terminfo,path"
        )
    }

    @MainActor
    @Test func enablingCommandNotificationActionEnablesUnfocusedTrigger() throws {
        let draft = FakeSettingsDraft()
        let model = SettingsViewModel(draftFactory: { draft })
        let config = try TemporaryConfig("")
        model.load(config: config)

        model.setValue("bell,notify", for: "notify-on-command-finish-action")

        #expect(
            draft.value(for: "notify-on-command-finish") ==
                "notify-on-command-finish = unfocused\n"
        )
        #expect(
            model.item(for: "notify-on-command-finish")?.guiValue == "unfocused"
        )
    }

    @Test func viewModelReportsSaveFailures() {
        let model = SettingsViewModel()

        model.applySaveResult(.externalModification)
        #expect(
            model.validationMessage?.contains(L10n.tr("The settings file changed in another window or editor. ")) == true
        )
        #expect(model.statusMessage == nil)

        model.applySaveResult(.invalidConfiguration("invalid font-size"))
        #expect(model.validationMessage == "invalid font-size")

        model.applySaveResult(.ioError)
        #expect(model.validationMessage == L10n.tr("Ion could not write the settings file."))
    }

    @Test func viewModelReportsSaveAndReloadResults() {
        let model = SettingsViewModel()

        model.applySaveResult(.success)
        #expect(model.statusMessage == L10n.tr("Settings saved."))
        #expect(model.validationMessage == nil)

        model.applySaveResult(.reloadFailed)
        #expect(model.statusMessage?.contains(L10n.tr("Settings were saved, but could not be reloaded. ")) == true)
        #expect(model.validationMessage == nil)
    }

    @Test func explicitConfigurationNeverOpensDefaultDraft() throws {
        var openedDraft = false
        let model = SettingsViewModel(draftFactory: {
            openedDraft = true
            return FakeSettingsDraft()
        })
        let path = "/tmp/ion-explicit-settings"
        model.load(config: try TemporaryConfig("font-size = 15"), explicitConfigPath: path)

        #expect(!openedDraft)
        #expect(!model.canEditTerminalSettings)
        #expect(model.mainConfigPath == path)
        #expect(model.item(for: "font-size")?.effectiveValue == "15")
        #expect(model.item(for: "font-size")?.source == .otherConfiguration)
        model.setValue("16", for: "font-size")
        #expect(!model.isDirty)
        #expect(model.item(for: "font-size")?.guiValue == nil)
    }

    @Test func viewModelResetUsesInjectedDraft() throws {
        let draft = FakeSettingsDraft()
        let model = SettingsViewModel(draftFactory: { draft })
        let config = try TemporaryConfig("font-size = 14")
        model.load(config: config)

        model.setValue("14", for: "font-size")
        #expect(!model.isDirty)
        #expect(draft.values.isEmpty)
        model.setValue("15", for: "font-size")
        #expect(draft.values["font-size"] == "font-size = 15\n")

        model.reset(key: "font-size")
        #expect(draft.values["font-size"] == nil)
        #expect(model.item(for: "font-size")?.resetPending == true)

        model.setValue("16", for: "font-size")
        model.resetAll()
        #expect(draft.values.isEmpty)
        #expect(model.isDirty)
    }
}

private final class FakeSettingsDraft: SettingsDrafting {
    var values: [String: String] = [:]
    var saveResult: Ghostty.Settings.Draft.SaveResult = .success

    func set(key: String, entries: String) -> Bool {
        values[key] = entries
        return true
    }

    func value(for key: String) -> String? {
        values[key]
    }

    func reset(key: String) -> Bool {
        values.removeValue(forKey: key) != nil
    }

    func resetAll() {
        values.removeAll()
    }

    func validate() -> Ghostty.Settings.Draft.Validation {
        .init(status: .valid, diagnostics: "")
    }

    func save() -> Ghostty.Settings.Draft.SaveResult {
        saveResult
    }
}

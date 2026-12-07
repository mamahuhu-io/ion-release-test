import AppKit
import GhosttyKit
import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    enum Section: String, CaseIterable, Identifiable {
        case general
        case appearance
        case terminal
        case advanced

        var id: Self { self }

        var title: String {
            switch self {
            case .general: return L10n.tr("General")
            case .appearance: return L10n.tr("Appearance")
            case .terminal: return L10n.tr("Terminal")
            case .advanced: return L10n.tr("Advanced")
            }
        }

        var systemImage: String {
            switch self {
            case .general: return "gearshape"
            case .appearance: return "paintbrush"
            case .terminal: return "terminal"
            case .advanced: return "slider.horizontal.3"
            }
        }
    }

    enum DisplayGroup: String, CaseIterable, Identifiable {
        case colorsAndFonts, background, cursor, window
        case scrollingAndInput, clipboard, shell, session
        case other

        var id: Self { self }
        var title: String {
            switch self {
            case .colorsAndFonts: return L10n.tr("Colors and Fonts")
            case .background: return L10n.tr("Background Effects")
            case .cursor: return L10n.tr("Cursor")
            case .window: return L10n.tr("Window Style")
            case .scrollingAndInput: return L10n.tr("Scrolling and Input")
            case .clipboard: return L10n.tr("Copy and Clipboard")
            case .shell: return L10n.tr("Shell Integration")
            case .session: return L10n.tr("Sessions and Working Directory")
            case .other: return L10n.tr("Other Settings")
            }
        }
    }

    static func displayGroup(for key: String, in section: Section) -> DisplayGroup {
        switch section {
        case .appearance:
            switch key {
            case "theme", "font-family", "font-size": return .colorsAndFonts
            case "background-opacity", "background-blur": return .background
            case "cursor-style", "cursor-style-blink": return .cursor
            case "window-theme", "macos-titlebar-style": return .window
            default: return .other
            }
        case .terminal:
            switch key {
            case "scrollback-limit-bytes", "mouse-hide-while-typing": return .scrollingAndInput
            case "copy-on-select", "clipboard-read", "clipboard-write", "clipboard-paste-protection": return .clipboard
            case "shell-integration", "shell-integration-features": return .shell
            case "window-inherit-working-directory", "tab-inherit-working-directory",
                 "split-inherit-working-directory", "confirm-close-surface": return .session
            default: return .other
            }
        default: return .other
        }
    }

    var selectedGroups: [DisplayGroup] {
        DisplayGroup.allCases.filter { !items(in: $0).isEmpty }
    }

    func items(in group: DisplayGroup) -> [Item] {
        selectedItems.filter { Self.displayGroup(for: $0.id, in: selectedSection) == group }
    }

    struct Item: Identifiable {
        let descriptor: Ghostty.SettingDescriptor
        let effectiveValue: String
        let defaultValue: String
        var guiValue: String?
        var source: Ghostty.SettingSource
        var resetPending = false

        var id: String { descriptor.key }
    }

    @Published var selectedSection: Section = .general
    @Published private(set) var state: LoadState = .loading
    @Published private(set) var items: [Item] = []
    @Published private(set) var configurationErrors: [String] = []
    @Published private(set) var themeNames: [String] = []
    @Published private(set) var fontFamilies: [String] = []
    @Published private(set) var isDirty = false
    @Published private(set) var isValidationPending = false
    @Published private(set) var fieldErrors: [String: String] = [:]
    @Published private(set) var validationMessage: String?
    @Published private(set) var statusMessage: String?

    private var draft: (any SettingsDrafting)?
    private(set) var explicitConfigPath: String?
    var canEditTerminalSettings: Bool { draft != nil }
    var mainConfigPath: String { explicitConfigPath ?? Ghostty.Settings.mainConfigPath }
    private var validationTask: Task<Void, Never>?
    private var awaitsConfigurationReload = false
    private let draftFactory: () -> (any SettingsDrafting)?
    private var autoEnabledCommandFinishNotifications = false

    init(
        draftFactory: @escaping () -> (any SettingsDrafting)? = {
            Ghostty.Settings.Draft()
        }
    ) {
        self.draftFactory = draftFactory
    }

    var hasValidationErrors: Bool {
        isValidationPending ||
            !fieldErrors.isEmpty ||
            validationMessage != nil
    }

    var selectedItems: [Item] {
        guard let category = selectedSection.category else { return [] }
        return items.filter { $0.descriptor.category == category }
    }

    func discardDraft() {
        validationTask?.cancel()
        validationTask = nil
        draft = nil
        awaitsConfigurationReload = false
        isDirty = false
        isValidationPending = false
        state = .loading
    }

    func load(config: Ghostty.Config, explicitConfigPath: String? = nil) {
        let reloadStatus = awaitsConfigurationReload ? statusMessage : nil
        discardDraft()
        self.explicitConfigPath = explicitConfigPath
        configurationErrors = config.errors
        themeNames = Ghostty.Settings.themeNames
        fontFamilies = Self.availableMonospacedFontFamilies
        fieldErrors = [:]
        validationMessage = nil
        statusMessage = reloadStatus
        autoEnabledCommandFinishNotifications = false

        guard config.loaded else {
            items = []
            draft = nil
            state = .failed(L10n.tr("Ion could not load the current configuration."))
            return
        }

        let draft = explicitConfigPath == nil ? draftFactory() : nil
        if explicitConfigPath == nil && draft == nil {
            items = []
            self.draft = nil
            state = .failed(
                L10n.tr("Ion could not load the graphical settings file. ") +
                    L10n.tr("Review the configuration errors and try again.")
            )
            return
        }

        let descriptors = Ghostty.Settings.descriptors.filter {
            $0.macOSEffect != .unsupported &&
                $0.key != "auto-update" &&
                $0.key != "auto-update-channel"
        }
        guard !descriptors.isEmpty else {
            items = []
            self.draft = draft
            state = .failed(L10n.tr("No graphical settings metadata is available."))
            return
        }

        self.draft = draft
        items = Ghostty.Settings.values(for: descriptors, config: config, draft: draft).map { value in
            let key = value.descriptor.key
            return Item(
                descriptor: value.descriptor,
                effectiveValue: Self.displayValue(value.effective, key: key),
                defaultValue: Self.displayValue(value.defaultValue, key: key),
                guiValue: value.guiOverride.map { Self.displayValue($0, key: key) },
                source: value.source
            )
        }

        if items.count != descriptors.count {
            state = .failed(L10n.tr("Some graphical settings values could not be read."))
        } else {
            state = .loaded
            autoEnableCommandFinishNotificationsIfNeeded()
        }
    }

    func editableValue(for item: Item) -> String {
        let value = item.guiValue ?? item.effectiveValue
        if item.descriptor.key == "font-family" {
            return value.split(separator: ",", maxSplits: 1)
                .first.map(String.init) ?? ""
        }
        if value.isEmpty && (
            item.descriptor.valueKind == .optionalBoolean ||
                item.descriptor.options.contains("default")
        ) {
            return "default"
        }
        return value
    }

    func setValue(_ value: String, for key: String) {
        guard
            let index = items.firstIndex(where: { $0.descriptor.key == key }),
            let draft
        else {
            return
        }

        let item = items[index]
        guard item.resetPending || value != editableValue(for: item) else { return }
        let entries = Self.canonicalEntries(
            key: key,
            value: value,
            kind: item.descriptor.valueKind
        )
        guard draft.set(key: key, entries: entries) else {
            validationMessage = L10n.tr("Ion could not update \(item.descriptor.title).")
            return
        }

        items[index].guiValue = value == "default" ? "" : value
        items[index].source = .guiOverride
        items[index].resetPending = false
        isDirty = true
        statusMessage = nil
        if key == "notify-on-command-finish-action" {
            updateCommandFinishNotificationTrigger()
        }
        if item.descriptor.valueKind == .unsignedInteger ||
            item.descriptor.valueKind == .float {
            scheduleValidation()
        } else {
            validateDraft()
        }
    }

    func reset(key: String) {
        guard
            let index = items.firstIndex(where: { $0.descriptor.key == key }),
            let draft,
            draft.reset(key: key)
        else {
            return
        }

        items[index].guiValue = nil
        items[index].resetPending = true
        isDirty = true
        statusMessage = nil
        validateDraft()
    }

    func resetAll() {
        guard let draft else { return }
        draft.resetAll()
        for index in items.indices {
            let resetPending =
                items[index].resetPending || items[index].guiValue != nil
            items[index].guiValue = nil
            items[index].resetPending = resetPending
        }
        isDirty = true
        statusMessage = nil
        validateDraft()
    }

    func save(app: Ghostty.App) {
        guard let draft, isDirty, !hasValidationErrors else { return }
        awaitsConfigurationReload = true
        applySaveResult(Ghostty.Settings.save(draft, reloading: app))
    }

    func applySaveResult(_ result: Ghostty.Settings.Draft.SaveResult) {
        switch result {
        case .success:
            isDirty = false
            validationMessage = nil
            statusMessage = L10n.tr("Settings saved.")
            return
        case .invalidConfiguration(let diagnostics):
            statusMessage = nil
            validationMessage = diagnostics.isEmpty
                ? L10n.tr("The settings contain invalid values.")
                : diagnostics
        case .externalModification:
            statusMessage = nil
            validationMessage =
                L10n.tr("The settings file changed in another window or editor. ") +
                L10n.tr("Close and reopen Settings before saving again.")
        case .ioError:
            statusMessage = nil
            validationMessage = L10n.tr("Ion could not write the settings file.")
        case .reloadFailed:
            isDirty = false
            validationMessage = nil
            statusMessage =
                L10n.tr("Settings were saved, but could not be reloaded. ") +
                L10n.tr("Restart Ion to apply them.")
        }
        awaitsConfigurationReload = false
    }

    func reload(app: Ghostty.App) {
        awaitsConfigurationReload = true
        if Ghostty.Settings.reload(app) {
            validationMessage = nil
            statusMessage = L10n.tr("Configuration reloaded.")
        } else {
            awaitsConfigurationReload = false
            statusMessage = nil
            validationMessage =
                L10n.tr("Ion could not reload the configuration. Review diagnostics.")
        }
    }

    func openConfigurationFile(path: String) {
        guard !path.isEmpty else {
            validationMessage = L10n.tr("The configuration path is unavailable.")
            return
        }
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if !FileManager.default.fileExists(atPath: path) {
                guard FileManager.default.createFile(
                    atPath: path,
                    contents: Data()
                ) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            let workspace = NSWorkspace.shared
            let editor = workspace.defaultApplicationURL(
                forExtension: url.pathExtension
            ) ?? workspace.defaultTextEditor
            if let editor {
                workspace.open(
                    [url],
                    withApplicationAt: editor,
                    configuration: NSWorkspace.OpenConfiguration()
                )
            } else {
                workspace.open(url)
            }
            validationMessage = nil
            statusMessage = L10n.tr("Opened \(url.lastPathComponent).")
        } catch {
            statusMessage = nil
            validationMessage = L10n.tr("Ion could not open \(path).")
        }
    }

    func exportEffectiveConfiguration(config: Ghostty.Config) {
        guard let contents = Ghostty.Settings.effectiveConfiguration(
            config: config
        ) else {
            statusMessage = nil
            validationMessage = L10n.tr("Ion could not format the effective configuration.")
            return
        }

        let panel = NSSavePanel(); WindowAppearanceCoordinator.prepareModal(panel)
        panel.nameFieldStringValue = "ion-effective-config"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            validationMessage = nil
            statusMessage = L10n.tr("Effective configuration exported.")
        } catch {
            statusMessage = nil
            validationMessage = L10n.tr("Ion could not export the configuration.")
        }
    }

    static func canonicalEntries(
        key: String,
        value: String,
        kind: Ghostty.SettingValueKind
    ) -> String {
        if key == "font-family" {
            return "font-family = \"\"\nfont-family = \(value)\n"
        }
        let serialized = value == "default" &&
            (kind == .optionalBoolean || kind == .enumeration)
            ? ""
            : value
        return "\(key) = \(serialized)\n"
    }

    static func displayValue(_ entries: String, key: String) -> String {
        let prefix = "\(key) ="
        let values = entries.split(separator: "\n").map { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix(prefix) else { return text }
            return String(text.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespaces)
        }
        return values.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    static func enabledFlags(
        from value: String,
        options: [String]
    ) -> Set<String> {
        var result = Set<String>()
        let values = value.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        for option in options {
            if values.contains(option) {
                result.insert(option)
            } else if values.contains("no-\(option)") {
                result.remove(option)
            }
        }
        return result
    }

    static func flagsValue(
        enabled: Set<String>,
        options: [String]
    ) -> String {
        options.map { enabled.contains($0) ? $0 : "no-\($0)" }
            .joined(separator: ",")
    }

    static func validationErrors(
        diagnostics: String,
        keys: [String]
    ) -> (fields: [String: String], global: String?) {
        var fields: [String: String] = [:]
        var global: [String] = []
        for line in diagnostics.split(separator: "\n").map(String.init) {
            var matched = false
            for key in keys {
                let marker = ":\(key): "
                guard let range = line.range(of: marker) else { continue }
                fields[key] = String(line[range.upperBound...])
                matched = true
                break
            }
            if !matched {
                global.append(line)
            }
        }
        return (
            fields,
            global: global.isEmpty ? nil : global.joined(separator: "\n")
        )
    }

    func item(for key: String) -> Item? {
        items.first { $0.descriptor.key == key }
    }

    private func validateDraft() {
        validationTask?.cancel()
        validationTask = nil
        isValidationPending = false
        guard let draft else {
            fieldErrors = [:]
            validationMessage = L10n.tr("The graphical settings draft is unavailable.")
            return
        }
        let validation = draft.validate()
        switch validation.status {
        case .valid:
            fieldErrors = [:]
            validationMessage = nil
        case .invalid:
            let errors = Self.validationErrors(
                diagnostics: validation.diagnostics,
                keys: items.map(\.descriptor.key)
            )
            fieldErrors = errors.fields
            validationMessage = errors.global
            if fieldErrors.isEmpty && validationMessage == nil {
                validationMessage = L10n.tr("The settings contain invalid values.")
            }
        case .ioError:
            fieldErrors = [:]
            validationMessage = L10n.tr("Ion could not validate the settings.")
        }
    }

    private func autoEnableCommandFinishNotificationsIfNeeded() {
        guard
            let action = item(for: "notify-on-command-finish-action"),
            action.source != .defaultOrEquivalent
        else {
            return
        }
        updateCommandFinishNotificationTrigger()
    }

    private func updateCommandFinishNotificationTrigger() {
        guard
            let action = item(for: "notify-on-command-finish-action"),
            let trigger = item(for: "notify-on-command-finish"),
            let draft
        else {
            return
        }

        let actions = Self.enabledFlags(
            from: editableValue(for: action),
            options: action.descriptor.options
        )
        let triggerValue = editableValue(for: trigger)

        if actions.isEmpty {
            guard
                autoEnabledCommandFinishNotifications,
                triggerValue == "unfocused"
            else {
                return
            }
            guard draft.reset(key: "notify-on-command-finish") else {
                return
            }
            if let index = items.firstIndex(
                where: { $0.descriptor.key == "notify-on-command-finish" }
            ) {
                items[index].guiValue = nil
                items[index].resetPending = true
                items[index].source = .defaultOrEquivalent
            }
            autoEnabledCommandFinishNotifications = false
            isDirty = true
            statusMessage = L10n.tr("Command completion notifications disabled.")
            return
        }

        guard
            triggerValue == "never",
            trigger.guiValue == nil,
            trigger.source == .defaultOrEquivalent
        else {
            return
        }
        guard draft.set(
            key: "notify-on-command-finish",
            entries: "notify-on-command-finish = unfocused\n"
        ) else {
            return
        }
        if let index = items.firstIndex(
            where: { $0.descriptor.key == "notify-on-command-finish" }
        ) {
            items[index].guiValue = "unfocused"
            items[index].source = .guiOverride
            items[index].resetPending = false
        }
        autoEnabledCommandFinishNotifications = true
        isDirty = true
        statusMessage =
            L10n.tr("Notification timing set to Unfocused because a notification action is enabled.")
    }

    private func scheduleValidation() {
        validationTask?.cancel()
        isValidationPending = true
        fieldErrors = [:]
        validationMessage = nil
        validationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            self?.validateDraft()
        }
    }

    private static let availableMonospacedFontFamilies: [String] = {
        NSFontManager.shared.availableFontFamilies.filter { family in
            guard let font = NSFont(name: family, size: 13) else { return false }
            return font.fontDescriptor.symbolicTraits.contains(.monoSpace)
        }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }()
}

private extension SettingsViewModel.Section {
    var category: Ghostty.SettingCategory? {
        switch self {
        case .general: return .general
        case .appearance: return .appearance
        case .terminal: return .terminal
        case .advanced: return nil
        }
    }
}

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var appDelegate: AppDelegate
    @StateObject private var model: SettingsViewModel
    @State private var showsResetAllConfirmation = false
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .all

    init() {
        _model = StateObject(wrappedValue: SettingsViewModel())
    }

    init(model: SettingsViewModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        settingsSplitView
        .frame(minWidth: 760, minHeight: 520)
        .toolbar {
            AuxiliarySidebarToolbar(visibility: $sidebarVisibility, sidebarName: L10n.tr("Settings Sidebar"))
        }
        .onReceive(appDelegate.ghostty.$config) { config in
            model.load(config: config, explicitConfigPath: appDelegate.ghostty.configPath)
        }
        .confirmationDialog(
            L10n.tr("Reset terminal configuration?"),
            isPresented: $showsResetAllConfirmation
        ) {
            Button(L10n.tr("Reset Terminal Configuration"), role: .destructive) {
                model.resetAll()
            }
        } message: {
            Text(
                L10n.tr("Terminal configuration will return to its underlying values or defaults after saving. Language and file preview preferences are saved separately.")
            )
        }
    }

    private var settingsSplitView: some View {
        NavigationSplitView(columnVisibility: $sidebarVisibility) {
            List(
                SettingsViewModel.Section.allCases,
                selection: $model.selectedSection
            ) { section in
                Label(section.title, systemImage: section.systemImage)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .removingDefaultSidebarToggle()
        } detail: {
            content
                .background(AuxiliaryWindowStyle.contentBackground)
                .navigationTitle(L10n.tr("Ion Settings"))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView(L10n.tr("Loading Settings…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text(L10n.tr("Unable to Load Settings"))
                    .font(.title2)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .loaded:
            VStack(spacing: 0) {
                if model.selectedSection == .advanced {
                    advancedContent
                } else {
                    settingsList
                }
                Divider()
                actionBar
            }
        }
    }

    private var settingsList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if !model.configurationErrors.isEmpty {
                    configurationErrorBanner
                }
                if model.selectedSection == .general {
                    generalSettings
                } else if model.selectedSection == .appearance {
                    AppearancePreview(
                        theme: model.editableValue(
                            for: model.item(for: "theme")!
                        ),
                        fontFamily: model.editableValue(
                            for: model.item(for: "font-family")!
                        ),
                        fontSize: model.editableValue(
                            for: model.item(for: "font-size")!
                        ),
                        preview: Ghostty.Settings.themePreview(
                            for: model.editableValue(
                                for: model.item(for: "theme")!
                            ),
                            scheme: NSApplication.shared.effectiveAppearance
                                .ghosttyColorScheme
                        )
                    )
                }
                if model.selectedSection == .appearance || model.selectedSection == .terminal {
                    groupedSettings
                }
            }
            .padding(24)
        }
        // Each section starts at the top; the shared model retains unsaved settings.
        .id(model.selectedSection)
    }

    private var groupedSettings: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(model.selectedGroups) { group in
                settingsGroup(group.title) {
                    ForEach(model.items(in: group)) { item in
                        settingRow(item)
                        if item.id != model.items(in: group).last?.id { Divider() }
                    }
                    if group == .clipboard {
                        Divider()
                        terminalGuidance.padding(.vertical, 12)
                    }
                }
            }
        }
    }

    private func settingRow(_ item: SettingsViewModel.Item) -> some View {
        SettingsRow(
            item: item,
            value: Binding(
                get: { model.editableValue(for: model.item(for: item.id) ?? item) },
                set: {
                    if $0.isEmpty && (
                        item.descriptor.key == "theme" ||
                            item.descriptor.key == "font-family"
                    ) {
                        model.reset(key: item.descriptor.key)
                    } else {
                        model.setValue(
                            $0,
                            for: item.descriptor.key
                        )
                    }
                }
            ),
            themeNames: model.themeNames,
            fontFamilies: model.fontFamilies,
            error: model.fieldErrors[item.descriptor.key],
            onReset: { model.reset(key: item.descriptor.key) }
        )
        .disabled(!model.canEditTerminalSettings)
    }

    private func isNotification(_ item: SettingsViewModel.Item) -> Bool {
        item.id.hasPrefix("notify-on-command-finish") || item.id == "bell-features"
    }

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: 24) {
            settingsGroup(L10n.tr("Application Language")) {
                AppLanguagePicker()
            }
            settingsGroup(L10n.tr("Startup and Exit")) {
                ForEach(model.selectedItems.filter { !isNotification($0) }) { item in
                    settingRow(item)
                    Divider()
                }
                Text(L10n.tr("Restores window layout and folders, not running processes."))
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
            }
            settingsGroup(L10n.tr("Notifications and Bell")) {
                ForEach(model.selectedItems.filter { isNotification($0) }) { item in
                    settingRow(item)
                    Divider()
                }
            }
            settingsGroup(L10n.tr("File Preview")) {
                SFTPHighlighterSettingsSummary()
            }
        }
    }

    private func settingsGroup<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
                .auxiliarySurface()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var terminalGuidance: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(
                L10n.tr("Clipboard access controls terminal applications, including ") +
                    L10n.tr("OSC 52 requests. Keep paste protection enabled unless ") +
                    L10n.tr("you trust pasted multi-line commands.")
            )
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var advancedContent: some View {
        Form {
            Section(L10n.tr("Configuration Files")) {
                LabeledContent(L10n.tr("Main configuration")) {
                    HStack {
                        Text(model.mainConfigPath)
                            .textSelection(.enabled)
                        Button(L10n.tr("Open")) {
                            model.openConfigurationFile(
                                path: model.mainConfigPath
                            )
                        }
                    }
                }
                if model.explicitConfigPath == nil {
                    LabeledContent(L10n.tr("Graphical settings")) {
                        HStack {
                            Text(Ghostty.Settings.guiConfigPath)
                                .textSelection(.enabled)
                            Button(L10n.tr("Open")) {
                                model.openConfigurationFile(
                                    path: Ghostty.Settings.guiConfigPath
                                )
                            }
                        }
                    }
                }
            }

            Section(L10n.tr("Configuration")) {
                HStack {
                    Button(L10n.tr("Reload Configuration")) {
                        model.reload(app: appDelegate.ghostty)
                    }
                    Button(L10n.tr("Export Effective Configuration…")) {
                        model.exportEffectiveConfiguration(
                            config: appDelegate.ghostty.config
                        )
                    }
                }
            }

            Section(L10n.tr("Diagnostics")) {
                if model.configurationErrors.isEmpty {
                    Label(
                        L10n.tr("No configuration errors."),
                        systemImage: "checkmark.circle"
                    )
                    .foregroundStyle(.secondary)
                } else {
                    ForEach(
                        Array(model.configurationErrors.enumerated()),
                        id: \.offset
                    ) { _, error in
                        Text(error)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var configurationErrorBanner: some View {
        Label(
            L10n.tr("\(model.configurationErrors.count) configuration ") +
                L10n.tr("error(s) require attention."),
            systemImage: "exclamationmark.triangle.fill"
        )
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 16)
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            if model.explicitConfigPath != nil {
                Label(L10n.tr("External configuration, read-only"), systemImage: "lock")
                    .foregroundStyle(.secondary)
            } else if model.isValidationPending {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.tr("Validating…"))
                    .foregroundStyle(.secondary)
            } else if !model.fieldErrors.isEmpty {
                Label(
                    L10n.tr("Fix the highlighted settings before saving."),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.red)
            } else if let validationMessage = model.validationMessage {
                Label(
                    validationMessage,
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.red)
                .lineLimit(2)
            } else if let statusMessage = model.statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }

            Spacer()
            Button(L10n.tr("Reset Terminal Configuration")) {
                showsResetAllConfirmation = true
            }
            .buttonStyle(AuxiliaryActionButtonStyle(primary: false))
            .disabled(model.items.allSatisfy { $0.guiValue == nil })

            Button(L10n.tr("Save Terminal Configuration")) {
                model.save(app: appDelegate.ghostty)
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(AuxiliaryActionButtonStyle(primary: true))
            .disabled(!model.canEditTerminalSettings || !model.isDirty || model.hasValidationErrors)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

private struct SettingsRow: View {
    let item: SettingsViewModel.Item
    @Binding var value: String
    let themeNames: [String]
    let fontFamilies: [String]
    let error: String?
    let onReset: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.descriptor.title)
                    .font(.headline)
                Text(item.descriptor.description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 24)
            VStack(alignment: .trailing, spacing: 4) {
                editor
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.trailing)
                }
                Text(sourceText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(effectText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if item.guiValue != nil {
                    Button(L10n.tr("Reset"), action: onReset)
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            .frame(maxWidth: 280, alignment: .trailing)
        }
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var editor: some View {
        switch item.descriptor.valueKind {
        case .boolean:
            Toggle("", isOn: Binding(
                get: { value == "true" },
                set: { value = $0 ? "true" : "false" }
            ))
            .labelsHidden()

        case .optionalBoolean, .enumeration:
            Picker("", selection: $value) {
                ForEach(options, id: \.self) { option in
                    Text(optionTitle(option)).tag(option)
                }
            }
            .labelsHidden()
            .frame(minWidth: 150)

        case .unsignedInteger, .float:
            if item.descriptor.key == "background-opacity" {
                HStack(spacing: 8) {
                    Slider(
                        value: numericBinding(defaultValue: 1),
                        in: 0...1,
                        step: 0.05
                    )
                    .frame(width: 130)
                    Text("\(Int(numericValue(defaultValue: 1) * 100))%")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
            } else if item.descriptor.key == "scrollback-limit-bytes" {
                HStack(spacing: 6) {
                    TextField("", text: $value)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                    Text(L10n.tr("bytes"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                TextField("", text: $value)
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
            }

        case .duration:
            HStack(spacing: 8) {
                TextField("5s", text: $value)
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                Text(L10n.tr("e.g. 5s"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .theme:
            Picker("", selection: $value) {
                ForEach(themeOptions, id: \.self) { theme in
                    Text(theme.isEmpty ? L10n.tr("Underlying Configuration") : theme)
                        .tag(theme)
                }
            }
            .labelsHidden()
            .frame(minWidth: 190)

        case .stringList where item.descriptor.key == "font-family":
            Picker("", selection: $value) {
                ForEach(fontOptions, id: \.self) { family in
                    Text(
                        family.isEmpty
                            ? L10n.tr("Underlying Configuration")
                            : family
                    )
                        .font(family.isEmpty ? nil : .custom(family, size: 13))
                        .tag(family)
                }
            }
            .labelsHidden()
            .frame(minWidth: 190)

        case .backgroundBlur:
            Picker("", selection: $value) {
                ForEach(backgroundBlurOptions, id: \.self) { option in
                    Text(optionTitle(option)).tag(option)
                }
            }
            .labelsHidden()
            .frame(minWidth: 190)

        case .flags:
            VStack(alignment: .leading, spacing: 7) {
                ForEach(item.descriptor.options, id: \.self) { option in
                    Toggle(
                        optionTitle(option),
                        isOn: flagBinding(option)
                    )
                }
            }
            .frame(minWidth: 190, alignment: .leading)

        default:
            Text(value.isEmpty ? L10n.tr("Default") : value)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private var options: [String] {
        if item.descriptor.key == "window-theme" {
            return item.descriptor.options.filter { $0 != "ghostty" }
        }
        if item.descriptor.key == "copy-on-select" {
            return item.descriptor.options.filter { $0 != "clipboard" }
        }
        return item.descriptor.options
    }

    private var themeOptions: [String] {
        uniqueOptions(current: value, values: [""] + themeNames)
    }

    private var fontOptions: [String] {
        uniqueOptions(current: value, values: [""] + fontFamilies)
    }

    private var backgroundBlurOptions: [String] {
        uniqueOptions(
            current: value,
            values: [
                "false",
                "true",
                "macos-glass-regular",
                "macos-glass-clear"
            ]
        )
    }

    private func uniqueOptions(
        current: String,
        values: [String]
    ) -> [String] {
        var result: [String] = []
        for value in [current] + values where !result.contains(value) {
            result.append(value)
        }
        return result
    }

    private func numericValue(defaultValue: Double) -> Double {
        Double(value) ?? defaultValue
    }

    private func numericBinding(defaultValue: Double) -> Binding<Double> {
        Binding(
            get: { numericValue(defaultValue: defaultValue) },
            set: { value = String(format: "%.2f", $0) }
        )
    }

    private func flagBinding(_ option: String) -> Binding<Bool> {
        Binding(
            get: {
                SettingsViewModel.enabledFlags(
                    from: value,
                    options: item.descriptor.options
                ).contains(option)
            },
            set: { enabled in
                var flags = SettingsViewModel.enabledFlags(
                    from: value,
                    options: item.descriptor.options
                )
                if enabled {
                    flags.insert(option)
                } else {
                    flags.remove(option)
                }
                value = SettingsViewModel.flagsValue(
                    enabled: flags,
                    options: item.descriptor.options
                )
            }
        )
    }

    private func optionTitle(_ option: String) -> String {
        if item.descriptor.key == "window-theme" {
            switch option {
            case "auto": return L10n.tr("Follow Terminal Theme")
            case "system": return L10n.tr("Follow macOS")
            default: break
            }
        }
        switch option {
        case "default": return L10n.tr("Default")
        case "bell": return L10n.tr("Bell")
        case "notify": return L10n.tr("System notification")
        default:
            return L10n.string(option.replacingOccurrences(of: "-", with: " ").capitalized)
        }
    }

    private var sourceText: String {
        if item.resetPending {
            return L10n.tr("Reset pending")
        }
        switch item.source {
        case .guiOverride:
            return L10n.tr("Graphical settings")
        case .otherConfiguration:
            return L10n.tr("Other configuration")
        case .defaultOrEquivalent:
            return L10n.tr("Default or equivalent")
        case .unknown:
            return L10n.tr("Unknown source")
        }
    }

    private var effectText: String {
        switch item.descriptor.macOSEffect {
        case .live:
            return L10n.tr("Applies immediately")
        case .newSurface:
            return L10n.tr("Applies to new terminals")
        case .appRestart:
            return L10n.tr("Requires restart")
        case .unsupported:
            return L10n.tr("Unsupported")
        }
    }
}

private struct AppearancePreview: View {
    let theme: String
    let fontFamily: String
    let fontSize: String
    let preview: Ghostty.ThemePreview?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.tr("Terminal Preview"))
                    .font(.headline)
                Spacer()
                Text(theme.isEmpty ? L10n.tr("Default theme") : theme)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 0) {
                    Text("$ ")
                        .foregroundStyle(paletteColor(2))
                    Text("echo ")
                        .foregroundStyle(paletteColor(4))
                    Text("\"Welcome to Ion\"")
                        .foregroundStyle(paletteColor(3))
                }
                HStack(spacing: 0) {
                    Text("Welcome")
                    Text(" to ")
                        .foregroundStyle(paletteColor(6))
                    Text("Ion")
                        .foregroundStyle(paletteColor(5))
                    Text(" ")
                    Text(" ")
                        .foregroundStyle(cursorForeground)
                        .background(cursorBackground)
                }
                Text(L10n.tr("selected text"))
                    .foregroundStyle(selectionForeground)
                    .background(selectionBackground)
                paletteSwatches
                    .padding(.top, 2)
            }
            .font(previewFont)
            .foregroundStyle(foreground)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(16)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .padding(.bottom, 18)
    }

    private var paletteSwatches: some View {
        HStack(spacing: 5) {
            ForEach(0..<16, id: \.self) { index in
                RoundedRectangle(cornerRadius: 2)
                    .fill(paletteColor(index))
                    .frame(width: 18, height: 12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(foreground.opacity(0.18), lineWidth: 1)
                    )
            }
        }
        .frame(height: 14)
    }

    private var previewFontSize: CGFloat {
        CGFloat(Double(fontSize) ?? 13)
    }

    private var previewFont: Font {
        fontFamily.isEmpty
            ? .system(size: previewFontSize, design: .monospaced)
            : .custom(fontFamily, size: previewFontSize)
    }

    private var background: Color {
        preview.map { Color(settingsRGB: $0.background) } ?? .clear
    }

    private var foreground: Color {
        preview.map { Color(settingsRGB: $0.foreground) } ?? .primary
    }

    private var cursorBackground: Color {
        preview.map { Color(settingsRGB: $0.cursorBackground) } ?? .primary
    }

    private var cursorForeground: Color {
        preview.map { Color(settingsRGB: $0.cursorForeground) } ??
            Color(nsColor: .textBackgroundColor)
    }

    private var selectionBackground: Color {
        preview.map { Color(settingsRGB: $0.selectionBackground) } ??
            Color(nsColor: .selectedTextBackgroundColor).opacity(0.35)
    }

    private var selectionForeground: Color {
        preview.map { Color(settingsRGB: $0.selectionForeground) } ??
            .primary
    }

    private func paletteColor(_ index: Int) -> Color {
        guard let preview, preview.palette.indices.contains(index) else {
            return .secondary
        }
        return Color(settingsRGB: preview.palette[index])
    }
}

private extension Color {
    init(settingsRGB color: Ghostty.SettingRGBColor) {
        self.init(
            red: Double(color.red) / 255,
            green: Double(color.green) / 255,
            blue: Double(color.blue) / 255
        )
    }
}

@MainActor
final class SettingsController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsController()

    private let model = SettingsViewModel()
    private var contentInstalled = false

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 600),
            styleMask: [
                .titled,
                .closable,
                .fullSizeContentView,
            ],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("Ion Settings")
        WindowAppearanceCoordinator.shared.bind(window)
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = true
        window.center()
        window.setFrameAutosaveName("IonSettings")
        // Apply after restoring the saved position so old resizable frames do
        // not override this window's fixed content size.
        AuxiliaryWindowChrome.apply(to: window, contentSize: AuxiliaryWindowChrome.settingsSize)
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(appDelegate: AppDelegate) {
        guard let window else { return }
        if !contentInstalled {
            window.contentView = NSHostingView(
                rootView: SettingsView(model: model)
                    .environmentObject(appDelegate)
            )
            contentInstalled = true
            AuxiliaryWindowChrome.apply(to: window, contentSize: AuxiliaryWindowChrome.settingsSize)
        } else if !window.isVisible {
            model.load(config: appDelegate.ghostty.config, explicitConfigPath: appDelegate.ghostty.configPath)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        model.discardDraft()
    }
}

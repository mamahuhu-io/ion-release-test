import SwiftUI

extension AppLanguage {
    var displayName: String {
        self == .system ? L10n.tr("System Default") : nativeName
    }
}

struct AppLanguageRestartNotice: View {
    @ObservedObject var preferences: AppLanguagePreferences = .shared

    var body: some View {
        if preferences.requiresRestart {
            Label(
                L10n.tr("Saved as \(preferences.targetLanguage.displayName). Reopen Ion to apply it."),
                systemImage: "arrow.clockwise.circle"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("language.restart")
        }
    }
}

#if os(macOS)
struct AppLanguagePicker: View {
    @ObservedObject private var preferences = AppLanguagePreferences.shared
    @State private var showsConfirmation = false

    private var selection: Binding<AppLanguage> {
        Binding(get: { preferences.selection }, set: { value in
            if preferences.select(value) != .unchanged { showsConfirmation = true }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("Language")).font(.headline)
                    Text(L10n.tr("Saved automatically on this device."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 24)
                languageChoices.labelsHidden().pickerStyle(.menu).frame(width: 180)
            }
            .padding(.vertical, 14)
            AppLanguageRestartNotice(preferences: preferences)
        }
        .onAppear { preferences.reload() }
        .modifier(AppLanguageSaveConfirmation(preferences: preferences, showsConfirmation: $showsConfirmation))
        .accessibilityIdentifier("settings.language")
    }

    private var languageChoices: some View {
        Picker(L10n.tr("Language"), selection: selection) {
            ForEach(AppLanguage.allCases) { language in
                Text(verbatim: language.displayName).tag(language)
            }
        }
    }
}

#endif

private struct AppLanguageSaveConfirmation: ViewModifier {
    @ObservedObject var preferences: AppLanguagePreferences
    @Binding var showsConfirmation: Bool

    func body(content: Content) -> some View {
        content
        .alert(
            preferences.requiresRestart
                ? L10n.tr("Language saved. Reopen Ion to apply it.")
                : L10n.tr("Language preference saved."),
            isPresented: $showsConfirmation
        ) {
            Button(L10n.tr("OK"), role: .cancel) {}
        } message: {
            if preferences.requiresRestart {
                #if os(macOS)
                Text(L10n.tr("Selected: \(preferences.targetLanguage.displayName). Fully quit Ion with Command-Q, then open it again. Your current sessions will stay open until you quit."))
                #else
                Text(L10n.tr("Selected: \(preferences.targetLanguage.displayName). Close Ion from the app switcher, then open it again. Finish your SSH work before closing the app."))
                #endif
            } else {
                Text(L10n.tr("The selected preference matches the current interface language. No restart is needed."))
            }
        }
    }
}

#if os(iOS)
struct AppLanguageSettingsView: View {
    @ObservedObject private var preferences = AppLanguagePreferences.shared
    @State private var showsConfirmation = false

    var body: some View {
        Form {
            Section(L10n.tr("Current Interface Language")) {
                Text(verbatim: preferences.runningLanguage.displayName)
                    .font(.body.weight(.medium))
                    .accessibilityIdentifier("language.current")
            }
            Section {
                ForEach(AppLanguage.allCases) { language in
                    languageRow(language)
                }
            } header: {
                Text(L10n.tr("Choose Language"))
            } footer: {
                Text(L10n.tr("Saved automatically on this device."))
            }
            Section(L10n.tr("Apply Status")) {
                VStack(alignment: .leading, spacing: 10) {
                    if preferences.requiresRestart {
                        Label(L10n.tr("Pending Reopen"), systemImage: "arrow.clockwise.circle")
                            .font(.headline).foregroundStyle(.orange)
                        Text(L10n.tr("Saved as \(preferences.targetLanguage.displayName)."))
                        Text(L10n.tr("Close Ion from the app switcher, then open it again to apply this language. Finish your SSH work before closing the app."))
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Label(L10n.tr("Applied"), systemImage: "checkmark.circle")
                            .font(.headline)
                        Text(L10n.tr("The selected preference matches the current interface language. No restart is needed."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .accessibilityIdentifier(preferences.requiresRestart ? "language.restart" : "language.applied")
            }
        }
        .navigationTitle(L10n.tr("Application Language"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { preferences.reload() }
        .modifier(AppLanguageSaveConfirmation(preferences: preferences, showsConfirmation: $showsConfirmation))
    }

    private func languageRow(_ language: AppLanguage) -> some View {
        let selected = preferences.selection == language
        return Button {
            if preferences.select(language) != .unchanged { showsConfirmation = true }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: language.displayName)
                    if language == .system {
                        Text(L10n.tr("System default language: \(preferences.systemLanguage.displayName)"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold)).foregroundStyle(.tint)
                    .opacity(selected ? 1 : 0).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(selected ? L10n.tr("Selected") : L10n.tr("Not Selected"))
        .accessibilityIdentifier("language.option." + language.rawValue)
    }
}
#endif

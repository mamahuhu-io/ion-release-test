import Combine
import Foundation

@MainActor
final class AppLanguagePreferences: ObservableObject {
    enum ChangeResult { case unchanged, saved, restartRequired }

    static let shared = AppLanguagePreferences()
    @Published private(set) var selection: AppLanguage
    let runningLanguage: AppLanguage
    private let systemPreferredLanguages: [String]
    private let defaults: UserDefaults

    init(
        defaults: UserDefaults = .standard,
        runningLanguage: AppLanguage = L10n.language,
        systemPreferredLanguages: [String] = L10n.systemPreferredLanguages
    ) {
        self.defaults = defaults
        self.runningLanguage = runningLanguage
        self.systemPreferredLanguages = systemPreferredLanguages
        selection = AppLanguage.load(from: defaults)
    }

    var systemLanguage: AppLanguage { AppLanguage.system.resolved(preferredLanguages: systemPreferredLanguages) }
    var targetLanguage: AppLanguage { selection.resolved(preferredLanguages: systemPreferredLanguages) }
    var requiresRestart: Bool { targetLanguage != runningLanguage }

    func select(_ language: AppLanguage) -> ChangeResult {
        guard language != selection else { return .unchanged }
        language.save(to: defaults)
        selection = language
        return requiresRestart ? .restartRequired : .saved
    }

    func reload() { selection = AppLanguage.load(from: defaults) }
}

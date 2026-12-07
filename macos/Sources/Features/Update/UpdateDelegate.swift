import Sparkle
import Cocoa

extension UpdateDriver: SPUUpdaterDelegate {
    /// Release builds inject the owning public GitHub repository before signing.
    static func validatedRepository(_ repository: String?, publicKey: String?) -> String? {
        guard let repository, let publicKey,
              repository.range(of: #"\A[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\z"#, options: .regularExpression) != nil,
              !repository.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              let key = Data(base64Encoded: publicKey), key.count == 32
        else { return nil }
        return repository
    }

    static var releaseRepository: String? {
        validatedRepository(
            Bundle.main.object(forInfoDictionaryKey: "IONUpdateRepository") as? String,
            publicKey: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        )
    }

    static var releaseFeedURL: String? {
        releaseRepository.map { "https://github.com/\($0)/releases/latest/download/appcast.xml" }
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        Self.releaseFeedURL
    }

    /// Called when an update is scheduled to install silently,
    /// which occurs when `auto-update = download`.
    ///
    /// When `auto-update = check`, Sparkle will call the corresponding
    /// delegate method on the responsible driver instead.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        viewModel.state = .installing(.init(
            appcastItem: item,
            retryTerminatingApplication: immediateInstallHandler
        ))
        AppDelegate.logger.info("Version: \(item.displayVersionString) installed silently, waiting for relaunch...")
        // Even when hasUnobtrusiveTarget is false, we don't show the alert immediately.
        // We wait until the user manually checks for updates or relaunches.
        return true
    }
}

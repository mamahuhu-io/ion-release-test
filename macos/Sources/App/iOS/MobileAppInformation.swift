import Foundation

enum MobileAppInformation {
    static let privacyURL = URL(string: "https://ion.mamahuhu.io/privacy")!
    static let supportEmail = "support@mamahuhu.io"
    static let supportURL = URL(string: "mailto:support@mamahuhu.io")!
    static let policyDate = "2026-11-10"

    struct PrivacySection: Identifiable {
        let id: String
        let title: String
        let body: String
    }

    static var privacySections: [PrivacySection] {
        [
            .init(id: "operator", title: L10n.tr("Operator and Contact"),
                  body: L10n.tr("Ion for iPhone and iPad is provided by Mamahuhu. For privacy questions, contact support@mamahuhu.io. This policy covers the mobile app; the macOS app has additional local terminal and file features.")),
            .init(id: "local", title: L10n.tr("Local Data and Credentials"),
                  body: L10n.tr("Ion stores host settings, groups, tags, favorites, recent connection records and interface preferences on this device. Imported private keys and local server trust records are stored in this device's Keychain. A configured vault stores its contents encrypted. Passwords and key passphrases are saved only when you choose to save them.")),
            .init(id: "ssh", title: L10n.tr("Your SSH Servers"),
                  body: L10n.tr("When you connect, Ion sends authentication data and terminal input over SSH to the server you select and displays its responses. Commands run on that server. Its operator controls server-side logging and retention. Ion does not send your private key material to the SSH server; public-key authentication uses signatures.")),
            .init(id: "cloud", title: L10n.tr("Optional iCloud Sync"),
                  body: L10n.tr("iCloud sync is off until you enable it. It stores encrypted SSH vault data in the private CloudKit database of your Apple Account and exchanges it with devices you connect to the same vault. Host details and organization are synchronized. Login passwords and key passphrases are included only for connections where you explicitly enable credential sharing. Private key contents, local key paths, server trust records, terminal appearance and recent connection records are not included in the sync payload.")),
            .init(id: "webdav", title: L10n.tr("Optional WebDAV Sync"),
                  body: L10n.tr("If you choose WebDAV, Ion sends encrypted SSH vault data to the HTTPS server you configure. The WebDAV server password is stored in this device’s Keychain and is not included in the vault. Turning off sync keeps the remote vault; manage the stored copy on your server.")),
            .init(id: "telemetry", title: L10n.tr("Diagnostics and Tracking"),
                  body: L10n.tr("Ion does not include advertising or usage analytics and does not automatically upload terminal contents, clipboard contents, credentials or diagnostic logs to Mamahuhu. Apple may process platform diagnostics according to your device settings. Information you voluntarily send to support is used to handle your request; do not send passwords or private keys.")),
            .init(id: "permissions", title: L10n.tr("Permissions and Files"),
                  body: L10n.tr("Local network access is used to reach servers you choose. File access is limited to app data and files you select for import. Face ID or device authentication can protect access to local secrets; Ion does not receive biometric templates or your device passcode. Copy and paste use the system clipboard when requested.")),
            .init(id: "control", title: L10n.tr("Your Choices and Data Removal"),
                  body: L10n.tr("You can edit or delete hosts and server trust records in Ion and turn off iCloud sync in its settings. Deleting a synchronized host can propagate to linked devices. Turning off sync does not delete the cloud vault. Removing the app does not guarantee deletion of Keychain items, iCloud data, device backups or server logs. Manage iCloud data and device backups through Apple's settings and contact support for guidance if needed.")),
            .init(id: "services", title: L10n.tr("External Services and Policy Changes"),
                  body: L10n.tr("SSH servers, Apple iCloud and your mail or browser apps process data under their own terms. Opening the policy website or contacting support is your choice. Material changes to Ion's data handling will be reflected in an updated policy. Mamahuhu does not sell terminal content or credentials.")),
        ]
    }

    static func version(in bundle: Bundle = .main) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }
}

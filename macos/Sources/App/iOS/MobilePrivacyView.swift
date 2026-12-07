#if os(iOS)
import SwiftUI

struct MobilePrivacyView: View {
    var body: some View {
        List {
            Section {
                Text(L10n.tr("Last updated: \(MobileAppInformation.policyDate)"))
                    .font(.footnote).foregroundStyle(.secondary)
                Link(L10n.tr("Privacy Policy Website"), destination: MobileAppInformation.privacyURL)
                Link(MobileAppInformation.supportEmail, destination: MobileAppInformation.supportURL)
            }
            ForEach(MobileAppInformation.privacySections) { section in
                Section(section.title) {
                    Text(section.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle(L10n.tr("Privacy Policy"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.privacy")
    }
}
#endif

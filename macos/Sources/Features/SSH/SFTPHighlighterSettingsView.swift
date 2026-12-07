#if os(macOS)
import AppKit
import SwiftUI

@MainActor
struct SFTPHighlighterSettingsSummary: View {
    @ObservedObject private var settings = SFTPHighlighterSettings.shared
    @State private var showsManagement = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("Text Highlighting")).font(.headline)
                Text(L10n.tr("Optional extension. Saved automatically on this device."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 24)
            VStack(alignment: .trailing, spacing: 6) {
                Text(settings.busy ? L10n.tr("Checking…") :
                    settings.enabled && settings.info != nil
                        ? L10n.tr("Enabled: \(settings.info!.name)") : L10n.tr("Plain text"))
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                Button(L10n.tr("Manage…")) { showsManagement = true }
            }
        }
        .padding(.vertical, 14)
        .sheet(isPresented: $showsManagement) {
            SFTPHighlighterManagementView(settings: settings)
                .fixedSFTPSheetChrome()
        }
    }
}

@MainActor
struct SFTPHighlighterManagementView: View {
    @ObservedObject var settings: SFTPHighlighterSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                SFTPHighlighterSettingsView(settings: settings)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button(L10n.tr("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 400)
    }
}

@MainActor struct SFTPHighlighterSettingsView: View {
    @ObservedObject var settings: SFTPHighlighterSettings = .shared
    @State private var confirm = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("File preview highlighting")).font(.headline)
            Toggle(L10n.tr("Use highlighter extension"), isOn: Binding(get: { settings.enabled }, set: { settings.setEnabled($0) }))
                .disabled(settings.info == nil || settings.busy)
            Text(settings.path.isEmpty ? L10n.tr("No extension selected") : settings.path).font(.caption).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack {
                Button(L10n.tr("Choose executable…")) {
                    let panel = NSOpenPanel(); WindowAppearanceCoordinator.prepareModal(panel); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
                    panel.prompt = L10n.tr("Select"); panel.message = L10n.tr("Choose a standalone macOS highlighter executable. Selecting does not run it.")
                    if panel.runModal() == .OK, let url = panel.url { settings.select(url.path) }
                }
                Button(settings.info != nil ? L10n.tr("Test again") : settings.identity?.official == true ? L10n.tr("Verify and test") : L10n.tr("Trust and test…")) {
                    if settings.canRetestWithoutConfirmation { settings.trustAndTest() } else { confirm = true }
                }.disabled(settings.identity == nil || settings.busy)
                Button(L10n.tr("Remove configuration")) { settings.remove() }.disabled(settings.path.isEmpty)
            }.controlSize(.small)
            if settings.busy { ProgressView().controlSize(.small) }
            Text(settings.status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("Saved automatically. Optional standalone Mach-O executable, up to 64 MiB. Custom programs run with your user permissions; no sandbox is implied."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .alert(L10n.tr("Trust this custom program?"), isPresented: $confirm) {
            Button(L10n.tr("Trust and test")) { settings.trustAndTest() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("It will receive preview text when enabled and can access files and network with your user permissions. Trust only programs you recognize. Testing first runs its capability command and an empty built-in sample.\n\n\(settings.path)"))
        }
    }
}
#endif

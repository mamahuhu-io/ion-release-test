import AppKit
import SwiftUI

struct SSHSyncExtensionSettingsView: View {
    @ObservedObject var registry: SSHSyncExtensionRegistry
    let done: () -> Void
    @State private var confirmTrust = false
    @State private var removing: SSHSyncExtensionInstallation?
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("Sync Extensions")).font(.title2.bold())
            Text(L10n.tr("Extensions transport encrypted vault data. They run with your user permissions, without an Ion-provided system sandbox."))
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(registry.installations) { record in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.name).font(.headline)
                                Text(L10n.tr("Custom extension · explicitly trusted")).font(.caption).foregroundStyle(.secondary)
                                Text(record.identity.path).font(.caption).lineLimit(2).textSelection(.enabled)
                            }
                            Spacer()
                            Button(L10n.tr("Remove…")) { removing = record }.disabled(registry.busy)
                        }
                    }
                    if registry.installations.isEmpty {
                        Text(L10n.tr("No verified sync extensions.")).foregroundStyle(.secondary)
                    }
                    Divider()
                    Button(L10n.tr("Choose executable…")) {
                        let panel = NSOpenPanel(); WindowAppearanceCoordinator.prepareModal(panel)
                        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
                        panel.message = L10n.tr("Choose a standalone macOS sync executable or a signed sync extension app. Selecting inspects it without running it.")
                        if panel.runModal() == .OK, let url = panel.url {
                            error = nil
                            operation = Task { await registry.select(url.path) }
                        }
                    }.disabled(registry.busy)
                    if let candidate = registry.candidate {
                        Text(candidate.path).font(.caption).textSelection(.enabled)
                        Text(L10n.tr("Custom publisher. Only trust a program you recognize."))
                            .font(.caption).foregroundStyle(.secondary)
                        Button(L10n.tr("Trust and Verify…")) { confirmTrust = true }.disabled(registry.busy)
                    }
                    if registry.busy { ProgressView(L10n.tr("Checking extension…")).controlSize(.small) }
                    Text(registry.status).font(.callout).textSelection(.enabled)
                    if let error { Text(error).foregroundStyle(.red) }
                    Text(L10n.tr("This verifies and registers the executable. Use Sync Destination in Personal SSH Vault to configure a server, test it, and explicitly select it."))
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button(L10n.tr("Done"), action: done).keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 560, height: 440).fixedSFTPSheetChrome()
        .onDisappear { operation?.cancel(); registry.cancel() }
        .alert(L10n.tr("Trust and run this sync extension?"), isPresented: $confirmTrust) {
            Button(L10n.tr("Cancel"), role: .cancel) { }
            Button(L10n.tr("Trust and Verify")) { operation = Task { await registry.trustAndInstall() } }
        } message: {
            Text(L10n.tr("The program will run its capability command now. Later, if configured, it can receive encrypted vault data and the selected service's credentials. It has your user permissions and may access local files or the network. Trust only programs you recognize."))
        }
        .confirmationDialog(L10n.tr("Remove extension registration?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(L10n.tr("Remove"), role: .destructive) {
                guard let record = removing else { return }
                do { try registry.remove(record.provider); error = nil } catch { self.error = SSHSyncExtensionError.invalid.localizedDescription }
                removing = nil
            }
            Button(L10n.tr("Cancel"), role: .cancel) { removing = nil }
        } message: { Text(L10n.tr("Local vault and cloud data are kept. Targets using this extension will stop syncing until it is verified again.")) }
    }
}

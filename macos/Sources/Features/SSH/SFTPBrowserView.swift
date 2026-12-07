#if os(macOS)
import AppKit
import SwiftUI

struct SFTPBrowserView: View {
    @ObservedObject var model: SFTPBrowserModel
    var terminalLabel: String?
    var close: (() -> Void)?
    @State private var pathInput = ""

    private var canBrowse: Bool { model.session.acceptsNewOperations && !model.isLoading }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                connectionHeader
                Divider()
                browserControls
                searchControls
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(2)

            if model.session.isTerminalEnded {
                Text(model.session.state == .draining ?
                     L10n.tr("Terminal SSH has exited. Accepted tasks can finish or be cancelled in Transfers. No new file operations are allowed.") :
                     L10n.tr("Terminal SSH has exited. Reconnect using SSH Host Manager to browse files."))
                    .font(.caption).foregroundColor(.secondary)
                Text(L10n.tr("Last directory listing · read only")).font(.caption).foregroundColor(.secondary)
                fileList.disabled(true)
            } else if !model.session.acceptsNewOperations {
                Text(model.session.state == .connecting ?
                     L10n.tr("Complete SSH login in the terminal to browse files.") :
                     L10n.tr("This connection is unavailable. Reconnect using SSH Host Manager."))
                    .foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let error = model.errorMessage {
                    SFTPInlineNotice(title: L10n.tr("Couldn’t open directory"), detail: error,
                        actionTitle: L10n.tr("Retry"), action: model.refresh)
                }
                if model.isLoading {
                    ProgressView(L10n.tr("Loading directory…")).frame(maxWidth: .infinity)
                }
                SFTPUploadDropArea(model: model, content: fileList, preview: previewSelection) { filename in
                    guard canBrowse, let entry = model.visibleEntries.first(where: { $0.filename == filename }) else { return }
                    if entry.attributes.isRegularFile { preview(entry) } else { model.enter(entry) }
                }
                    .frame(minHeight: 80, maxHeight: .infinity)
                    .overlay {
                        if model.uploadDropHover != nil { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2).allowsHitTesting(false) }
                    }
                    .overlay(alignment: .top) {
                        if let message = model.uploadDropHover {
                            Text(message).font(.caption).padding(8).frame(maxWidth: .infinity)
                                .background(.regularMaterial).allowsHitTesting(false)
                        }
                    }
                    .help(L10n.tr("Drop local files and folders here to upload to the current directory."))
                if model.isPreparingDroppedUpload {
                    HStack {
                        ProgressView(L10n.tr("Checking dropped items…")).controlSize(.small)
                        Button(L10n.tr("Cancel")) { model.cancelDroppedUpload() }.controlSize(.small)
                    }
                }
                if !model.isLoading && model.errorMessage == nil && model.visibleEntries.isEmpty {
                    Text(!model.searchQuery.isEmpty ? L10n.tr("No matching items in this directory.") :
                         model.showsHiddenFiles || model.entries.isEmpty ? L10n.tr("This directory is empty.") : L10n.tr("Only hidden files are present. Enable Show hidden files to view them.")).font(.caption).foregroundColor(.secondary)
                }
            }
            if model.refreshError != nil { refreshStatus }
            Divider()
            if !model.selectedEntries.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.selectionDescription)
                    if model.hiddenSelectionCount > 0 {
                        Text(L10n.tr("\(model.hiddenSelectionCount) selected item(s) hidden by filters. Download includes all selected items."))
                    }
                    Button(L10n.tr("Clear selection")) { model.selections = [] }.buttonStyle(.borderless)
                }.font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.operationError { SFTPInlineNotice(title: L10n.tr("File operation failed"), detail: error) }
            SFTPTransferSummaryView(queue: model.queue, session: model.session, refresh: model.refresh)
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: Binding(get: { model.pendingDroppedUpload }, set: { if $0 == nil { model.cancelDroppedUpload() } })) { intent in
            SFTPDroppedUploadConfirmation(model: model, intent: intent)
        }
        .onAppear { pathInput = model.path?.displayName ?? ""; model.resumeBrowsing() }
        .onDisappear { model.suspendBrowsing() }
        .onChange(of: model.path) { pathInput = $0?.displayName ?? "" }
        .onChange(of: model.errorMessage) { error in
            if error != nil { pathInput = model.path?.displayName ?? "" }
        }
    }

    private var refreshStatus: some View {
        HStack(spacing: 6) {
            if let error = model.refreshError {
                Text(L10n.tr("Couldn’t update directory.")).lineLimit(1).help(error)
                Button(L10n.tr("Details…")) { showError(L10n.tr("Couldn’t update directory"), detail: error) }.buttonStyle(.borderless)
                Button(L10n.tr("Retry")) { model.refresh() }.buttonStyle(.borderless).disabled(!model.session.acceptsNewOperations)
            }
            Spacer(minLength: 0)
        }
        .font(.caption).foregroundColor(.secondary)
        .frame(height: 18)
    }

    private var accountDescription: String? {
        guard let target = model.session.destination else { return nil }
        return target.user + "@" + target.hostname + ":" + String(target.port)
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            SFTPListSearchField(L10n.tr("Filter names in this directory"), query: $model.searchQuery)
            Text(L10n.tr("Showing \(model.visibleEntries.count) of \(model.listedEntryCount) items"))
                .font(.caption).foregroundColor(.secondary)
                .help(L10n.tr("Filters the loaded directory only. Does not search subdirectories or file contents."))
        }
    }

    private var connectionStatus: String {
        switch model.session.state {
        case .connecting: return L10n.tr("Connecting")
        case .ready: return L10n.tr("Connected")
        case .draining: return L10n.tr("Finishing tasks")
        case .ended: return L10n.tr("Session ended")
        case .disconnected: return L10n.tr("Disconnected")
        case .failed: return L10n.tr("Unavailable")
        }
    }

    private var connectionHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.tr("Remote files")).font(.headline)
                Spacer(minLength: 4)
                if let close {
                    Button(action: close) { Image(systemName: "sidebar.right").frame(width: 24, height: 24) }
                        .buttonStyle(.borderless)
                        .help(L10n.tr("Hide remote files (⌘⇧B). Transfers continue."))
                        .accessibilityLabel(L10n.tr("Hide remote files"))
                }
            }
            if let terminalLabel {
                Text(terminalLabel).font(.caption).foregroundColor(.secondary)
            }
            HStack(spacing: 8) {
                Text(model.session.alias).font(.subheadline).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled).help(model.session.alias).layoutPriority(1)
                Spacer(minLength: 0)
                Text(connectionStatus).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    .help(model.session.state.rawValue)
            }
            if let accountDescription {
                Text(accountDescription).font(.caption).foregroundColor(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(accountDescription)
            }
        }
        .help(L10n.tr("File access uses the original SSH login account, even after sudo or su."))
    }

    private var browserControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { model.goUp() } label: { Image(systemName: "arrow.up") }
                    .help(L10n.tr("Parent directory")).accessibilityLabel(L10n.tr("Parent directory"))
                    .disabled(!canBrowse || model.path == nil || model.path?.bytes == Data([47]))
                TextField(L10n.tr("Remote path"), text: $pathInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.navigate(text: pathInput) }
                    .disabled(!model.session.acceptsNewOperations)
                    .accessibilityLabel(L10n.tr("Remote directory path"))
                Button { model.refresh() } label: {
                    Image(systemName: "arrow.clockwise")
                        .opacity(model.showsRefreshIndicator ? 0 : 1)
                        .overlay {
                            if model.showsRefreshIndicator { ProgressView().controlSize(.mini) }
                        }
                        .frame(width: 16, height: 16)
                }
                    .help(model.showsRefreshIndicator ? L10n.tr("Updating directory in the background") : L10n.tr("Refresh directory"))
                    .accessibilityLabel(model.showsRefreshIndicator ? L10n.tr("Updating directory") : L10n.tr("Refresh directory"))
                    .disabled(!canBrowse)
            }
            HStack {
                Toggle(L10n.tr("Follow terminal"), isOn: $model.followsTerminalDirectory)
                    .disabled(!model.session.acceptsNewOperations)
                    .accessibilityLabel(L10n.tr("Follow terminal directory"))
                    .help(L10n.tr("Follow the terminal's reported directory. Manual navigation pauses following."))
                Spacer(minLength: 4)
                Toggle(L10n.tr("Hidden files"), isOn: $model.showsHiddenFiles)
                    .accessibilityLabel(L10n.tr("Show hidden files"))
            }.font(.caption)
            if model.followsTerminalDirectory && model.terminalDirectory == nil {
                Text(model.terminalDirectoryMessage).font(.caption2).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(L10n.tr("Upload…"), action: chooseUpload)
                    .disabled(!canBrowse || model.path == nil)
                Button(model.selectedEntries.isEmpty ? L10n.tr("Download…") : L10n.tr("Download (\(model.selectedEntries.count))…"), action: chooseDownload)
                    .disabled(!canBrowse || model.selectedEntries.isEmpty)
                Menu(L10n.tr("More")) {
                    Button(L10n.tr("Preview text…")) { if let entry = model.selectedEntry { preview(entry) } }
                        .disabled(model.selections.count != 1 || model.selectedEntry?.attributes.isRegularFile != true)
                    Button(L10n.tr("Synchronize directory…")) {
                        if let root = model.path { SFTPDirectorySyncWindowController.show(session: model.session, root: root, queue: model.queue) }
                    }
                    Divider()
                    Button(L10n.tr("New directory…")) { promptName(entry: nil) }
                    Button(L10n.tr("Rename…")) { if let entry = model.selectedEntry { promptName(entry: entry) } }
                        .disabled(model.selections.count != 1)
                    Button(L10n.tr("Delete…")) { if let entry = model.selectedEntry { confirmDelete(entry) } }
                        .disabled(model.selections.count != 1)
                }.disabled(!canBrowse || model.path == nil)
            }.controlSize(.small).font(.caption)
        }
    }

    private var fileList: some View {
        GeometryReader { geometry in
            List(selection: $model.visibleSelections) {
                ForEach(model.visibleEntries, id: \.filename) { entry in
                    HStack(spacing: 8) {
                        Image(systemName: entry.attributes.isDirectory ? "folder" :
                              entry.attributes.isSymbolicLink ? "link" : "doc")
                            .foregroundColor(.secondary).frame(width: 16)
                        Text(entry.displayName).foregroundColor(.primary).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                        Spacer(minLength: 0)
                        if entry.attributes.isSymbolicLink { Text(L10n.tr("Link")).font(.caption).foregroundColor(.secondary) }
                        if geometry.size.width >= 300, let size = entry.attributes.size, !entry.attributes.isDirectory {
                            Text(SFTPTransferMetrics.size(size)).font(.caption).foregroundColor(.secondary)
                                .monospacedDigit().frame(width: 66, alignment: .trailing)
                        }
                        if geometry.size.width >= 600, let date = entry.attributes.modificationDate {
                            Text(date, format: .dateTime.year().month().day().hour().minute())
                                .font(.caption).foregroundColor(.secondary).frame(width: 140, alignment: .trailing)
                        }
                    }
                    .padding(.vertical, 3)
                    .background(SFTPFileRowAnchor(filename: entry.filename))
                    .help(entryDetails(entry))
                    .contentShape(Rectangle())
                    .tag(entry.filename)
                    .contextMenu {
                        if entry.attributes.isRegularFile { Button(L10n.tr("Preview text…")) { preview(entry) } }
                        if entry.attributes.isDirectory || entry.attributes.isSymbolicLink {
                            Button(L10n.tr("Open directory")) { model.enter(entry) }
                        }
                        Button(L10n.tr("Download…")) { chooseDownload(entry) }
                        Button(L10n.tr("Details…")) { showError(entry.displayName, detail: entryDetails(entry)) }
                    }
                }
            }
            .disabled(model.isLoading)
            .accessibilityLabel(L10n.tr("Remote files"))
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.clear)
            .frame(minHeight: 80, maxHeight: .infinity)
            .onExitCommand { model.cancelLoading() }
            .onCommand(#selector(NSText.selectAll(_:))) { model.selectAllVisibleEntries() }
            .onMoveCommand { direction in
                if direction == .right, let entry = model.visibleEntries.first(where: { model.selections.contains($0.filename) }) { model.enter(entry) }
                if direction == .left { model.goUp() }
            }
        }
    }

    private func entryDetails(_ entry: SFTPEntry) -> String {
        var parts = [entry.displayName]
        parts.append(entry.attributes.isDirectory ? L10n.tr("Directory") : entry.attributes.isSymbolicLink ? L10n.tr("Symbolic link") : L10n.tr("File"))
        if !entry.attributes.isDirectory, let size = entry.attributes.size { parts.append(SFTPTransferMetrics.size(size)) }
        if let date = entry.attributes.modificationDate { parts.append(date.formatted(date: .numeric, time: .standard)) }
        return parts.joined(separator: "\n")
    }
    private func showError(_ title: String, detail: String) {
        let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window, surfaceID: model.session.surfaceID); alert.messageText = title; alert.informativeText = detail
        alert.addButton(withTitle: L10n.tr("OK")); alert.runModal()
    }

    private func previewSelection() -> Bool {
        let ids = model.visibleSelections
        let selected = model.visibleEntries.filter { ids.contains($0.filename) }
        guard selected.count == 1, let entry = selected.first, entry.attributes.isRegularFile, canBrowse else { return false }
        preview(entry)
        return true
    }

    private func preview(_ entry: SFTPEntry) {
        guard canBrowse, entry.attributes.isRegularFile, let directory = model.path,
              let path = try? directory.appending(component: entry.filename) else { return }
        SFTPTextPreviewWindowController.show(request: .init(session: model.session, remote: path), queue: model.queue)
    }

    private func chooseUpload() {
        guard let directory = model.path else { return }
        let panel = NSOpenPanel(); WindowAppearanceCoordinator.prepareModal(panel, surfaceID: model.session.surfaceID)
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.tr("Upload")
        panel.message = L10n.tr("Upload files and folders to \(model.session.alias). Conflicts will wait for confirmation in the queue.")
        let session = model.session
        panel.begin { response in
            guard response == .OK else { return }
            model.uploadSelection(panel.urls, directory: directory, session: session)
        }
    }

    private func chooseDownload() {
        let files = model.selectedEntries
        if files.count == 1 && !files[0].attributes.isDirectory && !files[0].attributes.isSymbolicLink { chooseDownload(files[0]); return }
        guard !files.isEmpty, let directory = model.path else { return }
        let panel = NSOpenPanel(); WindowAppearanceCoordinator.prepareModal(panel, surfaceID: model.session.surfaceID)
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = L10n.tr("Download here")
        let session = model.session
        panel.begin { response in
            guard response == .OK, let folder = panel.url else { return }
            model.downloadSelection(files, directory: directory, folder: folder, session: session)
        }
    }

    private func chooseDownload(_ entry: SFTPEntry) {
        guard let directory = model.path else { return }
        if entry.attributes.isDirectory || entry.attributes.isSymbolicLink {
            let panel = NSOpenPanel(); WindowAppearanceCoordinator.prepareModal(panel, surfaceID: model.session.surfaceID)
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.prompt = L10n.tr("Download here")
            let session = model.session
            panel.begin { response in
                guard response == .OK, let folder = panel.url else { return }
                model.downloadSelection([entry], directory: directory, folder: folder, session: session)
            }
            return
        }
        let panel = NSSavePanel(); WindowAppearanceCoordinator.prepareModal(panel, surfaceID: model.session.surfaceID)
        panel.nameFieldStringValue = String(data: entry.filename, encoding: .utf8) ?? "remote-file"
        panel.prompt = L10n.tr("Download")
        panel.message = L10n.tr("Download from \(model.session.alias). Conflicts will wait for confirmation in the queue.")
        let session = model.session
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            model.downloadBatch([entry], directory: directory, destinations: [url], accessURL: nil, session: session)
        }
    }
    private func promptName(entry: SFTPEntry?) {
        guard let directory = model.path else { return }
        let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window, surfaceID: model.session.surfaceID)
        alert.messageText = entry == nil ? L10n.tr("New remote directory") : L10n.tr("Rename remote item")
        alert.informativeText = L10n.tr("Host: \(model.session.alias)\nDirectory: \(directory.displayName)\nCurrent item: \(entry?.displayName ?? "—")\nExisting destinations will not be replaced.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = entry.flatMap { String(data: $0.filename, encoding: .utf8) } ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: entry == nil ? L10n.tr("Create") : L10n.tr("Rename"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let entry { model.rename(entry, name: field.stringValue, directory: directory) } else { model.createDirectory(name: field.stringValue, directory: directory) }
    }

    private func confirmDelete(_ entry: SFTPEntry) {
        guard let directory = model.path, let target = try? directory.appending(component: entry.filename) else { return }
        let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window, surfaceID: model.session.surfaceID)
        alert.alertStyle = .warning
        alert.messageText = L10n.tr("Delete remote item?")
        alert.informativeText = L10n.tr("Host: \(model.session.alias)\nPath: \(target.displayName)\nDeletion cannot be undone. Only files, symbolic links and empty directories can be deleted.")
        alert.addButton(withTitle: L10n.tr("Delete"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { model.delete(entry, directory: directory) }
    }

}
#endif

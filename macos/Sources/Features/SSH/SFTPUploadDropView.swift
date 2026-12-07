#if os(macOS)
import AppKit
import SwiftUI

/// A native parent receives file-URL drags while the hosted list retains normal clicks, selection and scrolling.
struct SFTPUploadDropArea<Content: View>: NSViewRepresentable {
    let model: SFTPBrowserModel
    let content: Content
    var preview: () -> Bool = { false }
    var activate: (Data) -> Void = { _ in }
    func makeNSView(context: Context) -> Destination { Destination(model: model, content: content, preview: preview, activate: activate) }
    func updateNSView(_ view: Destination, context: Context) {
        view.model = model; view.preview = preview; view.activate = activate
        view.host.update(content: content, version: model.fileListVersion)
    }
    static func dismantleNSView(_ view: Destination, coordinator: ()) {
        view.unregisterDraggedTypes(); view.keyboard.stop(); view.mouse.stop(); view.model = nil
    }

    final class Destination: NSView {
        weak var model: SFTPBrowserModel?
        let host: SFTPFileListHost<Content>
        var preview: () -> Bool
        let keyboard = SFTPPreviewKeyboardMonitor()
        let mouse = SFTPFileListMouseMonitor()
        var activate: (Data) -> Void
        init(model: SFTPBrowserModel, content: Content, preview: @escaping () -> Bool, activate: @escaping (Data) -> Void) {
            self.model = model; self.preview = preview; self.activate = activate
            host = SFTPFileListHost(content: content, version: model.fileListVersion)
            super.init(frame: .zero)
            addSubview(host)
            registerForDraggedTypes([.fileURL, .URL, .string] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        }
        required init?(coder: NSCoder) { nil }
        override func layout() { super.layout(); host.frame = bounds }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            keyboard.stop(); mouse.stop()
            if window != nil {
                keyboard.start(owner: host) { [weak self] in self?.preview() ?? false }
                mouse.start(owner: host) { [weak self] filename in self?.activateAfterNativeSelection(filename) }
            }
        }
        private func activateAfterNativeSelection(_ filename: Data) {
            let rows = host.version.rows, path = model?.path, sessionID = model?.session.id
            weak var originalWindow = window
            // Let AppKit finish the release and native selection before opening a preview/directory.
            Task { @MainActor [weak self] in
                guard let self, let originalWindow, self.window === originalWindow,
                      self.host.version.rows == rows, self.model?.fileListVersion.rows == rows, self.model?.path == path,
                      self.model?.session.id == sessionID, originalWindow.attachedSheet == nil else { return }
                self.activate(filename)
            }
        }
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { proposal(sender) }
        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { proposal(sender) }
        override func draggingExited(_ sender: (any NSDraggingInfo)?) { model?.setUploadDropHover(nil) }
        override func draggingEnded(_ sender: any NSDraggingInfo) { model?.setUploadDropHover(nil) }
        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !proposal(sender).isEmpty }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            defer { model?.setUploadDropHover(nil) }
            guard let model, model.canReceiveUploadDrop, let directory = model.path else { return false }
            let session = model.session
            do {
                let urls = try SFTPDropPasteboard.read(sender.draggingPasteboard)
                return model.receiveDroppedURLs(urls, directory: directory, session: session)
            } catch { model.droppedUploadFailed(error); return false }
        }

        private func proposal(_ sender: any NSDraggingInfo) -> NSDragOperation {
            guard let model else { return [] }
            guard SFTPDropPasteboard.canRead(sender.draggingPasteboard) else {
                model.setUploadDropHover(L10n.tr("Only local files and folders can be dropped here.")); return []
            }
            guard model.canReceiveUploadDrop, let directory = model.path else {
                model.setUploadDropHover(L10n.tr("Wait for an available connection and directory before dropping files.")); return []
            }
            guard sender.draggingSourceOperationMask.contains(.copy) else {
                model.setUploadDropHover(L10n.tr("This drop source does not allow copying files.")); return []
            }
            model.setUploadDropHover(L10n.tr("Upload to \(model.session.alias) · \(directory.displayName)"))
            return .copy
        }

    }
}

struct SFTPDroppedUploadConfirmation: View {
    @ObservedObject var model: SFTPBrowserModel
    let intent: SFTPDroppedUpload
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Upload dropped items?")).font(.headline)
            Text(L10n.tr("Host: \(intent.session.alias)"))
            if let destination = intent.session.destination {
                Text(L10n.tr("Account: \(destination.user)@\(destination.hostname):\(destination.port)"))
            } else { Text(L10n.tr("Account: Original SSH login account")) }
            Text(L10n.tr("Destination: \(intent.directory.displayName)")).textSelection(.enabled)
                .lineLimit(3).help(intent.directory.displayName).fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("\(intent.fileCount) file(s) · \(intent.folderCount) folder(s)"))
            if intent.folderCount > 0 { Text(L10n.tr("Folder contents and total size will be counted during scanning.")) }
            if intent.mergedCount > 0 { Text(L10n.tr("\(intent.mergedCount) duplicate or nested item(s) merged; each source will be uploaded once.")) }
            if intent.linkCount > 0 { Text(L10n.tr("\(intent.linkCount) symbolic link(s) will be skipped.")) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(intent.sources.enumerated()), id: \.offset) { _, url in
                        Text(url.path).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxHeight: 120)
            Text(L10n.tr("Upload uses this destination even if the terminal changes directory. Existing files will wait for overwrite confirmation in Transfers."))
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { model.cancelDroppedUpload() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Upload")) { model.confirmDroppedUpload(intent.id) }.keyboardShortcut(.defaultAction)
                    .disabled(!model.canConfirmDroppedUpload)
            }
        }.padding(20).frame(width: 460).fixedSize(horizontal: false, vertical: true)
            .fixedSFTPSheetChrome()
    }
}
#endif

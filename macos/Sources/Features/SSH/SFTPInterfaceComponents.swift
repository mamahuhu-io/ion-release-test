#if os(macOS)
import AppKit
import SwiftUI

/// Keep the cause and next action visible; long diagnostic text is available by click.
struct SFTPInlineNotice: View {
    let title: String
    let detail: String
    var color: Color = .red
    var actionTitle: String?
    var action: (() -> Void)?
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundColor(color)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(detail).font(.caption).foregroundColor(.secondary).lineLimit(2)
                Spacer(minLength: 0)
                if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.borderless).fixedSize() }
                Button(L10n.tr("Details…")) { showsDetails = true }.buttonStyle(.borderless)
                    .fixedSize().accessibilityLabel(L10n.tr("Details: ") + title)
            }.font(.caption)
        }
        .popover(isPresented: $showsDetails, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.headline)
                ScrollView { Text(detail).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(maxHeight: 240)
                Button(L10n.tr("Copy details")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(detail, forType: .string) }
            }.padding(14).frame(width: 360)
        }
    }
}

struct SFTPPathLabel: View {
    let title: String
    let path: String
    var body: some View {
        Text(title + ": " + path).font(.caption).foregroundColor(.secondary)
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
            .contextMenu {
                Button(L10n.tr("Copy ") + title.lowercased() + L10n.tr(" path")) {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string)
                }
            }
    }
}
#endif

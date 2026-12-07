#if os(macOS)
import SwiftUI

struct SFTPListSearchField: View {
    let title: String
    @Binding var query: String

    init(_ title: String, query: Binding<String>) {
        self.title = title
        _query = query
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(title, text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(title)
            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .disabled(query.isEmpty)
                .accessibilityLabel(L10n.tr("Clear filter"))
                .help(L10n.tr("Clear filter"))
        }
    }
}
#endif

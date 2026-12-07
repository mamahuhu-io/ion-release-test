#if os(macOS)
import AppKit
import SwiftUI

struct SFTPTextPreviewView: View {
    private struct Jump: Equatable {
        let row: Int
        var localColumn = 0
        var remoteColumn = 0
        let token = UUID()
        func renewed() -> Self { .init(row: row, localColumn: localColumn, remoteColumn: remoteColumn) }
    }
    @ObservedObject var model: SFTPTextPreviewModel
    @StateObject private var scrollLink = SFTPTextScrollLink()
    @State private var query = ""
    @State private var searchVisible = false
    @State private var informationVisible = false
    @State private var extensionSettingsVisible = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var wraps = true
    @State private var navigation = SFTPTextNavigation()
    @State private var locating = false
    @State private var navigationFailed = false
    @State private var cycleMessage: String?
    @State private var targetGeometry: SFTPTextTargetGeometry?
    @State private var destination: Jump?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let rows = model.layout.rows
        let search = model.layout.search(query)
        let matches = search.targets
        return VStack(alignment: .leading, spacing: 0) {
            toolbar
                .padding(10)
            if searchVisible { searchBar(matches).padding(.horizontal, 10).padding(.bottom, 8) }
            if let message = model.message {
                SFTPInlineNotice(title: model.content == nil ? L10n.tr("Preview unavailable") : L10n.tr("Preview notice"), detail: message, color: .orange,
                    actionTitle: model.content == nil && model.canRead && !model.isLoading ? L10n.tr("Retry") : nil, action: { model.load() })
                    .padding(.horizontal, 10).padding(.bottom, 8)
            }
            if let message = model.diffMessage {
                SFTPInlineNotice(title: L10n.tr("Comparison unavailable"), detail: message, color: .orange)
                    .padding(.horizontal, 10).padding(.bottom, 8)
            }
            HStack(spacing: 6) {
                if model.request.presentation == .comparison { sideHeader(local: true) }
                sideHeader(local: model.request.presentation == .local)
            }.padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            textRows(rows, matches: searchVisible ? search.highlighted : [])
                .overlay {
                    if let emptyMessage { Text(emptyMessage).font(.callout).foregroundColor(.secondary).allowsHitTesting(false) }
                }
            Divider()
            statusBar.frame(height: 20).padding(.horizontal, 10).padding(.vertical, 6)
        }
        .sheet(isPresented: $informationVisible) { fileInformation }
        .sheet(isPresented: $extensionSettingsVisible) {
            SFTPHighlighterManagementView(settings: model.highlighter)
                .fixedSFTPSheetChrome()
        }
        .onAppear { model.load() }
        .onReceive(SSHSessionManager.shared.$sessions.dropFirst()) { sessions in
            if sessions[model.request.session.id]?.acceptsNewOperations != true { model.connectionChanged() }
        }
        .onChange(of: model.isLoading) { loading in
            if loading { destination = nil; navigation.reset(differences: 0); locating = false; navigationFailed = false; cycleMessage = nil }
        }
        .onChange(of: query) { _ in
            navigation.resetSearch(hasMatches: !matches.isEmpty)
            if let row = matches.first { jumpToSearch(row) }
        }
        .onChange(of: model.revision) { _ in
            navigation.reset(differences: model.layout.differences.count)
            cycleMessage = nil; navigationFailed = false
            if currentDifference != nil { jumpToDifference() } else if let row = matches.first { navigation.resetSearch(hasMatches: true); jumpToSearch(row) } else { destination = nil; locating = false }
        }
        .task(id: cycleMessage) {
            guard cycleMessage != nil else { return }
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            cycleMessage = nil
        }
    }

    private var currentDifference: SFTPTextDifference? {
        guard let index = navigation.differenceIndex, model.layout.differences.indices.contains(index) else { return nil }
        return model.layout.differences[index]
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if model.request.presentation == .comparison {
                Button { moveDifference(forward: false) } label: { Image(systemName: "chevron.up") }
                    .help(L10n.tr("Previous difference")).accessibilityLabel(L10n.tr("Previous difference")).disabled(model.layout.differences.isEmpty || model.isComparing)
                Text("\(model.isComparing ? 0 : (navigation.differenceIndex.map { $0 + 1 } ?? 0))/\(model.isComparing ? 0 : model.layout.differences.count)")
                    .font(.caption).monospacedDigit().help(currentDifference?.location ?? L10n.tr("Difference groups"))
                Button { moveDifference(forward: true) } label: { Image(systemName: "chevron.down") }
                    .help(L10n.tr("Next difference")).accessibilityLabel(L10n.tr("Next difference")).disabled(model.layout.differences.isEmpty || model.isComparing)
            }
            Spacer(minLength: 4)
            Button {
                if searchVisible { searchFocused = true } else { searchVisible = true }
            } label: { Image(systemName: "magnifyingglass") }
                .help(L10n.tr("Find text (⌘F)")).accessibilityLabel(L10n.tr("Find text")).keyboardShortcut("f", modifiers: .command)
            Toggle(L10n.tr("Wrap lines"), isOn: $wraps).toggleStyle(.button)
                .help(L10n.tr("Wrap long lines. When off, scroll horizontally inside each text pane; vertical scrolling stays aligned."))
            Button { model.load() } label: { Image(systemName: "arrow.clockwise") }
                .help(L10n.tr("Reload snapshot")).accessibilityLabel(L10n.tr("Reload snapshot")).disabled(!model.canRead || model.isLoading)
            Menu {
                Button(L10n.tr("File information…")) { informationVisible = true }
                Button(L10n.tr("Highlighter extension settings…")) { extensionSettingsVisible = true }
                Toggle(L10n.tr("Syntax highlighting"), isOn: $model.syntaxEnabled).disabled(model.highlighter.snapshot == nil)
                Picker(L10n.tr("Language"), selection: $model.syntaxLanguage) {
                    Text(L10n.tr("Automatic")).tag("auto")
                    ForEach(model.highlighter.info?.languages ?? []) { Text($0.name).tag($0.id) }
                }.disabled(model.highlighter.snapshot == nil)
                if model.request.presentation == .comparison { Toggle(L10n.tr("Ignore whitespace"), isOn: $model.ignoresWhitespace) }
                Divider()
                if let local = model.content?.local { Button(L10n.tr("Copy local text")) { copy(local) } }
                if let remote = model.content?.remote { Button(L10n.tr("Copy remote text")) { copy(remote) } }
                if model.request.comparison?.item.remote != nil || model.request.comparison == nil {
                    Button(L10n.tr("Download remote…")) { SFTPTextPreviewWindowController.download(model) }.disabled(!model.canRead)
                }
            } label: { Image(systemName: "ellipsis.circle") }
                .help(L10n.tr("More actions and file information")).accessibilityLabel(L10n.tr("More actions"))
                .menuStyle(.borderlessButton).fixedSize()
        }.controlSize(.small)
    }

    private func searchBar(_ matches: [Int]) -> some View {
        HStack {
            TextField(L10n.tr("Find text"), text: $query).textFieldStyle(.roundedBorder).focused($searchFocused)
                .onSubmit { moveSearch(matches, forward: true) }
                .onExitCommand { searchVisible = false; searchFocused = false }
                .task {
                    await Task.yield()
                    searchFocused = true
                }
            Text(query.isEmpty ? "" : L10n.tr("\(matches.isEmpty ? 0 : min((navigation.searchIndex ?? 0) + 1, matches.count))/\(matches.count) lines"))
                .font(.caption).monospacedDigit().fixedSize()
            Button { moveSearch(matches, forward: false) } label: { Image(systemName: "chevron.up") }
                .help(L10n.tr("Previous matching line")).accessibilityLabel(L10n.tr("Previous matching line")).disabled(matches.isEmpty)
            Button { moveSearch(matches, forward: true) } label: { Image(systemName: "chevron.down") }
                .help(L10n.tr("Next matching line")).accessibilityLabel(L10n.tr("Next matching line")).disabled(matches.isEmpty)
            Button { searchVisible = false; searchFocused = false } label: { Image(systemName: "xmark") }
                .help(L10n.tr("Close search (Esc)")).accessibilityLabel(L10n.tr("Close search"))
        }.controlSize(.small)
    }

    private func sideHeader(local: Bool) -> some View {
        let document = local ? model.content?.local : model.content?.remote
        let direction = model.request.comparison?.direction
        let source = local ? direction == .upload : direction == .download
        return HStack(spacing: 6) {
            Text((local ? L10n.tr("Local") : L10n.tr("Remote")) + (direction == nil ? "" : source ? L10n.tr(" · Source") : L10n.tr(" · Target")))
                .fontWeight(.medium)
            if let document, document.byteCount == 0 { Text(L10n.tr("Empty file · 0 B")).foregroundColor(.secondary) }
            Spacer(minLength: 4)
            if model.request.presentation != .comparison, let action = model.request.plannedAction {
                let missing = model.content == nil ? (local ? L10n.tr("Local-only in sync preview") : L10n.tr("Remote-only in sync preview")) :
                    (local ? L10n.tr("Remote does not exist") : L10n.tr("Local does not exist"))
                Text("\(missing) · \(action)")
                    .foregroundColor(model.request.comparison?.item.action == .delete ? .red : .secondary)
                    .lineLimit(1).truncationMode(.middle).help("\(missing) · \(action)")
            }
        }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if locating {
                ProgressView().controlSize(.mini)
                Text(L10n.tr("Locating…"))
            } else if navigationFailed {
                Text(L10n.tr("Target not visible")).foregroundColor(.orange)
                Button(L10n.tr("Locate again")) { if let target = destination { destination = target.renewed() } }.controlSize(.mini)
            } else if model.isLoading || model.isComparing {
                ProgressView().controlSize(.mini)
                Text(model.isLoading ? L10n.tr("Loading text…") : L10n.tr("Comparing…"))
                if model.isLoading { Button(L10n.tr("Cancel")) { model.cancelLoading() }.controlSize(.mini) }
            } else if let content = model.content {
                if model.request.presentation == .comparison {
                    if let difference = currentDifference, let index = navigation.differenceIndex {
                        Text(L10n.tr("Difference \(index + 1)/\(model.layout.differences.count) · \(difference.location)"))
                            .help(difference.location).layoutPriority(1)
                    } else { Text(model.diffMessage != nil ? L10n.tr("Comparison unavailable") : L10n.tr("No text differences")) }
                    if let local = content.local, let remote = content.remote {
                        Text(local.digest == remote.digest ? L10n.tr("Bytes match") : L10n.tr("Bytes differ"))
                            .foregroundColor(.secondary)
                    }
                } else { Text((model.request.presentation == .local ? content.local : content.remote)?.encoding ?? L10n.tr("Read only")) }
            } else { Text(L10n.tr("No text loaded")) }
            Spacer(minLength: 4)
            if let cycleMessage { Text(cycleMessage).foregroundColor(.secondary) }
            if model.request.presentation == .comparison && model.ignoresWhitespace {
                Text(L10n.tr("Ignoring whitespace")).foregroundColor(.orange)
                    .help(L10n.tr("Display only. This does not change the synchronization plan or byte comparison."))
            }
            Text(model.syntaxLabel).foregroundColor(.secondary).help(model.syntaxStatus)
            Text(L10n.tr("Snapshot · Read only")).foregroundColor(.secondary)
                .help(L10n.tr("Snapshot at load time. Reload to check later changes. − local only · + remote only · ≠ changed. Long lines use ↳ segments; original line numbers and copied text are preserved."))
        }.font(.caption).lineLimit(1)
    }

    private var fileInformation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("File information")).font(.headline)
            Text(L10n.tr("Host: \(model.request.session.alias)")).textSelection(.enabled)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let comparison = model.request.comparison {
                        documentInformation(L10n.tr("Local"), path: comparison.local.url.path, document: model.content?.local, expectedExists: comparison.item.local != nil)
                    }
                    documentInformation(L10n.tr("Remote"), path: model.request.remote.displayName, document: model.content?.remote,
                        expectedExists: model.request.comparison == nil || model.request.comparison?.item.remote != nil)
                    Text(L10n.tr("Read-only snapshot at load time. Reload to check later changes. Comparing text does not change the synchronization plan or overwrite files."))
                    if let action = model.request.plannedAction { Text(action) }
                    if model.request.presentation == .comparison {
                        Text(L10n.tr("Byte comparison includes encoding, line endings and the final newline. Ignore whitespace affects text display only."))
                        Text(L10n.tr("− local only · + remote only · ≠ changed."))
                    }
                    Text(L10n.tr("Long lines are shown in segments (↳); original line numbers and copied text are preserved."))
                    Text(L10n.tr("Highlighting: \(model.syntaxStatus)"))
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button(L10n.tr("Done")) { informationVisible = false }.keyboardShortcut(.defaultAction) }
        }.font(.callout).padding(20).frame(width: 520, height: 380)
            .fixedSFTPSheetChrome()
    }

    private func documentInformation(_ title: String, path: String, document: SFTPTextDocument?, expectedExists: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                Button(L10n.tr("Copy path")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(path, forType: .string)
                }
            }
            Text(path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let document {
                Text(L10n.tr("\(document.encoding) · \(document.lineEndings) · \(document.byteCount) B · \(document.lines.count) lines"))
                Text(document.byteCount == 0 ? L10n.tr("Empty file") : document.endsWithNewline ? L10n.tr("Ends with newline") : L10n.tr("No newline at end of file"))
            } else if !expectedExists {
                Text(model.content == nil ? L10n.tr("Not present in synchronization preview.") : L10n.tr("File does not exist on this side."))
            } else { Text(model.isLoading ? L10n.tr("Loading…") : L10n.tr("Text unavailable. See the preview notice for details.")) }
        }
    }

    private var emptyMessage: String? {
        guard let content = model.content else { return nil }
        switch model.request.presentation {
        case .local: return content.local?.byteCount == 0 ? L10n.tr("Empty file · 0 B") : nil
        case .remote: return content.remote?.byteCount == 0 ? L10n.tr("Empty file · 0 B") : nil
        case .comparison: return content.local?.byteCount == 0 && content.remote?.byteCount == 0 ? L10n.tr("Both files are empty · 0 B") : nil
        }
    }

    private func textRows(_ rows: [SFTPTextDisplayRow], matches: Set<Int>) -> some View {
        GeometryReader { geometry in
            let comparing = model.request.presentation == .comparison
            let stacked = comparing && geometry.size.width < 760
            let columns = comparing && !stacked ? 2 : 1
            let natural = CGFloat(model.layout.maximumWidth) * 14 + 80
            let width = max(150, geometry.size.width / CGFloat(columns) - 6)
            if !wraps {
                HStack(spacing: 0) {
                    if comparing {
                        unwrappedPane(rows, local: true, width: max(geometry.size.width / 2, natural), matches: matches)
                        Divider()
                    }
                    unwrappedPane(rows, local: model.request.presentation == .local, width: max(geometry.size.width / CGFloat(comparing ? 2 : 1), natural), matches: matches)
                }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
                .task(id: destination) {
                    guard let target = destination else { return }
                    locating = true; navigationFailed = false
                    for _ in 0..<12 {
                        guard !Task.isCancelled, destination == target else { return }
                        let localX = horizontalPosition(row: target.row, local: true, column: target.localColumn)
                        let remoteX = horizontalPosition(row: target.row, local: false, column: target.remoteColumn)
                        if scrollLink.reveal(row: target.row, localX: localX, remoteX: remoteX,
                            needsLocal: comparing || model.request.presentation == .local,
                            needsRemote: comparing || model.request.presentation == .remote) {
                            locating = false; return
                        }
                        do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                    }
                    locating = false; navigationFailed = true
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in
                                Group {
                                    if stacked {
                                        VStack(alignment: .leading, spacing: 0) {
                                            cell(row, local: true, width: width, highlight: matches.contains(row.id), label: L10n.tr("Local"))
                                            cell(row, local: false, width: width, highlight: matches.contains(row.id), label: L10n.tr("Remote"))
                                        }
                                    } else {
                                        HStack(alignment: .top, spacing: 6) {
                                            if comparing { cell(row, local: true, width: width, highlight: matches.contains(row.id)) }
                                            cell(row, local: model.request.presentation == .local, width: width, highlight: matches.contains(row.id))
                                        }
                                    }
                                }
                                .background {
                                    if let target = destination, target.row == row.id {
                                        GeometryReader { reader in
                                            Color.clear.preference(key: SFTPTextTargetFrameKey.self,
                                                value: SFTPTextTargetGeometry(token: target.token, frame: reader.frame(in: .named("textViewport"))))
                                        }.id(target.token)
                                    }
                                }.id(row.id)
                            }
                        }
                    }
                    .accessibilityLabel(L10n.tr("Read-only file text"))
                    .coordinateSpace(name: "textViewport")
                    .onPreferenceChange(SFTPTextTargetFrameKey.self) { targetGeometry = $0 }
                    .task(id: destination) {
                        guard let target = destination else { return }
                        locating = true; navigationFailed = false
                        for attempt in 0..<8 {
                            guard !Task.isCancelled, destination == target else { return }
                            let frame = targetGeometry?.token == target.token ? targetGeometry?.frame : nil
                            let anchor: UnitPoint = (frame?.height ?? 0) > geometry.size.height * 0.6 ? .top : UnitPoint(x: 0, y: 0.28)
                            proxy.scrollTo(target.row, anchor: anchor)
                            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                            if let measured = targetGeometry, measured.token == target.token,
                               measured.frame.minY >= -1, measured.frame.minY < geometry.size.height * 0.8 {
                                locating = false; return
                            }
                            if attempt == 7 { locating = false; navigationFailed = true }
                        }
                    }
                }
            }
        }.background(Color(nsColor: .textBackgroundColor))
        .task(id: wraps) {
            guard let target = destination else { return }
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            guard !Task.isCancelled, destination == target else { return }
            destination = target.renewed()
        }
    }

    private func unwrappedPane(_ rows: [SFTPTextDisplayRow], local: Bool, width: CGFloat, matches: Set<Int>) -> some View {
        GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        cell(row, local: local, width: width, highlight: matches.contains(row.id))
                            .frame(height: 20).id(row.id)
                    }
                }.background(SFTPTextScrollObserver(link: scrollLink, local: local))
            }
            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
            .accessibilityLabel(local ? L10n.tr("Local text — independent horizontal scrolling") : L10n.tr("Remote text — independent horizontal scrolling"))
        }.frame(maxWidth: .infinity)
    }

    private func cell(_ row: SFTPTextDisplayRow, local: Bool, width: CGFloat, highlight: Bool, label: String? = nil) -> some View {
        let selected = currentDifference?.rows.contains(row.id) == true
        let first = currentDifference?.firstRow == row.id
        let text = local ? row.local : row.remote
        let number = local ? row.localLine : row.remoteLine
        let color: Color = row.kind == .changed ? .yellow : row.kind == .removed ? .red : row.kind == .added ? .green : .clear
        let symbol = row.kind == .changed ? "≠" : row.kind == .removed && local ? "−" : row.kind == .added && !local ? "+" : " "
        let selectionMarker = selected && first ? "▶" : ""
        let sideLabel = label.map { $0 + " " } ?? ""
        let lineNumber = number.map { String($0) } ?? ""
        let continuationMarker = row.segment > 0 && number != nil ? "↳" : ""
        let gutterText = selectionMarker + sideLabel + lineNumber + continuationMarker + symbol
        return HStack(alignment: .top, spacing: 6) {
            Text(gutterText)
                .foregroundColor(selected ? .accentColor : .secondary).fontWeight(selected ? .semibold : .regular)
                .frame(minWidth: label == nil ? 44 : 90, alignment: .trailing)
            Text(styled(text ?? " ", row: row, local: local)).textSelection(.enabled).fixedSize(horizontal: !wraps, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 2).padding(.horizontal, 3)
        .frame(width: width, alignment: .leading)
        .background(highlight ? Color.orange.opacity(0.28) : color.opacity(0.16))
        .overlay(alignment: .leading) { if selected { Rectangle().fill(Color.accentColor).frame(width: 3).allowsHitTesting(false) } }
        .overlay(alignment: .top) { if selected && first { Rectangle().fill(Color.accentColor).frame(height: 1).allowsHitTesting(false) } }
        .overlay(alignment: .bottom) {
            if selected && row.id == (currentDifference?.rows.upperBound ?? 0) - 1 {
                Rectangle().fill(Color.accentColor).frame(height: 1).allowsHitTesting(false)
            }
        }
    }

    private func styled(_ text: String, row: SFTPTextDisplayRow, local: Bool) -> AttributedString {
        var value = AttributedString(text)
        let syntax = local ? model.localSyntax : model.remoteSyntax
        let spans = syntax?.fragment(line: local ? row.localLine : row.remoteLine, range: local ? row.localRange : row.remoteRange) ?? []
        for span in spans {
            guard let range = Range(span.range, in: text), let attributed = Range(range, in: value) else { continue }
            value[attributed].foregroundColor = syntaxColor(span.role)
        }
        return value
    }
    private func syntaxColor(_ role: String) -> Color {
        if colorScheme == .dark {
            switch role {
            case "keyword": return Color(nsColor: .systemPink)
            case "string": return Color(nsColor: .systemGreen)
            case "number": return Color(nsColor: .systemOrange)
            case "comment": return .secondary
            case "property": return Color(nsColor: .systemTeal)
            case "function": return Color(nsColor: .systemBlue)
            default: return Color(nsColor: .systemPurple)
            }
        }
        switch role {
        case "keyword": return Color(red: 0.60, green: 0.12, blue: 0.35)
        case "string": return Color(red: 0.13, green: 0.39, blue: 0.21)
        case "number": return Color(red: 0.60, green: 0.31, blue: 0.06)
        case "comment": return Color(red: 0.40, green: 0.42, blue: 0.45)
        case "property": return Color(red: 0.05, green: 0.38, blue: 0.46)
        case "function": return Color(red: 0.08, green: 0.34, blue: 0.65)
        default: return Color(red: 0.45, green: 0.20, blue: 0.66)
        }
    }

    private func moveDifference(forward: Bool) {
        let wrapped = navigation.moveDifference(count: model.layout.differences.count, forward: forward)
        cycleMessage = wrapped ? (forward ? L10n.tr("Back to first difference") : L10n.tr("Back to last difference")) : nil
        jumpToDifference()
    }
    private func jumpToDifference() {
        guard let difference = currentDifference else { return }
        destination = Jump(row: difference.firstRow, localColumn: difference.column, remoteColumn: difference.column)
    }
    private func moveSearch(_ targets: [Int], forward: Bool) {
        navigation.moveSearch(count: targets.count, forward: forward)
        if let index = navigation.searchIndex { jumpToSearch(targets[index]) }
    }
    private func jumpToSearch(_ row: Int) {
        guard let item = model.layout.rows.first(where: { $0.id == row }) else { return }
        func column(_ text: String?) -> Int {
            guard let text, let match = text.range(of: query, options: .caseInsensitive) else { return 0 }
            return NSRange(match, in: text).location
        }
        destination = Jump(row: row, localColumn: column(item.local), remoteColumn: column(item.remote))
    }
    private func horizontalPosition(row: Int, local: Bool, column: Int) -> CGFloat {
        guard let item = model.layout.rows.first(where: { $0.id == row }), let text = local ? item.local : item.remote else { return 0 }
        let prefix = (text as NSString).substring(to: min(column, text.utf16.count))
        return 56 + (prefix as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]).width
    }
    private func copy(_ document: SFTPTextDocument) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(document.lines.joined(separator: "\n") + (document.endsWithNewline ? "\n" : ""), forType: .string)
    }
}

private struct SFTPTextTargetGeometry: Equatable {
    let token: UUID
    let frame: CGRect
}
private struct SFTPTextTargetFrameKey: PreferenceKey {
    static var defaultValue: SFTPTextTargetGeometry? { nil }
    static func reduce(value: inout SFTPTextTargetGeometry?, nextValue: () -> SFTPTextTargetGeometry?) { value = nextValue() ?? value }
}

/// Independent horizontal positions, with equal-height rows kept vertically aligned.
private final class SFTPTextScrollLink: ObservableObject {
    weak var local: NSScrollView?
    weak var remote: NSScrollView?
    private var updating = false

    func reveal(row: Int, localX: CGFloat, remoteX: CGFloat, needsLocal: Bool, needsRemote: Bool) -> Bool {
        guard !needsLocal || local != nil, !needsRemote || remote != nil else { return false }
        updating = true
        defer { updating = false }
        for (scroll, x) in [(needsLocal ? local : nil, localX), (needsRemote ? remote : nil, remoteX)] {
            guard let scroll else { continue }
            let clip = scroll.contentView, size = clip.bounds.size
            guard size.height > 0, let document = scroll.documentView, document.frame.height >= CGFloat(row + 1) * 20 else { return false }
            let point = NSPoint(x: max(0, min(document.frame.width - size.width, x - size.width * 0.3)),
                y: max(0, min(document.frame.height - size.height, CGFloat(row) * 20 - size.height * 0.28)))
            clip.scroll(to: point); scroll.reflectScrolledClipView(clip)
            let y = CGFloat(row) * 20 - clip.bounds.origin.y
            guard y >= -1, y < size.height else { return false }
        }
        return true
    }

    func changed(_ source: NSScrollView) {
        guard !updating, let target = source === local ? remote : local else { return }
        let y = source.contentView.bounds.origin.y
        guard abs(target.contentView.bounds.origin.y - y) > 0.5 else { return }
        updating = true
        target.contentView.scroll(to: NSPoint(x: target.contentView.bounds.origin.x, y: y))
        target.reflectScrolledClipView(target.contentView)
        updating = false
    }
}

private struct SFTPTextScrollObserver: NSViewRepresentable {
    let link: SFTPTextScrollLink
    let local: Bool
    func makeNSView(context: Context) -> ObserverView { ObserverView(link: link, local: local) }
    func updateNSView(_ view: ObserverView, context: Context) { view.attach() }
    static func dismantleNSView(_ view: ObserverView, coordinator: ()) { view.stop() }

    final class ObserverView: NSView {
        let link: SFTPTextScrollLink
        let local: Bool
        private weak var scroll: NSScrollView?
        private var token: NSObjectProtocol?
        init(link: SFTPTextScrollLink, local: Bool) { self.link = link; self.local = local; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stop() } else { DispatchQueue.main.async { [weak self] in self?.attach() } }
        }
        func attach() {
            guard window != nil, let enclosing = enclosingScrollView, enclosing !== scroll else { return }
            stop(); scroll = enclosing
            if local { link.local = enclosing } else { link.remote = enclosing }
            enclosing.scrollerStyle = .legacy
            enclosing.autohidesScrollers = false
            enclosing.hasHorizontalScroller = true
            enclosing.contentView.postsBoundsChangedNotifications = true
            token = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                object: enclosing.contentView, queue: .main) { [weak self] _ in
                guard let self, let scroll = self.scroll else { return }
                self.link.changed(scroll)
            }
        }
        func stop() {
            if let token { NotificationCenter.default.removeObserver(token); self.token = nil }
            if local && link.local === scroll { link.local = nil }
            if !local && link.remote === scroll { link.remote = nil }
            scroll = nil
        }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }
}

@MainActor
final class SFTPTextPreviewWindowController: NSWindowController, NSWindowDelegate {
    private struct Key: Hashable {
        let context: SFTPTextPreviewRequest.WindowContext
        let queue: ObjectIdentifier
    }
    private static var controllers: [Key: SFTPTextPreviewWindowController] = [:]
    private let key: Key
    private let model: SFTPTextPreviewModel
    private init(request: SFTPTextPreviewRequest, queue: SFTPTransferQueue) {
        key = Key(context: request.windowContext, queue: ObjectIdentifier(queue))
        model = SFTPTextPreviewModel(request: request, queue: queue)
        let hosting = NSHostingController(rootView: SFTPTextPreviewView(model: model)); hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        let filename = request.remote.displayName.components(separatedBy: "/").last ?? request.remote.displayName
        window.title = L10n.tr("\(filename) · \(request.session.alias) · Read only")
        window.setContentSize(NSSize(width: request.presentation == .comparison ? 1100 : 780, height: 740))
        window.contentMinSize = NSSize(width: 640, height: 560)
        SFTPWindowChrome.apply(to: window, role: .text)
        window.isReleasedWhenClosed = false
        window.isRestorable = false; window.tabbingMode = .disallowed
        super.init(window: window); window.delegate = self; window.center()
    }
    required init?(coder: NSCoder) { nil }
    static func show(request: SFTPTextPreviewRequest, queue: SFTPTransferQueue) {
        guard request.session.acceptsNewOperations else { return }
        let key = Key(context: request.windowContext, queue: ObjectIdentifier(queue))
        if let existing = controllers[key] {
            if let window = existing.window { WindowAppearanceCoordinator.shared.bind(window, surfaceID: request.session.surfaceID) }
            existing.showWindow(nil); existing.window?.makeKeyAndOrderFront(nil)
            return // Preserve the displayed snapshot and search; Reload is explicit.
        }
        guard controllers.count < 3 else {
            let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window, surfaceID: request.session.surfaceID); alert.messageText = L10n.tr("Close a text preview first")
            alert.informativeText = L10n.tr("At most three text preview windows can be open at once."); alert.runModal(); return
        }
        let controller = SFTPTextPreviewWindowController(request: request, queue: queue)
        controllers[key] = controller
        if let window = controller.window { WindowAppearanceCoordinator.shared.bind(window, surfaceID: request.session.surfaceID) }
        controller.showWindow(nil); controller.window?.makeKeyAndOrderFront(nil)
    }
    static func download(_ model: SFTPTextPreviewModel) {
        guard model.canRead else { return }
        let panel = NSSavePanel(); WindowAppearanceCoordinator.prepareModal(panel, surfaceID: model.request.session.surfaceID)
        let name = model.request.remote.bytes.split(separator: 47).last.map { Data($0) } ?? Data("file".utf8)
        panel.nameFieldStringValue = (try? SFTPPath(bytes: name).displayName) ?? "file"
        panel.begin { response in
            guard response == .OK, let url = panel.url, model.canRead else { return }
            do {
                _ = try model.queue.enqueue(.download(model.request.remote, url), session: model.request.session, accessURL: url)
                SFTPTransferWindowController.show(queue: model.queue, session: model.request.session)
            } catch {
                let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window, surfaceID: model.request.session.surfaceID); alert.messageText = L10n.tr("Could not queue download"); alert.informativeText = error.localizedDescription; alert.runModal()
            }
        }
    }
    func windowWillClose(_ notification: Notification) { model.cancel(); Self.controllers.removeValue(forKey: key) }
}

#endif

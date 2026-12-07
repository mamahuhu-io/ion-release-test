import CryptoKit
import Foundation
import Testing
@testable import Ghostty

private actor PreviewReadService: SFTPFileService {
    let data: Data
    let size: UInt64?
    let regular: Bool
    let changes: Bool
    private(set) var reads = 0
    init(_ data: Data, size: UInt64? = nil, regular: Bool = true, changes: Bool = false) {
        self.data = data; self.size = size; self.regular = regular; self.changes = changes
    }
    func attributes(_ path: SFTPPath, followSymbolicLinks: Bool) async throws -> SFTPAttributes {
        .init(size: size ?? UInt64(data.count), permissions: regular ? 0o100600 : 0o120777,
              times: .init(access: 0, modification: changes && reads > 0 ? 2 : 1))
    }
    func read(_ path: SFTPPath, offset: UInt64, length: Int) async throws -> Data? {
        reads += 1
        return offset >= data.count ? nil : data.subdata(in: Int(offset)..<min(data.count, Int(offset) + length))
    }
    func realPath(_ path: SFTPPath) async throws -> SFTPPath { path }
    func listDirectory(_ path: SFTPPath, limit: Int) async throws -> [SFTPEntry] { [] }
    func close() async {}
    func upload(local: URL, to: SFTPPath, overwrite: SFTPOverwritePolicy, progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws { throw SFTPError.connectionClosed }
    func download(_ source: SFTPPath, to: URL, overwrite: SFTPOverwritePolicy, progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws { throw SFTPError.connectionClosed }
    func createDirectory(_ path: SFTPPath, permissions: UInt32) async throws { throw SFTPError.connectionClosed }
    func rename(_ source: SFTPPath, to: SFTPPath, overwrite: SFTPOverwritePolicy) async throws { throw SFTPError.connectionClosed }
    func removeFile(_ path: SFTPPath) async throws { throw SFTPError.connectionClosed }
    func removeEmptyDirectory(_ path: SFTPPath) async throws { throw SFTPError.connectionClosed }
}

private actor PreviewConnectGate {
    private var pending: [CheckedContinuation<any SFTPFileService, Never>?] = []
    func connect() async -> any SFTPFileService { await withCheckedContinuation { pending.append($0) } }
    var count: Int { pending.count }
    func complete(_ index: Int, service: any SFTPFileService) { pending[index]?.resume(returning: service); pending[index] = nil }
}

@MainActor
struct SFTPTextPreviewTests {
    private let factory = SFTPTestSessionFactory()
    private func document(_ text: String) throws -> SFTPTextDocument { try .init(data: Data(text.utf8)) }
    private func temporary() throws -> URL {
        let root = URL(fileURLWithPath: "/tmp/ion-text-test-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
    private func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<3000 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        Issue.record("Timed out waiting for text preview")
        throw SFTPError.timeout
    }
    private func plan(_ root: URL, service: RecursiveFileService) async throws -> SFTPSyncPlan {
        try await SFTPDirectorySyncPlanner().build(localRoot: root, remoteRoot: SFTPPath("/"), direction: .download,
            options: .init(comparesContents: true), session: factory.ready(alias: "preview"), client: service)
    }

    @Test func previewWindowsSeparateConnectionsPathsAndPlanSnapshots() async throws {
        let ssh = factory.ready(alias: "same-alias"), other = factory.ready(alias: "same-alias")
        let remote = try SFTPPath("/file")
        let request = SFTPTextPreviewRequest(session: ssh, remote: remote)
        #expect(request.windowContext == SFTPTextPreviewRequest(session: ssh, remote: remote).windowContext)
        #expect(request.windowContext != SFTPTextPreviewRequest(session: other, remote: remote).windowContext)
        #expect(request.windowContext != SFTPTextPreviewRequest(session: ssh, remote: try SFTPPath("/other")).windowContext)
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("local".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService(); await service.configure(files: ["/file": Data("remote".utf8)])
        func plan() async throws -> SFTPSyncPlan {
            try await SFTPDirectorySyncPlanner().build(localRoot: root, remoteRoot: SFTPPath("/"), direction: .upload,
                options: .init(comparesContents: true), session: ssh, client: service)
        }
        let first = try await plan(), second = try await plan()
        let item = try #require(first.items.first), nextItem = try #require(second.items.first)
        let comparison = try SFTPTextPreviewRequest.comparing(item, plan: first)
        #expect(comparison.windowContext == (try SFTPTextPreviewRequest.comparing(item, plan: first)).windowContext)
        #expect(comparison.windowContext != request.windowContext)
        #expect(comparison.windowContext != (try SFTPTextPreviewRequest.comparing(nextItem, plan: second)).windowContext)
    }

    @Test func decodesUTF8AndAllSupportedBOMsWithoutLosingContent() throws {
        let text = "中文 👩‍💻\tstyle\r\n末行"
        let cases: [(String.Encoding, [UInt8])] = [(.utf8, [0xef, 0xbb, 0xbf]), (.utf16LittleEndian, [0xff, 0xfe]),
            (.utf16BigEndian, [0xfe, 0xff]), (.utf32LittleEndian, [0xff, 0xfe, 0, 0]), (.utf32BigEndian, [0, 0, 0xfe, 0xff])]
        for (encoding, bom) in cases {
            let decoded = try SFTPTextDocument(data: Data(bom) + text.data(using: encoding)!)
            #expect(decoded.lines == ["中文 👩‍💻\tstyle", "末行"])
            #expect(decoded.lineEndings == "CRLF" && !decoded.endsWithNewline)
        }
        #expect(try document("").lines.isEmpty)
        #expect(try document("\n").lines == [""])
        #expect(try document("a\r\nb\nc\r").lineEndings == "CRLF/LF/CR")
        #expect(try document("a\n").endsWithNewline)
    }

    @Test func rejectsInvalidEncodingBinaryAndDisplayLimits() throws {
        #expect(throws: SFTPTextPreviewError.encoding) { try SFTPTextDocument(data: Data([0xff, 0])) }
        #expect(throws: SFTPTextPreviewError.encoding) { try SFTPTextDocument(data: Data([0xff, 0xfe, 0])) }
        for text in ["a\0b", "\u{1b}[31m", "\u{7f}", "\u{85}"] {
            #expect(throws: SFTPTextPreviewError.binary) { try document(text) }
        }
        #expect(throws: SFTPTextPreviewError.tooLarge) { try SFTPTextDocument(data: Data(repeating: 32, count: 2 * 1024 * 1024 + 1)) }
        #expect(throws: SFTPTextPreviewError.tooManyLines) { try document(String(repeating: "a\n", count: 12001)) }
        #expect(try document(String(repeating: "a\n", count: 12000)).lines.count == 12000)
    }

    @Test func minifiedWebFilesKeepLogicalLinesAndLosslessDisplay() throws {
        for source in [String(repeating: ".a{color:red}", count: 6000),
                       "<html>" + String(repeating: "<b>text</b>", count: 4000) + "</html>",
                       String(repeating: "const x=123;", count: 4000)] {
            let data = Data(source.utf8), doc = try SFTPTextDocument(data: data)
            let layout = try SFTPTextLayout(content: .init(local: nil, remote: doc))
            #expect(doc.lines == [source] && doc.digest == Data(SHA256.hash(data: data)))
            #expect(layout.hasContinuations && layout.rows.count > 1)
            #expect(layout.rows.compactMap(\.remote).joined() == source)
            #expect(layout.rows.allSatisfy { $0.remoteLine == 1 && ($0.remote?.utf16.count ?? 0) <= SFTPTextLayout.segmentLimit })
            #expect(layout.rows.first?.segment == 0 && layout.rows.last!.segment > 0)
        }
    }

    @Test func unicodeSegmentsPreserveSurrogatesAndEmptyOrMissingSides() throws {
        let source = String(repeating: "x", count: 1023) + "😀e\u{301}中文" + String(repeating: "😀", count: 2000)
        let layout = try SFTPTextLayout(content: .init(local: document("\n"), remote: document(source + "\n")))
        #expect(layout.rows.compactMap(\.remote).joined() == source)
        #expect(layout.rows.first?.local == "" && layout.rows.last?.local == nil)
        #expect(layout.rows.allSatisfy { ($0.remote?.utf16.count ?? 0) <= SFTPTextLayout.segmentLimit })
        #expect(layout.rows.allSatisfy { !$0.remote!.contains("\u{fffd}") })
        #expect(layout.rows.last?.localLine == nil)
    }

    @Test func searchFindsCrossSegmentMatchesAndJumpsToTailWithoutDuplicateLines() throws {
        let source = String(repeating: "a", count: 1022) + "Boundary" + String(repeating: "b", count: 4000) + "TAIL"
        let layout = try SFTPTextLayout(content: .init(local: nil, remote: document(source + "\nBoundary")))
        let crossing = layout.search("bOuNdArY")
        #expect(crossing.targets.count == 2 && crossing.targets.first == 0)
        #expect(crossing.highlighted.isSuperset(of: [0, 1]))
        let tail = layout.search("tail")
        #expect(tail.targets.count == 1 && tail.targets[0] > 1)
        #expect(layout.rows[tail.targets[0]].remote!.contains("TAIL"))
        #expect(layout.search("not present").targets.isEmpty && layout.search("").targets.isEmpty)
    }

    @Test func longLineDiffNavigatesChangedSegmentAndPreservesCopySource() throws {
        let prefix = String(repeating: "a", count: 33000), suffix = String(repeating: "z", count: 5000)
        let local = try document(prefix + "old" + suffix + "\n"), remote = try document(prefix + "new" + suffix + "\n")
        let logical = try SFTPTextDiff.rows(local: local, remote: remote, ignoresWhitespace: false)
        let layout = try SFTPTextLayout(source: logical)
        #expect(logical.count == 1 && logical[0].kind == .changed)
        let changed = layout.rows.filter { $0.kind == .changed }
        #expect(changed.count == 1 && changed[0].segment > 0)
        #expect(changed[0].local!.contains("old") && changed[0].remote!.contains("new"))
        #expect(layout.rows.compactMap(\.local).joined() == local.lines[0])
        #expect(local.lines.joined(separator: "\n") + (local.endsWithNewline ? "\n" : "") == prefix + "old" + suffix + "\n")
    }

    @Test func maximumSizeSingleLineRemainsBoundedAndLayoutHonorsCancellation() async throws {
        let doc = try document(String(repeating: "a", count: SFTPTextDocument.maximumBytes))
        let layout = try SFTPTextLayout(content: .init(local: nil, remote: doc))
        #expect(layout.rows.count == 2048 && layout.maximumWidth == 1024)
        let worker = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try SFTPTextLayout(content: .init(local: nil, remote: doc))
        }
        await #expect(throws: CancellationError.self) { try await worker.value }
    }

    @Test func textIsNeverInterpretedAsMarkupOrShellCommands() throws {
        let source = "<script>alert('x')</script>\n$(touch /tmp/not-executed)\n**raw markdown**"
        #expect(try document(source).lines.joined(separator: "\n") == source)
    }

    @Test func alignsChangesAndPreservesBothLineNumbers() throws {
        let rows = try SFTPTextDiff.rows(local: document("same\nold\nend"), remote: document("same\nnew\nextra\nend"), ignoresWhitespace: false)
        #expect(rows.map(\.kind) == [.equal, .changed, .added, .equal])
        #expect(rows.map(\.localLine) == [1, 2, nil, 3])
        #expect(rows.map(\.remoteLine) == [1, 2, 3, 4])
        #expect(rows[1].local == "old" && rows[1].remote == "new")
        let removed = try SFTPTextDiff.rows(local: document("a\nb"), remote: document("b"), ignoresWhitespace: false)
        #expect(removed.map(\.kind) == [.removed, .equal])
    }

    @Test func missingSidesAndEmptyFilesRemainDistinctFromErrors() throws {
        let added = try SFTPTextDiff.rows(local: nil, remote: document("remote"), ignoresWhitespace: false)
        #expect(added.count == 1 && added[0].local == nil && added[0].kind == .added)
        let removed = try SFTPTextDiff.rows(local: document("local"), remote: nil, ignoresWhitespace: false)
        #expect(removed[0].remote == nil && removed[0].kind == .removed)
        #expect(try SFTPTextDiff.rows(local: document(""), remote: document(""), ignoresWhitespace: false).isEmpty)
    }

    @Test func whitespaceAndLineEndingDisplayNeverClaimByteEquality() throws {
        let a = try document("a b\r\n"), b = try document("ab")
        #expect(try SFTPTextDiff.rows(local: a, remote: b, ignoresWhitespace: false)[0].kind == .changed)
        #expect(try SFTPTextDiff.rows(local: a, remote: b, ignoresWhitespace: true)[0].kind == .equal)
        #expect(a.digest != b.digest && a.endsWithNewline != b.endsWithNewline)
    }

    @Test func diffTrimsLargeCommonRegionsAndRefusesQuadraticWork() throws {
        let common = (0..<11000).map { "line \($0)" }.joined(separator: "\n")
        let rows = try SFTPTextDiff.rows(local: document(common + "\nold"), remote: document(common + "\nnew"), ignoresWhitespace: false)
        #expect(rows.count == 11001 && rows.last?.kind == .changed)
        let a = try document((0..<1500).map { "old \($0)" }.joined(separator: "\n"))
        let b = try document((0..<1500).map { "new \($0)" }.joined(separator: "\n"))
        #expect(throws: SFTPTextPreviewError.complexDiff) { try SFTPTextDiff.rows(local: a, remote: b, ignoresWhitespace: false) }
    }

    @Test func differenceBlocksReportRangesAndMissingSides() throws {
        let rows: [SFTPTextDiffRow] = [
            .init(id: 0, localLine: 1, remoteLine: 1, local: "same", remote: "same", kind: .equal),
            .init(id: 1, localLine: 2, remoteLine: 2, local: "prefix old", remote: "prefix new", kind: .changed),
            .init(id: 2, localLine: 3, remoteLine: 3, local: "old", remote: "new", kind: .changed),
            .init(id: 3, localLine: 4, remoteLine: 4, local: "same", remote: "same", kind: .equal),
            .init(id: 4, localLine: nil, remoteLine: 5, local: nil, remote: "added", kind: .added),
            .init(id: 5, localLine: 5, remoteLine: 6, local: "same", remote: "same", kind: .equal),
            .init(id: 6, localLine: 6, remoteLine: nil, local: "removed", remote: nil, kind: .removed)
        ]
        let layout = try SFTPTextLayout(source: rows), blocks = layout.differences
        #expect(blocks.count == 3 && blocks.map(\.rows) == [1..<3, 4..<5, 6..<7])
        #expect(blocks[0].localLines == 2...3 && blocks[0].remoteLines == 2...3 && blocks[0].column == 7)
        #expect(blocks[0].location == L10n.tr("Local \("L2–3") · Remote \("L2–3")"))
        #expect(blocks[1].localLines == nil && blocks[1].remoteLines == 5...5)
        #expect(blocks[1].location == L10n.tr("Local \("—") · Remote \("L5")"))
        #expect(blocks[2].location == L10n.tr("Local \("L6") · Remote \("—")"))
        #expect(try SFTPTextLayout(content: .init(local: document("local"), remote: nil)).differences.isEmpty)
        #expect(try SFTPTextLayout(source: []).differences.isEmpty)
    }

    @Test func longLineNavigationTargetsChangedFragmentAndUnicodeColumn() throws {
        let prefix = String(repeating: "a", count: 2500) + "中文😀"
        let rows = try SFTPTextDiff.rows(local: document(prefix + "old"), remote: document(prefix + "new"), ignoresWhitespace: false)
        let layout = try SFTPTextLayout(source: rows), difference = try #require(layout.differences.first)
        #expect(layout.differences.count == 1 && difference.firstRow == 2)
        #expect(difference.column == 456 && difference.localLines == 1...1 && difference.remoteLines == 1...1)
        #expect(layout.rows[difference.firstRow].local?.contains("old") == true)
        let ignored = try SFTPTextDiff.rows(local: document("a b"), remote: document("ab"), ignoresWhitespace: true)
        #expect(try SFTPTextLayout(source: ignored).differences.isEmpty)
    }

    @Test func differenceNavigationStaysIndependentFromSearchAndWrapsCorrectly() {
        var navigation = SFTPTextNavigation()
        navigation.reset(differences: 3)
        #expect(navigation.differenceIndex == 0 && navigation.searchIndex == nil)
        navigation.resetSearch(hasMatches: true)
        navigation.moveSearch(count: 20, forward: true)
        #expect(navigation.searchIndex == 1 && navigation.differenceIndex == 0)
        let middleWrapped = navigation.moveDifference(count: 3, forward: true)
        #expect(!middleWrapped)
        #expect(navigation.differenceIndex == 1 && navigation.searchIndex == 1)
        navigation.moveDifference(count: 3, forward: true)
        let firstWrapped = navigation.moveDifference(count: 3, forward: true)
        #expect(firstWrapped && navigation.differenceIndex == 0)
        let lastWrapped = navigation.moveDifference(count: 3, forward: false)
        #expect(lastWrapped && navigation.differenceIndex == 2)
        navigation.resetSearch(hasMatches: false)
        #expect(navigation.searchIndex == nil && navigation.differenceIndex == 2)
        navigation.reset(differences: 0)
        let emptyWrapped = navigation.moveDifference(count: 0, forward: true)
        #expect(navigation.differenceIndex == nil && !emptyWrapped)
    }

    @Test func boundedRemoteReadRejectsOversizeLinksAndConcurrentChanges() async throws {
        let path = try SFTPPath("/file")
        let large = PreviewReadService(Data(), size: UInt64(SFTPTextDocument.maximumBytes + 1))
        await #expect(throws: SFTPTextPreviewError.tooLarge) { try await large.readPreview(path) }
        #expect(await large.reads == 0)
        let link = PreviewReadService(Data("secret".utf8), regular: false)
        await #expect(throws: SFTPTextPreviewError.notRegular) { try await link.readPreview(path) }
        #expect(await link.reads == 0)
        let growing = PreviewReadService(Data(repeating: 65, count: SFTPTextDocument.maximumBytes + 1), size: 1)
        await #expect(throws: SFTPTextPreviewError.tooLarge) { try await growing.readPreview(path) }
        let changed = PreviewReadService(Data("a".utf8), changes: true)
        await #expect(throws: SFTPError.fileChanged) { try await changed.readPreview(path) }
        let ordinary = PreviewReadService(Data("中文".utf8))
        #expect(try await ordinary.readPreview(path) == Data("中文".utf8))
    }

    @Test func comparisonChecksHashesAndNeverWritesFiles() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("local".utf8).write(to: root.appendingPathComponent("file.css"))
        let service = RecursiveFileService()
        await service.configure(files: ["/file.css": Data("remote".utf8)])
        let plan = try await plan(root, service: service)
        let item = try #require(plan.items.first { $0.relativePath == "file.css" })
        let request = try SFTPTextPreviewRequest.comparing(item, plan: plan)
        let content = try await SFTPTextPreviewReader.load(request, client: service)
        #expect(content.local?.lines == ["local"] && content.remote?.lines == ["remote"])
        #expect(request.comparison?.direction == .download)
        #expect(await service.writes.isEmpty)
        #expect(try Data(contentsOf: root.appendingPathComponent("file.css")) == Data("local".utf8))
        // Same size and same metadata: the stored digest still detects a remote change.
        await service.configure(files: ["/file.css": Data("REMOTE".utf8)])
        await #expect(throws: SFTPTextPreviewError.stale) { try await SFTPTextPreviewReader.load(request, client: service) }
    }

    @Test func targetOnlyAndSourceOnlyComparisonVerifyAbsence() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("local".utf8).write(to: root.appendingPathComponent("local.css"))
        let service = RecursiveFileService()
        await service.configure(files: ["/remote.css": Data("remote".utf8)])
        let plan = try await plan(root, service: service)
        for name in ["local.css", "remote.css"] {
            let item = try #require(plan.items.first { $0.relativePath == name })
            let request = try SFTPTextPreviewRequest.comparing(item, plan: plan)
            let content = try await SFTPTextPreviewReader.load(request, client: service)
            #expect((content.local == nil) == (name == "remote.css"))
            #expect((content.remote == nil) == (name == "local.css"))
        }
        let item = try #require(plan.items.first { $0.relativePath == "remote.css" })
        let request = try SFTPTextPreviewRequest.comparing(item, plan: plan)
        try Data("appeared".utf8).write(to: root.appendingPathComponent("remote.css"))
        await #expect(throws: SFTPTextPreviewError.stale) { try await SFTPTextPreviewReader.load(request, client: service) }
    }

    @Test func singleSidePreviewsRetainPlanActionsWithoutDiffing() async throws {
        for direction in [SFTPTransferBatch.Direction.upload, .download] {
            for mirror in [false, true] {
                let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
                try Data("local text".utf8).write(to: root.appendingPathComponent("local.css"))
                let service = RecursiveFileService()
                await service.configure(files: ["/remote.css": Data("remote text".utf8)])
                let plan = try await SFTPDirectorySyncPlanner().build(localRoot: root, remoteRoot: SFTPPath("/"), direction: direction,
                    options: .init(comparesContents: true, deletesTargetOnly: mirror), session: factory.ready(alias: "preview"), client: service)
                let queue = SFTPTransferQueue(connect: { _ in service })
                for name in ["local.css", "remote.css"] {
                    let item = try #require(plan.items.first { $0.relativePath == name })
                    let request = try SFTPTextPreviewRequest.comparing(item, plan: plan)
                    #expect(request.presentation == (name == "local.css" ? .local : .remote))
                    #expect(request.presentation.actionTitle == (name == "local.css" ? L10n.tr("Preview local text…") : L10n.tr("Preview remote text…")))
                    let source = direction == .upload ? name == "local.css" : name == "remote.css"
                    #expect(request.plannedAction == (source ? (direction == .upload ? L10n.tr("Planned upload") : L10n.tr("Planned download")) :
                        mirror ? (direction == .upload ? L10n.tr("Planned remote deletion") : L10n.tr("Planned local deletion")) : L10n.tr("Kept · No transfer planned")))
                    let model = SFTPTextPreviewModel(request: request, queue: queue)
                    model.load(); try await waitFor { !model.isLoading }
                    #expect(model.message == nil && !model.isComparing && model.rows.isEmpty)
                    #expect(model.layout.rows.count == 1 && model.layout.rows.first?.kind == .equal)
                    #expect(model.content?.local?.lines == (name == "local.css" ? ["local text"] : nil))
                    #expect(model.content?.remote?.lines == (name == "remote.css" ? ["remote text"] : nil))
                    model.ignoresWhitespace = true
                    #expect(!model.isComparing && model.layout.rows.first?.kind == .equal)
                    model.cancel()
                }
                #expect(queue.jobs.isEmpty)
                #expect(await service.writes.isEmpty)
            }
        }
    }

    @Test func emptyExistingFilesStayInComparisonAndReadErrorsNeverBecomeMissing() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("empty.css"))
        let service = RecursiveFileService(); await service.configure(files: ["/empty.css": Data()])
        let plan = try await plan(root, service: service)
        let item = try #require(plan.items.first { $0.relativePath == "empty.css" })
        let request = try SFTPTextPreviewRequest.comparing(item, plan: plan)
        #expect(request.presentation == .comparison && request.presentation.actionTitle == L10n.tr("Compare text…"))
        let model = SFTPTextPreviewModel(request: request, queue: SFTPTransferQueue(connect: { _ in service }))
        model.load(); try await waitFor { !model.isLoading && !model.isComparing }
        #expect(model.content?.local?.byteCount == 0 && model.content?.remote?.byteCount == 0)
        #expect(model.layout.rows.isEmpty && model.message == nil)
        await service.configure(deny: ["/empty.css"])
        model.load(); try await waitFor { !model.isLoading }
        #expect(model.content == nil && model.message != nil && model.request.presentation == .comparison)
        #expect(model.layout.rows.isEmpty && !model.isComparing)
        model.cancel()
    }

    @Test func singleSidePreviewStillRejectsAChangedAbsenceSnapshot() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("local".utf8).write(to: root.appendingPathComponent("file.css"))
        let service = RecursiveFileService(), plan = try await plan(root, service: service)
        let request = try SFTPTextPreviewRequest.comparing(#require(plan.items.first), plan: plan)
        #expect(request.presentation == .local)
        await service.configure(files: ["/file.css": Data("new remote".utf8)])
        let model = SFTPTextPreviewModel(request: request, queue: SFTPTransferQueue(connect: { _ in service }))
        model.load(); try await waitFor { !model.isLoading }
        #expect(model.content == nil && model.message == SFTPTextPreviewError.stale.localizedDescription)
        #expect(model.request.presentation == .local && model.layout.rows.isEmpty)
        model.cancel()
    }

    @Test func localReplacementAndSymlinkAreNotFollowed() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file")
        try Data("old".utf8).write(to: file)
        let path = try SFTPLocalPath(root: root, components: ["file"])
        let snapshot = try SFTPDirectorySyncPlanner.localSnapshot(path)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: root.appendingPathComponent("outside"))
        #expect(throws: (any Error).self) { try SFTPTextPreviewReader.readLocal(path, expected: snapshot) }
    }

    @Test func olderCancelledConnectionCannotOverwriteReloadedText() async throws {
        let gate = PreviewConnectGate(), registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in await gate.connect() })
        let request = SFTPTextPreviewRequest(session: factory.ready(alias: "preview"), remote: try SFTPPath("/file"))
        let model = SFTPTextPreviewModel(request: request, queue: queue, registry: registry)
        model.load(); try await waitFor { await gate.count == 1 }
        #expect(registry.hasActivities)
        model.load(); try await waitFor { await gate.count == 2 }
        let old = RecursiveFileService(), new = RecursiveFileService()
        await old.configure(files: ["/file": Data("old".utf8)])
        await new.configure(files: ["/file": Data("new".utf8)])
        await gate.complete(1, service: new)
        try await waitFor { model.content?.remote?.lines == ["new"] }
        await gate.complete(0, service: old)
        try await waitFor { await old.closed == 1 }
        #expect(model.content?.remote?.lines == ["new"] && !registry.hasActivities)
        #expect(model.layout.rows.compactMap(\.remote) == ["new"])
        #expect(queue.jobs.isEmpty && queue.batches.isEmpty)
        model.connectionChanged()
        #expect(!model.canRead && model.content?.remote?.lines == ["new"])
        model.load()
        #expect(await gate.count == 2)
    }

    @Test func cancellationStopsDiffBeforePublishingWork() async throws {
        let a = try document("a"), b = try document("b")
        let worker = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try SFTPTextDiff.rows(local: a, remote: b, ignoresWhitespace: false)
        }
        await #expect(throws: CancellationError.self) { try await worker.value }
    }

    @Test func previewFailuresReleaseActivityAndDoNotCreateTransferTasks() async throws {
        let service = PreviewReadService(Data([0]))
        let registry = SFTPActivityRegistry(), queue = SFTPTransferQueue(connect: { _ in service })
        let model = SFTPTextPreviewModel(request: .init(session: factory.ready(alias: "preview"), remote: try SFTPPath("/binary")), queue: queue, registry: registry)
        model.load()
        try await waitFor { !model.isLoading }
        #expect(model.content == nil && model.message == SFTPTextPreviewError.binary.localizedDescription)
        #expect(!registry.hasActivities && queue.jobs.isEmpty && model.canRead)
        model.cancelLoading()
        #expect(model.message == L10n.tr("Preview loading cancelled."))
    }

    @Test func whitespaceRecomparisonUsesLoadedTextAfterConnectionEnds() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("a b".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        await service.configure(files: ["/file": Data("ab".utf8)])
        let plan = try await plan(root, service: service), queue = SFTPTransferQueue(connect: { _ in service })
        let item = try #require(plan.items.first { $0.relativePath == "file" })
        let model = SFTPTextPreviewModel(request: try .comparing(item, plan: plan), queue: queue)
        model.load()
        try await waitFor { !model.rows.isEmpty && !model.isComparing }
        #expect(model.rows.first?.kind == .changed)
        model.connectionChanged()
        let closed = await service.closed
        model.ignoresWhitespace = true
        try await waitFor { !model.isComparing }
        #expect(model.rows.first?.kind == .equal && model.content?.local?.digest != model.content?.remote?.digest)
        #expect(await service.closed == closed)
        #expect(queue.jobs.isEmpty && !model.canRead)
        model.cancel()
    }

    @Test func cancelledWaitingReadDoesNotConsumeLimiterSlot() async throws {
        let limiter = SFTPTextPreviewLimiter()
        try await limiter.acquire(); try await limiter.acquire()
        let waiting = Task { try await limiter.acquire() }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        await limiter.release(); await limiter.release()
        try await limiter.acquire(); try await limiter.acquire()
        await limiter.release(); await limiter.release()
    }
}

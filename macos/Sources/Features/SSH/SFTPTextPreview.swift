#if os(macOS)
import CryptoKit
import Darwin
import Foundation

enum SFTPTextPreviewError: Error, LocalizedError, Equatable {
    case tooLarge, notRegular, encoding, binary, tooManyLines, complexDiff, stale
    var errorDescription: String? {
        switch self {
        case .tooLarge: L10n.tr("Text preview is limited to 2 MiB per file. Download the file to inspect it.")
        case .notRegular: L10n.tr("Only regular files can be previewed. Directories and symbolic links are not followed.")
        case .encoding: L10n.tr("Cannot decode this file reliably. Supported: UTF-8 and BOM-marked UTF-16/UTF-32. Download it to choose another encoding.")
        case .binary: L10n.tr("This file contains binary or unsupported control characters. Download it to inspect it.")
        case .tooManyLines: L10n.tr("This file exceeds the 12,000-line preview limit. Download it to inspect it.")
        case .complexDiff: L10n.tr("The comparison exceeds the computation limit. Both files remain available as unaligned read-only text.")
        case .stale: L10n.tr("The synchronization preview is stale. Generate a new preview before comparing this file.")
        }
    }
}

struct SFTPTextDocument: Sendable {
    static let maximumBytes = 2 * 1024 * 1024
    let lines: [String]
    let encoding: String
    let lineEndings: String
    let endsWithNewline: Bool
    let byteCount: Int
    let digest: Data

    init(data: Data) throws {
        guard data.count <= Self.maximumBytes else { throw SFTPTextPreviewError.tooLarge }
        let bytes = [UInt8](data.prefix(4))
        let codec: String.Encoding
        let offset: Int
        if bytes.starts(with: [0, 0, 0xfe, 0xff]) {
            codec = .utf32BigEndian; offset = 4; encoding = "UTF-32 BE"
        } else if bytes.starts(with: [0xff, 0xfe, 0, 0]) {
            codec = .utf32LittleEndian; offset = 4; encoding = "UTF-32 LE"
        } else if bytes.starts(with: [0xfe, 0xff]) {
            codec = .utf16BigEndian; offset = 2; encoding = "UTF-16 BE"
        } else if bytes.starts(with: [0xff, 0xfe]) {
            codec = .utf16LittleEndian; offset = 2; encoding = "UTF-16 LE"
        } else {
            codec = .utf8; offset = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0; encoding = offset == 3 ? "UTF-8 BOM" : "UTF-8"
        }
        guard let text = String(data: data.dropFirst(offset), encoding: codec),
              text.data(using: codec) == data.dropFirst(offset) else { throw SFTPTextPreviewError.encoding }
        guard !text.unicodeScalars.contains(where: {
            ($0.value < 32 || (127...159).contains($0.value)) && ![9, 10, 13].contains($0.value)
        }) else { throw SFTPTextPreviewError.binary }
        let withoutCRLF = text.replacingOccurrences(of: "\r\n", with: "")
        let endings = [text.contains("\r\n") ? "CRLF" : nil, withoutCRLF.contains("\n") ? "LF" : nil,
                       withoutCRLF.contains("\r") ? "CR" : nil].compactMap { $0 }
        lineEndings = endings.isEmpty ? L10n.tr("No line breaks") : endings.joined(separator: "/")
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        endsWithNewline = normalized.hasSuffix("\n")
        var lines = normalized.isEmpty ? [] : normalized.components(separatedBy: "\n")
        if endsWithNewline { lines.removeLast() }
        guard lines.count <= 12000 else { throw SFTPTextPreviewError.tooManyLines }
        try Task.checkCancellation()
        self.lines = lines
        byteCount = data.count
        digest = Data(SHA256.hash(data: data))
    }
}

/// Bounded fallback for injected services; the production client holds one handle for the read.
extension SFTPFileService {
    func readPreview(_ path: SFTPPath) async throws -> Data {
        let before = try await attributes(path, followSymbolicLinks: false)
        try Self.checkPreviewAttributes(before)
        var data = Data()
        while let chunk = try await read(path, offset: UInt64(data.count), length: SFTPProtocol.chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= SFTPTextDocument.maximumBytes - data.count else { throw SFTPTextPreviewError.tooLarge }
            data.append(chunk)
        }
        let after = try await attributes(path, followSymbolicLinks: false)
        guard Self.samePreviewAttributes(before, after), UInt64(data.count) == before.size else { throw SFTPError.fileChanged }
        return data
    }
    static func checkPreviewAttributes(_ attributes: SFTPAttributes) throws {
        guard attributes.isRegularFile else { throw SFTPTextPreviewError.notRegular }
        guard let size = attributes.size, size <= SFTPTextDocument.maximumBytes else { throw SFTPTextPreviewError.tooLarge }
    }
    static func samePreviewAttributes(_ lhs: SFTPAttributes, _ rhs: SFTPAttributes) -> Bool {
        lhs.isRegularFile && rhs.isRegularFile && lhs.size == rhs.size && lhs.permissions == rhs.permissions && lhs.times?.modification == rhs.times?.modification
    }
}

struct SFTPTextPreviewRequest: Sendable {
    enum Presentation: Sendable {
        case local, remote, comparison
        var actionTitle: String {
            switch self {
            case .local: L10n.tr("Preview local text…")
            case .remote: L10n.tr("Preview remote text…")
            case .comparison: L10n.tr("Compare text…")
            }
        }
    }
    static func presentation(for item: SFTPSyncItem) -> Presentation {
        if item.local != nil && item.remote != nil { return .comparison }
        return item.local != nil ? .local : .remote
    }
    // Use the validated plan's expected presence, never a failed read, to choose layout.
    var presentation: Presentation { comparison.map { Self.presentation(for: $0.item) } ?? .remote }
    var plannedAction: String? {
        guard let comparison else { return nil }
        switch comparison.item.action {
        case .add, .update: return comparison.direction == .upload ? L10n.tr("Planned upload") : L10n.tr("Planned download")
        case .delete: return comparison.direction == .upload ? L10n.tr("Planned remote deletion") : L10n.tr("Planned local deletion")
        case .keep: return L10n.tr("Kept · No transfer planned")
        case .skip: return L10n.tr("Skipped")
        case .conflict: return L10n.tr("Conflict · Synchronization blocked")
        }
    }

    struct Comparison: Sendable {
        var planID: UUID?
        let local: SFTPLocalPath
        let item: SFTPSyncItem
        let remoteRoot: SFTPPath
        let localRootSnapshot: SFTPSyncSnapshot
        let remoteRootSnapshot: SFTPSyncSnapshot
        let direction: SFTPTransferBatch.Direction
    }
    let session: SSHSession
    let remote: SFTPPath
    var comparison: Comparison?

    struct WindowContext: Hashable {
        let sessionID: UUID
        let remote: Data
        let localRoot: URL?
        let remoteRoot: Data?
        let localComponents: [String]?
        let planID: UUID?
        let direction: String?
    }
    var windowContext: WindowContext {
        .init(sessionID: session.id, remote: remote.bytes, localRoot: comparison?.local.root, remoteRoot: comparison?.remoteRoot.bytes,
              localComponents: comparison?.local.components, planID: comparison?.planID ?? comparison?.item.id,
              direction: comparison?.direction.rawValue)
    }

    static func canCompare(_ item: SFTPSyncItem) -> Bool {
        !item.components.isEmpty && item.components.allSatisfy(SFTPLocalPath.validComponent) &&
        (item.local != nil || item.remote != nil) &&
        [item.local, item.remote].compactMap { $0 }.allSatisfy { $0.attributes.isRegularFile }
    }
    static func comparing(_ item: SFTPSyncItem, plan: SFTPSyncPlan) throws -> Self {
        guard canCompare(item) else { throw SFTPTextPreviewError.notRegular }
        return try Self(session: plan.session,
            remote: item.components.reduce(plan.remoteRoot) { try $0.appending(component: Data($1.utf8)) },
            comparison: Comparison(planID: plan.id, local: SFTPLocalPath(root: plan.localRoot, components: item.components), item: item,
                remoteRoot: plan.remoteRoot, localRootSnapshot: plan.localRootSnapshot,
                remoteRootSnapshot: plan.remoteRootSnapshot, direction: plan.direction))
    }
}

struct SFTPTextPreviewContent: Sendable {
    let local: SFTPTextDocument?
    let remote: SFTPTextDocument?
}

enum SFTPTextPreviewReader {
    static func load(_ request: SFTPTextPreviewRequest, client: any SFTPFileService) async throws -> SFTPTextPreviewContent {
        try Task.checkCancellation()
        guard let comparison = request.comparison else {
            return try await .init(local: nil, remote: SFTPTextDocument(data: client.readPreview(request.remote)))
        }
        let scoped = comparison.local.root.startAccessingSecurityScopedResource()
        defer { if scoped { comparison.local.root.stopAccessingSecurityScopedResource() } }
        let localRoot = try SFTPLocalPath(root: comparison.local.root, components: [])
        guard comparison.localRootSnapshot.matches(try SFTPDirectorySyncPlanner.localSnapshot(localRoot)),
              let remoteRoot = try await SFTPDirectorySyncPlanner.remoteSnapshot(comparison.remoteRoot, client: client),
              comparison.remoteRootSnapshot.matches(remoteRoot),
              try await client.realPath(comparison.remoteRoot) == comparison.remoteRoot else { throw SFTPTextPreviewError.stale }
        var parent = comparison.remoteRoot
        for name in comparison.item.components.dropLast() {
            parent = try parent.appending(component: Data(name.utf8))
            do {
                guard try await client.attributes(parent, followSymbolicLinks: false).isDirectory,
                      try await client.realPath(parent) == parent else { throw SFTPTextPreviewError.stale }
            } catch SFTPError.server(let code, _) where code == 2 && comparison.item.remote == nil { break }
        }
        let local = try readLocal(comparison.local, expected: comparison.item.local)
        let remoteSnapshot = try await SFTPDirectorySyncPlanner.remoteSnapshot(request.remote, client: client)
        let remote: SFTPTextDocument?
        if let expected = comparison.item.remote {
            guard let remoteSnapshot, metadataMatches(expected, remoteSnapshot) else { throw SFTPTextPreviewError.stale }
            let document = try await SFTPTextDocument(data: client.readPreview(request.remote))
            guard expected.digest == nil || expected.digest == document.digest else { throw SFTPTextPreviewError.stale }
            remote = document
        } else {
            guard remoteSnapshot == nil else { throw SFTPTextPreviewError.stale }
            remote = nil
        }
        try Task.checkCancellation()
        return .init(local: local, remote: remote)
    }

    static func readLocal(_ path: SFTPLocalPath, expected: SFTPSyncSnapshot?) throws -> SFTPTextDocument? {
        guard let expected else {
            do { _ = try path.information() } catch let error as POSIXError where error.code == .ENOENT { return nil }
            throw SFTPTextPreviewError.stale
        }
        guard metadataMatches(expected, try SFTPDirectorySyncPlanner.localSnapshot(path)), let name = path.components.last else { throw SFTPTextPreviewError.stale }
        let parent = try path.parent()
        let descriptor = openat(parent.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw SFTPLocalPath.failure() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0 else { throw SFTPLocalPath.failure() }
        guard before.st_mode & S_IFMT == S_IFREG else { throw SFTPTextPreviewError.notRegular }
        guard before.st_size >= 0, before.st_size <= SFTPTextDocument.maximumBytes else { throw SFTPTextPreviewError.tooLarge }
        guard expected.identity == SFTPLocalIdentity(before) else { throw SFTPTextPreviewError.stale }
        var data = Data()
        while let chunk = try handle.read(upToCount: SFTPProtocol.chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= SFTPTextDocument.maximumBytes - data.count else { throw SFTPTextPreviewError.tooLarge }
            data.append(chunk)
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, SFTPLocalIdentity(before) == SFTPLocalIdentity(after),
              data.count == before.st_size, metadataMatches(expected, try SFTPDirectorySyncPlanner.localSnapshot(path)) else { throw SFTPError.fileChanged }
        let document = try SFTPTextDocument(data: data)
        guard expected.digest == nil || expected.digest == document.digest else { throw SFTPTextPreviewError.stale }
        return document
    }

    private static func metadataMatches(_ expected: SFTPSyncSnapshot, _ actual: SFTPSyncSnapshot) -> Bool {
        var metadata = expected
        metadata.digest = nil
        return metadata.matches(actual)
    }
}

struct SFTPTextDiffRow: Identifiable, Sendable {
    enum Kind: Sendable { case equal, added, removed, changed }
    let id: Int
    let localLine: Int?
    let remoteLine: Int?
    let local: String?
    let remote: String?
    let kind: Kind
}

/// Display fragments never change the source document or its logical line numbers.
struct SFTPTextDisplayRow: Identifiable, Sendable {
    let id: Int
    let source: SFTPTextDiffRow
    let segment: Int
    let local: String?
    let remote: String?
    let localRange: NSRange?
    let remoteRange: NSRange?
    let kind: SFTPTextDiffRow.Kind
    var localLine: Int? { local == nil ? nil : source.localLine }
    var remoteLine: Int? { remote == nil ? nil : source.remoteLine }
}

/// Difference blocks use display row IDs, but report original logical line ranges.
struct SFTPTextDifference: Sendable {
    let rows: Range<Int>
    let localLines: ClosedRange<Int>?
    let remoteLines: ClosedRange<Int>?
    let column: Int
    var firstRow: Int { rows.lowerBound }
    var location: String {
        func label(_ range: ClosedRange<Int>?) -> String {
            guard let range else { return "—" }
            return range.lowerBound == range.upperBound ? "L\(range.lowerBound)" : "L\(range.lowerBound)–\(range.upperBound)"
        }
        return L10n.tr("Local \(label(localLines)) · Remote \(label(remoteLines))")
    }
    static func collect(_ rows: [SFTPTextDisplayRow]) -> [Self] {
        var result: [Self] = [], start: Int?
        func append(_ end: Int) {
            guard let first = start else { return }
            let block = rows[first..<end]
            func lines(_ values: [Int]) -> ClosedRange<Int>? {
                guard let first = values.min(), let last = values.max() else { return nil }
                return first...last
            }
            let row = rows[first]
            let prefix = row.kind == .changed ? (row.local ?? "").commonPrefix(with: row.remote ?? "", options: .literal).utf16.count : 0
            result.append(.init(rows: row.id..<rows[end - 1].id + 1,
                localLines: lines(block.compactMap(\.localLine)), remoteLines: lines(block.compactMap(\.remoteLine)), column: prefix))
        }
        for index in rows.indices {
            if rows[index].kind != .equal { if start == nil { start = index } } else if start != nil { append(index); start = nil }
        }
        append(rows.count)
        return result
    }
}

/// Search and difference cursors intentionally do not share a position.
struct SFTPTextNavigation {
    private(set) var differenceIndex: Int?
    private(set) var searchIndex: Int?
    mutating func reset(differences: Int) { differenceIndex = differences > 0 ? 0 : nil; searchIndex = nil }
    mutating func resetSearch(hasMatches: Bool) { searchIndex = hasMatches ? 0 : nil }
    @discardableResult mutating func moveDifference(count: Int, forward: Bool) -> Bool {
        let previous = differenceIndex
        differenceIndex = Self.next(previous, count: count, forward: forward)
        return count > 0 && previous != nil && (forward ? previous == count - 1 : previous == 0)
    }
    mutating func moveSearch(count: Int, forward: Bool) { searchIndex = Self.next(searchIndex, count: count, forward: forward) }
    private static func next(_ current: Int?, count: Int, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current, current < count else { return forward ? 0 : count - 1 }
        return (current + (forward ? 1 : count - 1)) % count
    }
}

struct SFTPTextLayout: Sendable {
    static let segmentLimit = 1024
    struct Search {
        var targets: [Int] = []
        var highlighted: Set<Int> = []
    }
    private struct Group: Sendable {
        let source: SFTPTextDiffRow
        let range: Range<Int>
    }
    private var groups: [Group] = []
    private(set) var rows: [SFTPTextDisplayRow] = []
    private(set) var hasContinuations = false
    private(set) var maximumWidth = 0
    private(set) var differences: [SFTPTextDifference] = []

    init() {}
    init(content: SFTPTextPreviewContent) throws {
        let local = content.local?.lines ?? [], remote = content.remote?.lines ?? []
        let source: [SFTPTextDiffRow] = (0..<max(local.count, remote.count)).map { index in
            .init(id: index, localLine: index < local.count ? index + 1 : nil, remoteLine: index < remote.count ? index + 1 : nil,
                  local: index < local.count ? local[index] : nil, remote: index < remote.count ? remote[index] : nil, kind: .equal)
        }
        try self.init(source: source)
    }
    init(source: [SFTPTextDiffRow]) throws {
        for line in source {
            try Task.checkCancellation()
            let local = try Self.segments(line.local), remote = try Self.segments(line.remote)
            let start = rows.count, count = max(local.count, remote.count)
            hasContinuations = hasContinuations || count > 1
            for index in 0..<count {
                let lhs = index < local.count ? local[index] : nil, rhs = index < remote.count ? remote[index] : nil
                // Equal fragments within a changed logical line let navigation reach the actual change.
                let kind: SFTPTextDiffRow.Kind = line.kind == .changed && lhs?.0 == rhs?.0 ? .equal : line.kind
                maximumWidth = max(maximumWidth, lhs?.1.length ?? 0, rhs?.1.length ?? 0)
                rows.append(.init(id: rows.count, source: line, segment: index, local: lhs?.0, remote: rhs?.0,
                                  localRange: lhs?.1, remoteRange: rhs?.1, kind: kind))
            }
            groups.append(.init(source: line, range: start..<rows.count))
        }
        differences = SFTPTextDifference.collect(rows)
    }

    /// Search logical lines once so a match can cross display boundaries without being lost or counted twice.
    func search(_ query: String) -> Search {
        guard !query.isEmpty else { return Search() }
        var result = Search()
        for group in groups {
            func firstMatch(_ text: String?) -> NSRange? {
                guard let text, let match = text.range(of: query, options: .caseInsensitive) else { return nil }
                return NSRange(match, in: text)
            }
            let local = firstMatch(group.source.local), remote = firstMatch(group.source.remote)
            guard local != nil || remote != nil else { continue }
            var target: Int?
            for index in group.range {
                let row = rows[index]
                func overlaps(_ fragment: NSRange?, _ match: NSRange?) -> Bool {
                    guard let fragment, let match else { return false }
                    return NSIntersectionRange(fragment, match).length > 0
                }
                if overlaps(row.localRange, local) || overlaps(row.remoteRange, remote) {
                    target = target ?? row.id
                    result.highlighted.insert(row.id)
                }
            }
            if let target { result.targets.append(target) }
        }
        return result
    }

    private static func segments(_ text: String?) throws -> [(String, NSRange)] {
        guard let text else { return [] }
        var result: [(String, NSRange)] = []
        var fragment = String.UnicodeScalarView(), offset = 0, length = 0
        func flush() {
            result.append((String(fragment), NSRange(location: offset, length: length)))
            offset += length; length = 0; fragment = String.UnicodeScalarView()
        }
        // Scalar boundaries preserve every code point and never split a UTF-16 surrogate pair.
        for scalar in text.unicodeScalars {
            let size = scalar.value > 0xffff ? 2 : 1
            if length + size > segmentLimit { try Task.checkCancellation(); flush() }
            fragment.append(scalar); length += size
        }
        if length > 0 || result.isEmpty { flush() }
        return result
    }
}

enum SFTPTextDiff {
    /// LCS is limited to one million cells after trimming common prefixes/suffixes.
    static func rows(local: SFTPTextDocument?, remote: SFTPTextDocument?, ignoresWhitespace: Bool) throws -> [SFTPTextDiffRow] {
        try Task.checkCancellation()
        let lhs = local?.lines ?? [], rhs = remote?.lines ?? []
        func key(_ text: String) -> String {
            ignoresWhitespace ? String(text.unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) }) : text
        }
        let a = lhs.map(key), b = rhs.map(key)
        var prefix = 0, suffix = 0
        while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
        while suffix < min(a.count, b.count) - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let n = a.count - prefix - suffix, m = b.count - prefix - suffix
        guard (n + 1) * (m + 1) <= 1_000_000 else { throw SFTPTextPreviewError.complexDiff }
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        var table = [Int32](repeating: 0, count: (n + 1) * (m + 1))
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw SFTPTextPreviewError.complexDiff }
                for j in stride(from: m - 1, through: 0, by: -1) {
                    if j % 32 == 0 {
                        try Task.checkCancellation()
                        guard ProcessInfo.processInfo.systemUptime < deadline else { throw SFTPTextPreviewError.complexDiff }
                    }
                    table[i * (m + 1) + j] = a[prefix + i] == b[prefix + j] ?
                        table[(i + 1) * (m + 1) + j + 1] + 1 : max(table[(i + 1) * (m + 1) + j], table[i * (m + 1) + j + 1])
                }
            }
        }
        var pairs: [(Int?, Int?)] = (0..<prefix).map { ($0, $0) }
        var i = 0, j = 0, removed: [Int] = [], added: [Int] = []
        func flush() {
            for index in 0..<max(removed.count, added.count) {
                pairs.append((index < removed.count ? removed[index] : nil, index < added.count ? added[index] : nil))
            }
            removed = []; added = []
        }
        while i < n || j < m {
            try Task.checkCancellation()
            if i < n && j < m && a[prefix + i] == b[prefix + j] {
                flush(); pairs.append((prefix + i, prefix + j)); i += 1; j += 1
            } else if i < n && (j == m || table[(i + 1) * (m + 1) + j] >= table[i * (m + 1) + j + 1]) {
                removed.append(prefix + i); i += 1
            } else {
                added.append(prefix + j); j += 1
            }
        }
        flush()
        for index in 0..<suffix { pairs.append((a.count - suffix + index, b.count - suffix + index)) }
        return pairs.enumerated().map { id, pair in
            let kind: SFTPTextDiffRow.Kind = pair.0 == nil ? .added : pair.1 == nil ? .removed : a[pair.0!] == b[pair.1!] ? .equal : .changed
            return .init(id: id, localLine: pair.0.map { $0 + 1 }, remoteLine: pair.1.map { $0 + 1 },
                         local: pair.0.map { lhs[$0] }, remote: pair.1.map { rhs[$0] }, kind: kind)
        }
    }
}
#endif

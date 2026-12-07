#if os(macOS)
import CryptoKit
import Darwin
import Foundation

struct SFTPSyncOptions: Sendable {
    var includesHidden = false
    /// Relative paths (and their descendants), rather than ambiguous wildcard patterns.
    var exclusions: [String] = []
    var comparesContents = false
    var deletesTargetOnly = false

    /// Semicolon-separated input fits one row; quoted paths preserve literal separators.
    static func parseExclusions(_ text: String) throws -> [String] {
        let characters = Array(text)
        var result: [String] = [], value = "", index = 0
        var quoted = false, wasQuoted = false, closedQuote = false
        func append() throws {
            let path = wasQuoted ? value : value.trimmingCharacters(in: .whitespaces)
            if wasQuoted && path.isEmpty { throw SFTPError.localIO(L10n.tr("An excluded path cannot be empty.")) }
            if !path.isEmpty { result.append(path) }
            value = ""; wasQuoted = false; closedQuote = false
        }
        while index < characters.count {
            let character = characters[index]
            if quoted {
                if character == "\"" {
                    if index + 1 < characters.count && characters[index + 1] == "\"" { value.append(character); index += 1 } else { quoted = false; closedQuote = true }
                } else { value.append(character) }
            } else if character == ";" || character.isNewline {
                try append()
            } else if closedQuote {
                guard character.isWhitespace else { throw SFTPError.localIO(L10n.tr("Separate excluded paths with semicolons after a closing quote.")) }
            } else if character == "\"" && value.trimmingCharacters(in: .whitespaces).isEmpty {
                value = ""; quoted = true; wasQuoted = true
            } else { value.append(character) }
            index += 1
        }
        guard !quoted else { throw SFTPError.localIO(L10n.tr("Close the double quote around the excluded path.")) }
        try append()
        return result
    }
}

struct SFTPSyncSnapshot: Sendable {
    let attributes: SFTPAttributes
    let identity: SFTPLocalIdentity?
    var digest: Data?

    func matches(_ other: Self) -> Bool {
        let lhs = attributes, rhs = other.attributes
        guard lhs.permissions == rhs.permissions else { return false }
        if lhs.isDirectory { return identity.map { $0.device == other.identity?.device && $0.inode == other.identity?.inode } ?? true }
        return lhs.size == rhs.size && lhs.times?.modification == rhs.times?.modification &&
            (identity == nil || identity == other.identity) && (digest == nil || digest == other.digest)
    }
}

struct SFTPSyncItem: Identifiable, Sendable {
    enum Action: String, Sendable { case add = "Add", update = "Update", delete = "Delete", keep = "Keep", skip = "Skip", conflict = "Conflict" }
    enum ReportKind: String, Sendable { case unchanged = "Unchanged", kept = "Keep" }
    let id = UUID()
    let components: [String]
    let action: Action
    let reason: String
    let local: SFTPSyncSnapshot?
    let remote: SFTPSyncSnapshot?
    var reportKind: ReportKind? {
        guard action == .keep else { return nil }
        return local != nil && remote != nil ? .unchanged : .kept
    }
    var displayAction: String { reportKind?.rawValue ?? action.rawValue }
    var relativePath: String { components.joined(separator: "/") }
    var transfers: Bool { action == .add || action == .update || action == .delete }
}

/// Presentation only: it never removes items from an executable plan.
struct SFTPSyncPreviewFilter: Sendable {
    var differencesOnly = true
    var deletionsOnly = false
    var searchQuery = ""

    func visibleItems(_ items: [SFTPSyncItem]) -> [SFTPSyncItem] {
        let filter = SFTPListFilter(query: searchQuery)
        return eligibleItems(items).filter { filter.matches($0.relativePath) }
    }

    func eligibleItems(_ items: [SFTPSyncItem]) -> [SFTPSyncItem] {
        items.filter { item in
            if item.action == .conflict { return true }
            if item.action == .skip { return false }
            if deletionsOnly { return item.action == .delete }
            return !differencesOnly || item.action != .keep
        }
    }

    func visibleSkippedItems(_ items: [SFTPSyncItem]) -> [SFTPSyncItem] {
        guard !deletionsOnly else { return [] }
        let filter = SFTPListFilter(query: searchQuery)
        return items.filter { $0.action == .skip && filter.matches($0.relativePath) }
    }

    func hiddenChangeCount(_ items: [SFTPSyncItem]) -> Int {
        items.filter(\.transfers).count - visibleItems(items).filter(\.transfers).count
    }

    func hiddenConflictCount(_ items: [SFTPSyncItem]) -> Int {
        items.filter { $0.action == .conflict }.count - visibleItems(items).filter { $0.action == .conflict }.count
    }
}

struct SFTPSyncPlan: Sendable {
    let id = UUID()
    let session: SSHSession
    let localRoot: URL
    let remoteRoot: SFTPPath
    let direction: SFTPTransferBatch.Direction
    let options: SFTPSyncOptions
    let items: [SFTPSyncItem]
    let localRootSnapshot: SFTPSyncSnapshot
    let remoteRootSnapshot: SFTPSyncSnapshot
    var hasConflicts: Bool { items.contains { $0.action == .conflict } }
    var deletionCount: Int { items.filter { $0.action == .delete }.count }
    var changeCount: Int { items.filter(\.transfers).count }
    var skippedItems: [SFTPSyncItem] { items.filter { $0.action == .skip } }
    var unchangedCount: Int { items.filter { $0.reportKind == .unchanged }.count }
    var keptCount: Int { items.filter { $0.reportKind == .kept }.count }
    var noChangesDescription: String { L10n.tr("No changes to synchronize. ") + previewSummary }
    var conflictCount: Int { items.filter { $0.action == .conflict }.count }
    var previewSummary: String {
        var parts = [L10n.tr("\(items.count) items")]
        let categories: [(SFTPSyncItem.Action, String)] = [(.add, L10n.tr("to add")), (.update, L10n.tr("to update")), (.delete, L10n.tr("to delete")),
            (.keep, ""), (.skip, L10n.tr("skipped")), (.conflict, L10n.tr("conflicts"))]
        for (action, label) in categories {
            if action == .keep {
                if unchangedCount > 0 { parts.append(L10n.tr("\(unchangedCount) unchanged")) }
                if keptCount > 0 { parts.append(L10n.tr("\(keptCount) kept")) }
                continue
            }
            let count = items.filter { $0.action == action }.count
            if count > 0 { parts.append("\(count) \(label)") }
        }
        return parts.joined(separator: " · ")
    }
}

/// A preview is bound to the selected session and roots. No traversal follows links.
actor SFTPDirectorySyncPlanner {
    private let limits: SFTPDirectoryScanner.Limits
    private var count = 0
    private var bytes = 0
    private var options = SFTPSyncOptions()
    private var local: [String: SFTPSyncSnapshot] = [:]
    private var remote: [String: SFTPSyncSnapshot] = [:]
    private var reports: [SFTPSyncItem] = []
    init(limits: SFTPDirectoryScanner.Limits = .init()) { self.limits = limits }

    private func reserve(_ components: [String]) throws {
        try Task.checkCancellation()
        let size = components.joined(separator: "/").utf8.count
        guard components.count <= limits.depth, count < limits.items,
              size <= limits.pathBytes - bytes else { throw SFTPError.directoryLimitExceeded }
        count += 1; bytes += size
    }
    private func excluded(_ parts: [String]) -> Bool {
        if !options.includesHidden && parts.contains(where: { $0.hasPrefix(".") }) { return true }
        let path = parts.joined(separator: "/")
        return options.exclusions.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
    private func report(_ parts: [String], _ reason: String, conflict: Bool = false) {
        reports.append(.init(components: parts, action: conflict ? .conflict : .skip,
                             reason: reason, local: nil, remote: nil))
    }
    private func names(_ names: [String], parent: [String]) throws -> [String] {
        let groups = Dictionary(grouping: names) { $0.precomposedStringWithCanonicalMapping.lowercased() }
        var result: [String] = []
        for name in names.sorted() {
            let parts = parent + [name]
            try reserve(parts)
            if excluded(parts) { report(parts, L10n.tr("Excluded by the selected hidden-file or relative-path rule.")); continue }
            guard SFTPLocalPath.validComponent(name), groups[name.precomposedStringWithCanonicalMapping.lowercased()]?.count == 1 else {
                report(parts, L10n.tr("Filename cannot map safely and uniquely on both sides."), conflict: true); continue
            }
            result.append(name)
        }
        return result
    }
    func build(localRoot: URL, remoteRoot: SFTPPath, direction: SFTPTransferBatch.Direction,
               options: SFTPSyncOptions, session: SSHSession, client: any SFTPFileService) async throws -> SFTPSyncPlan {
        self.options = options
        count = 0; bytes = 0; local = [:]; remote = [:]; reports = []
        guard options.exclusions.allSatisfy({ !$0.isEmpty && $0.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { SFTPLocalPath.validComponent(String($0)) } }) else {
            throw SFTPError.localIO(L10n.tr("Exclusions must be relative paths without wildcard patterns or parent components."))
        }
        let root = try SFTPLocalPath(root: localRoot, components: [])
        let localSnapshot = try Self.localSnapshot(root)
        let canonical = try await client.realPath(remoteRoot)
        let remoteSnapshot = try await Self.remoteSnapshot(canonical, client: client)
        guard localSnapshot.attributes.isDirectory, let remoteSnapshot, remoteSnapshot.attributes.isDirectory else {
            throw SFTPError.localIO(L10n.tr("Choose two existing directories. Symbolic-link roots are not supported."))
        }
        // Reject a link even if realpath resolved it to an ordinary directory.
        guard try await client.attributes(remoteRoot, followSymbolicLinks: false).isDirectory else { throw SFTPError.invalidPath }
        try await scanLocal(root, parts: [])
        try await scanRemote(canonical, parts: [], client: client)
        var items = reports
        let mappings = Dictionary(grouping: Array(local.keys) + Array(remote.keys)) { $0.precomposedStringWithCanonicalMapping.lowercased() }
        for group in mappings.values where Set(group.map { Data($0.utf8) }).count > 1 {
            for key in group {
                items.append(.init(components: key.split(separator: "/").map(String.init), action: .conflict,
                                   reason: L10n.tr("The two sides contain names that differ only by case or Unicode normalization."), local: local[key], remote: remote[key]))
            }
        }
        let blocked = items.filter { $0.action == .conflict }.map(\.relativePath)
        for key in Set(local.keys).union(remote.keys).sorted(by: { lhs, rhs in
            let a = lhs.split(separator: "/").count, b = rhs.split(separator: "/").count
            return a == b ? lhs < rhs : a < b
        }) {
            if blocked.contains(where: { key == $0 || key.hasPrefix($0 + "/") }) { continue }
            let parts = key.split(separator: "/").map(String.init)
            var lhs = local[key], rhs = remote[key]
            let source = direction == .upload ? lhs : rhs
            let target = direction == .upload ? rhs : lhs
            var action: SFTPSyncItem.Action = .keep
            var reason = L10n.tr("Target-only item retained; synchronization does not delete.")
            if source == nil, let target, options.deletesTargetOnly {
                let protected = reports.contains { $0.relativePath.hasPrefix(key + "/") }
                if target.attributes.isDirectory && protected {
                    reason = L10n.tr("Directory retained because it contains excluded or unscannable items.")
                } else {
                    action = .delete; reason = L10n.tr("Mirror mode: delete target-only item. This cannot be undone.")
                }
            }
            if let source {
                if source.attributes.isSymbolicLink || (!source.attributes.isDirectory && !source.attributes.isRegularFile) {
                    action = .skip; reason = L10n.tr("Symbolic link or unsupported source type; not followed.")
                } else if let target {
                    if source.attributes.isDirectory && target.attributes.isDirectory {
                        reason = L10n.tr("Directory exists on both sides.")
                    } else if source.attributes.isRegularFile && target.attributes.isRegularFile {
                        if options.comparesContents {
                            do {
                                lhs?.digest = try Self.localDigest(try rootAt(localRoot, parts))
                                rhs?.digest = try await Self.remoteDigest(try remoteAt(canonical, parts), client: client)
                                // A moving file must not produce a trusted preview.
                                let localAfter = try Self.localSnapshot(try rootAt(localRoot, parts), digest: lhs?.digest)
                                guard let remoteAfter = try await Self.remoteSnapshot(try remoteAt(canonical, parts), client: client, digest: rhs?.digest),
                                      let expectedLocal = lhs, let expectedRemote = rhs,
                                      expectedLocal.matches(localAfter), expectedRemote.matches(remoteAfter) else { throw SFTPError.fileChanged }
                                action = lhs?.digest == rhs?.digest ? .keep : .update
                                reason = action == .keep ? L10n.tr("SHA-256 contents match.") : L10n.tr("Contents differ; replace the target file.")
                            } catch {
                                if error is CancellationError { throw error }
                                action = .conflict; reason = L10n.tr("Content comparison failed: ") + error.localizedDescription
                            }
                        } else {
                            let same = source.attributes.size != nil && source.attributes.times != nil &&
                                source.attributes.size == target.attributes.size && source.attributes.times?.modification == target.attributes.times?.modification
                            action = same ? .keep : .update
                            reason = same ? L10n.tr("Size and modification time match; contents are not verified.") : L10n.tr("Metadata differs; replace the target file.")
                        }
                    } else { action = .conflict; reason = L10n.tr("File, directory or symbolic-link type conflict. Resolve it and preview again.") }
                } else { action = .add; reason = source.attributes.isDirectory ? L10n.tr("Create missing directory.") : L10n.tr("Copy missing file.") }
            }
            items.append(.init(components: parts, action: action, reason: reason, local: lhs, remote: rhs))
        }
        guard items.count <= limits.items else { throw SFTPError.directoryLimitExceeded }
        return .init(session: session, localRoot: localRoot, remoteRoot: canonical, direction: direction, options: options,
                     items: items, localRootSnapshot: localSnapshot, remoteRootSnapshot: remoteSnapshot)
    }
    private func scanLocal(_ root: SFTPLocalPath, parts: [String]) async throws {
        do {
            let folder = try rootAt(root.root, parts)
            for name in try names(folder.openDirectory().names(limit: limits.items - count), parent: parts) {
                let child = parts + [name], key = child.joined(separator: "/")
                do {
                    let snapshot = try Self.localSnapshot(try rootAt(root.root, child))
                    local[key] = snapshot
                    if snapshot.attributes.isDirectory { try await scanLocal(root, parts: child) }
                } catch { try handle(error, parts: child) }
            }
        } catch { try handle(error, parts: parts) }
    }
    private func scanRemote(_ root: SFTPPath, parts: [String], client: any SFTPFileService) async throws {
        do {
            let entries = try await client.listDirectory(try remoteAt(root, parts), limit: limits.items - count)
            guard entries.allSatisfy({ String(data: $0.filename, encoding: .utf8) != nil }) else {
                throw SFTPError.localIO(L10n.tr("Directory contains a filename that is not UTF-8."))
            }
            for name in try names(entries.map(\.displayName), parent: parts) {
                let child = parts + [name], key = child.joined(separator: "/")
                do {
                    let snapshot = try await Self.remoteSnapshot(try remoteAt(root, child), client: client)
                    guard let snapshot else { throw SFTPError.fileChanged }
                    remote[key] = snapshot
                    if snapshot.attributes.isDirectory { try await scanRemote(root, parts: child, client: client) }
                } catch { try handle(error, parts: child) }
            }
        } catch { try handle(error, parts: parts) }
    }
    private func handle(_ error: Error, parts: [String]) throws {
        if error is CancellationError || (error as? SFTPError) == .cancelled || (error as? SFTPError) == .directoryLimitExceeded { throw error }
        report(parts, L10n.tr("Cannot scan: ") + error.localizedDescription, conflict: true)
    }
    static func localSnapshot(_ path: SFTPLocalPath, digest: Data? = nil) throws -> SFTPSyncSnapshot {
        .init(attributes: try path.attributes(), identity: SFTPLocalIdentity(try path.information()), digest: digest)
    }
    static func remoteSnapshot(_ path: SFTPPath, client: any SFTPFileService, digest: Data? = nil) async throws -> SFTPSyncSnapshot? {
        do { return .init(attributes: try await client.attributes(path, followSymbolicLinks: false), identity: nil, digest: digest) } catch SFTPError.server(let code, _) where code == 2 { return nil }
    }
    static func localDigest(_ path: SFTPLocalPath, progress: @Sendable (UInt64, UInt64) -> Void = { _, _ in }) throws -> Data {
        let parent = try path.parent()
        let descriptor = openat(parent.fd, path.components.last!, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw SFTPLocalPath.failure() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw SFTPError.fileChanged }
        let original = SFTPLocalIdentity(info)
        progress(0, UInt64(max(0, info.st_size)))
        var total: UInt64 = 0
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: SFTPProtocol.chunkSize), !chunk.isEmpty else { break }
            total += UInt64(chunk.count)
            guard total <= UInt64(max(0, info.st_size)) else { throw SFTPError.fileChanged }
            hash.update(data: chunk)
            progress(total, UInt64(max(0, info.st_size)))
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, original == SFTPLocalIdentity(after), total == UInt64(max(0, info.st_size)) else { throw SFTPError.fileChanged }
        return Data(hash.finalize())
    }
    static func remoteDigest(_ path: SFTPPath, client: any SFTPFileService,
                             progress: @escaping @Sendable (UInt64, UInt64) -> Void = { _, _ in }) async throws -> Data {
        try await client.verificationDigest(path, progress: progress)
    }
}

private func rootAt(_ root: URL, _ parts: [String]) throws -> SFTPLocalPath { try SFTPLocalPath(root: root, components: parts) }
private func remoteAt(_ root: SFTPPath, _ parts: [String]) throws -> SFTPPath {
    try parts.reduce(root) { try $0.appending(component: Data($1.utf8)) }
}

struct SFTPSyncGuard: Sendable {
    let localRoot: URL
    let remoteRoot: SFTPPath
    let item: SFTPSyncItem
    let localRootSnapshot: SFTPSyncSnapshot
    let remoteRootSnapshot: SFTPSyncSnapshot

    func validate(client: any SFTPFileService, progress: @escaping @Sendable (SFTPTransferProgress.Verification) -> Void = { _ in }) async throws {
        guard localRootSnapshot.matches(try SFTPDirectorySyncPlanner.localSnapshot(rootAt(localRoot, []))),
              let remote = try await SFTPDirectorySyncPlanner.remoteSnapshot(remoteRoot, client: client),
              remoteRootSnapshot.matches(remote), try await client.realPath(remoteRoot) == remoteRoot else { throw SFTPError.fileChanged }
        var parent = remoteRoot
        for name in item.components.dropLast() {
            parent = try parent.appending(component: Data(name.utf8))
            do {
                guard try await client.attributes(parent, followSymbolicLinks: false).isDirectory,
                      try await client.realPath(parent) == parent else { throw SFTPError.fileChanged }
            } catch SFTPError.server(let code, _) where code == 2 && item.remote == nil {
                break
            }
        }
        let localPath = try rootAt(localRoot, item.components)
        let remotePath = try remoteAt(remoteRoot, item.components)
        var local: SFTPSyncSnapshot?
        do { local = try SFTPDirectorySyncPlanner.localSnapshot(localPath) } catch let error as POSIXError where error.code == .ENOENT { local = nil }
        var remoteItem = try await SFTPDirectorySyncPlanner.remoteSnapshot(remotePath, client: client)
        if item.local?.digest != nil, local?.attributes.isRegularFile == true { local?.digest = try SFTPDirectorySyncPlanner.localDigest(localPath, progress: {
            progress(.init(stage: .planLocal, bytesRead: $0, totalBytes: $1))
        }) }
        if item.remote?.digest != nil, remoteItem?.attributes.isRegularFile == true {
            remoteItem?.digest = try await SFTPDirectorySyncPlanner.remoteDigest(remotePath, client: client, progress: {
                progress(.init(stage: .planRemote, bytesRead: $0, totalBytes: $1))
            })
        }
        guard same(item.local, local), same(item.remote, remoteItem) else {
            throw SFTPError.localIO(L10n.tr("Synchronization preview is stale. Source or target changed; generate a new preview."))
        }
    }
    private func same(_ expected: SFTPSyncSnapshot?, _ actual: SFTPSyncSnapshot?) -> Bool {
        switch (expected, actual) {
        case (nil, nil): true
        case (let lhs?, let rhs?): lhs.matches(rhs)
        default: false
        }
    }
}
#endif

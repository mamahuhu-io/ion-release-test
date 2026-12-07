#if os(macOS)
import Foundation

struct SFTPRecursiveContext: Sendable {
    let local: SFTPLocalPath
    let remoteRoot: SFTPPath
    var sourceAttributes: SFTPAttributes?
}

actor SFTPDirectoryScanner {
    typealias Emit = @Sendable (SFTPTransferRequest) async throws -> UUID
    struct Limits: Sendable {
        var depth = 64
        var items = 10000
        var pathBytes = 8 * 1024 * 1024
    }
    private struct Traversal {
        let root: SFTPPath
        let access: URL
        var dependency: UUID?
        var depth = 0
        func child(_ id: UUID) -> Self { Self(root: root, access: access, dependency: id, depth: depth + 1) }
    }
    private let limits: Limits
    private var count = 0
    private var pathBytes = 0
    private var enumeratedNames = 0
    private var enumeratedBytes = 0
    init(limits: Limits = Limits()) { self.limits = limits }

    private func reserve(_ path: SFTPPath, depth: Int) throws {
        try Task.checkCancellation()
        guard depth <= limits.depth, count < limits.items,
              path.bytes.count <= limits.pathBytes - pathBytes else {
            throw SFTPError.localIO(L10n.tr("Directory scan limit reached. The batch is incomplete."))
        }
        count += 1
        pathBytes += path.bytes.count
    }
    private func recordNames(_ names: [String]) throws {
        guard names.count <= limits.items - enumeratedNames else { throw SFTPError.directoryLimitExceeded }
        for name in names {
            guard name.utf8.count <= limits.pathBytes - enumeratedBytes else { throw SFTPError.directoryLimitExceeded }
            enumeratedBytes += name.utf8.count
        }
        enumeratedNames += names.count
    }
    private func collisions(_ names: [String]) -> Set<String> {
        let groups = Dictionary(grouping: names) { $0.precomposedStringWithCanonicalMapping.lowercased() }
        return Set(groups.values.filter { $0.count > 1 }.flatMap { $0 })
    }
    private func report(_ path: SFTPPath, local: URL?, message: String, failed: Bool = false, emit: Emit) async throws {
        _ = try await emit(SFTPTransferRequest(operation: .scanReport(path, local), expectedBytes: 0,
                                               initialState: failed ? .failed : .skipped, message: message))
    }

    func upload(_ urls: [URL], directory: SFTPPath, emit: Emit) async throws {
        let duplicates = collisions(urls.map(\.lastPathComponent))
        for url in urls {
            try Task.checkCancellation()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let path = try SFTPLocalPath(root: url, components: [])
            let remote = try directory.appending(component: Data(url.lastPathComponent.utf8))
            if duplicates.contains(url.lastPathComponent) {
                try reserve(remote, depth: 0)
                try await report(remote, local: url, message: L10n.tr("Name mapping conflict; item not transferred."), failed: true, emit: emit)
            } else {
                try await uploadItem(path, remote: remote, traversal: Traversal(root: directory, access: url), emit: emit)
            }
        }
    }

    private func uploadItem(_ local: SFTPLocalPath, remote: SFTPPath, traversal: Traversal, emit: Emit) async throws {
        let root = traversal.root, access = traversal.access, dependency = traversal.dependency, depth = traversal.depth
        try reserve(remote, depth: depth)
        do {
            let attributes = try local.attributes()
            let context = SFTPRecursiveContext(local: attributes.isRegularFile ? try local.capturingIdentity() : local,
                                               remoteRoot: root, sourceAttributes: attributes)
            if attributes.isSymbolicLink {
                try await report(remote, local: local.url, message: L10n.tr("Symbolic link skipped; links are not followed."), emit: emit)
            } else if attributes.isDirectory {
                let id = try await emit(SFTPTransferRequest(operation: .ensureRemoteDirectory(remote), accessURL: access,
                                                           expectedBytes: 0, dependencyID: dependency, recursive: context))
                let names = try local.openDirectory().names(limit: limits.items - enumeratedNames)
                try recordNames(names)
                let duplicateNames = collisions(names)
                for name in names {
                    let child = try remote.appending(component: Data(name.utf8))
                    if duplicateNames.contains(name) {
                        try reserve(child, depth: depth + 1)
                        try await report(child, local: nil, message: L10n.tr("Name mapping conflict; item not transferred."), failed: true, emit: emit)
                    } else {
                        try await uploadItem(local.appending(name), remote: child, traversal: traversal.child(id), emit: emit)
                    }
                }
            } else if attributes.isRegularFile {
                _ = try await emit(SFTPTransferRequest(operation: .upload(local.url, remote), accessURL: access,
                                                       expectedBytes: attributes.size, dependencyID: dependency, recursive: context))
            } else {
                try await report(remote, local: local.url, message: L10n.tr("Unsupported file type skipped."), emit: emit)
            }
        } catch {
            if error is CancellationError { throw error }
            if case SFTPError.directoryLimitExceeded = error { throw error }
            // The global budget must stop traversal, rather than converting it into per-item success.
            if count >= limits.items || pathBytes >= limits.pathBytes || depth >= limits.depth { throw error }
            try await report(remote, local: local.url, message: L10n.tr("Scan failed: ") + error.localizedDescription, failed: true, emit: emit)
        }
    }

    func download(_ entries: [SFTPEntry], directory: SFTPPath, folder: URL,
                  client: any SFTPFileService, emit: Emit) async throws {
        let root = folder.resolvingSymlinksInPath()
        let duplicates = collisions(entries.map(\.displayName))
        for entry in entries {
            let remote = try directory.appending(component: entry.filename)
            if let name = String(data: entry.filename, encoding: .utf8), SFTPLocalPath.validComponent(name),
               !duplicates.contains(name) {
                let local = try SFTPLocalPath(root: root, components: [name])
                try await downloadItem(remote, local: local, traversal: Traversal(root: directory, access: folder), client: client, emit: emit)
            } else {
                try reserve(remote, depth: 0)
                try await report(remote, local: nil, message: L10n.tr("Filename cannot map safely to a unique local name."), failed: true, emit: emit)
            }
        }
    }

    private func downloadItem(_ remote: SFTPPath, local: SFTPLocalPath, traversal: Traversal,
                              client: any SFTPFileService, emit: Emit) async throws {
        let root = traversal.root, access = traversal.access, dependency = traversal.dependency, depth = traversal.depth
        try reserve(remote, depth: depth)
        do {
            let attributes = try await client.attributes(remote, followSymbolicLinks: false)
            let context = SFTPRecursiveContext(local: local, remoteRoot: root, sourceAttributes: attributes)
            if attributes.isSymbolicLink {
                try await report(remote, local: local.url, message: L10n.tr("Symbolic link skipped; links are not followed."), emit: emit)
            } else if attributes.isDirectory {
                let id = try await emit(SFTPTransferRequest(operation: .ensureLocalDirectory(remote, local), accessURL: access,
                                                           expectedBytes: 0, dependencyID: dependency, recursive: context))
                let entries = try await client.listDirectory(remote, limit: limits.items - enumeratedNames)
                try recordNames(entries.map(\.displayName))
                let duplicates = collisions(entries.map(\.displayName))
                for entry in entries {
                    let child = try remote.appending(component: entry.filename)
                    if let name = String(data: entry.filename, encoding: .utf8), SFTPLocalPath.validComponent(name),
                       !duplicates.contains(name) {
                        try await downloadItem(child, local: local.appending(name), traversal: traversal.child(id), client: client, emit: emit)
                    } else {
                        try reserve(child, depth: depth + 1)
                        try await report(child, local: nil, message: L10n.tr("Filename cannot map safely to a unique local name."), failed: true, emit: emit)
                    }
                }
            } else if attributes.isRegularFile {
                _ = try await emit(SFTPTransferRequest(operation: .download(remote, local.url), accessURL: access,
                                                       expectedBytes: attributes.size, dependencyID: dependency, recursive: context))
            } else {
                try await report(remote, local: local.url, message: L10n.tr("Unsupported or unknown file type skipped."), emit: emit)
            }
        } catch {
            if error is CancellationError { throw error }
            if case SFTPError.directoryLimitExceeded = error { throw error }
            if count >= limits.items || pathBytes >= limits.pathBytes || depth >= limits.depth { throw error }
            try await report(remote, local: local.url, message: L10n.tr("Scan failed: ") + error.localizedDescription, failed: true, emit: emit)
        }
    }
}
#endif

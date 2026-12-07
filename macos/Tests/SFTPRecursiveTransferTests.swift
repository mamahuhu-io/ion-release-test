import Darwin
import Foundation
import Testing
@testable import Ghostty

actor RecursiveFileService: SFTPFileService {
    var directories: Set<String> = ["/"]
    var files: [String: Data] = [:]
    var links: Set<String> = []
    var deny: Set<String> = []
    var delay: UInt64 = 0
    private var failsNextTransfer = false
    func failNextTransfer() { failsNextTransfer = true }
    private var enforcesOverwrite = false
    func enforceOverwritePolicy() { enforcesOverwrite = true }
    private var disappearAfterReads: [String: Int] = [:]
    func disappear(_ path: String, afterAttributeReads count: Int) { disappearAfterReads[path] = count }
    private(set) var closed = 0
    private(set) var writes: [String] = []
    func configure(directories: Set<String> = [], files: [String: Data] = [:], links: Set<String> = [],
                   deny: Set<String> = [], delay: UInt64 = 0) {
        self.directories.formUnion(directories); self.files.merge(files) { _, new in new }
        self.links = links; self.deny = deny; self.delay = delay
    }
    func realPath(_ path: SFTPPath) async throws -> SFTPPath { path }
    func attributes(_ path: SFTPPath, followSymbolicLinks: Bool) async throws -> SFTPAttributes {
        let name = path.displayName
        if let remaining = disappearAfterReads[name] {
            disappearAfterReads[name] = remaining - 1
            if remaining == 1 { files.removeValue(forKey: name) }
        }
        if deny.contains(name) { throw SFTPError.server(code: 3, message: "denied") }
        if links.contains(name) { return .init(permissions: 0o120777) }
        if directories.contains(name) { return .init(permissions: 0o040755) }
        if let bytes = files[name] { return .init(size: UInt64(bytes.count), permissions: 0o100600) }
        throw SFTPError.server(code: 2, message: "missing")
    }
    func listDirectory(_ path: SFTPPath, limit: Int) async throws -> [SFTPEntry] {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        if deny.contains(path.displayName) { throw SFTPError.server(code: 3, message: "denied") }
        let prefix = path.displayName == "/" ? "/" : path.displayName + "/"
        let names = Set(Array(directories) + Array(files.keys) + Array(links)).filter {
            $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).isEmpty && !$0.dropFirst(prefix.count).contains("/")
        }
        guard names.count <= limit else { throw SFTPError.directoryLimitExceeded }
        var entries: [SFTPEntry] = []
        for name in names.sorted() {
            entries.append(SFTPEntry(filename: Data(name.dropFirst(prefix.count).utf8),
                                      attributes: try await attributes(SFTPPath(name), followSymbolicLinks: false)))
        }
        return entries
    }
    func read(_ path: SFTPPath, offset: UInt64, length: Int) async throws -> Data? {
        guard let data = files[path.displayName] else { throw SFTPError.server(code: 2, message: "missing") }
        guard offset < data.count else { return nil }
        return data.subdata(in: Int(offset)..<min(data.count, Int(offset) + length))
    }
    func close() async { closed += 1 }
    func upload(local: URL, to destination: SFTPPath, overwrite: SFTPOverwritePolicy,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        if failsNextTransfer { failsNextTransfer = false; throw SFTPError.connectionClosed }
        if enforcesOverwrite, overwrite == .failIfExists, files[destination.displayName] != nil { throw SFTPError.localIO("Replacement was not authorized.") }
        files[destination.displayName] = try Data(contentsOf: local)
        writes.append(destination.displayName)
    }
    func upload(local: SFTPLocalPath, to destination: SFTPPath, overwrite: SFTPOverwritePolicy,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try await upload(local: local.url, to: destination, overwrite: overwrite, progress: progress)
    }
    func download(_ source: SFTPPath, to destination: URL, overwrite: SFTPOverwritePolicy,
                  progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        guard let bytes = files[source.displayName] else { throw SFTPError.connectionClosed }
        if failsNextTransfer { failsNextTransfer = false; throw SFTPError.connectionClosed }
        if enforcesOverwrite, overwrite == .failIfExists, FileManager.default.fileExists(atPath: destination.path) { throw SFTPError.localIO("Replacement was not authorized.") }
        try bytes.write(to: destination)
        writes.append(source.displayName)
    }
    func download(_ source: SFTPPath, to destination: SFTPLocalPath, overwrite: SFTPOverwritePolicy,
                  progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try await download(source, to: destination.url, overwrite: overwrite, progress: progress)
    }
    func createDirectory(_ path: SFTPPath, permissions: UInt32) async throws { directories.insert(path.displayName) }
    func rename(_ source: SFTPPath, to destination: SFTPPath, overwrite: SFTPOverwritePolicy) async throws {}
    func removeFile(_ path: SFTPPath) async throws { files.removeValue(forKey: path.displayName); links.remove(path.displayName) }
    func removeEmptyDirectory(_ path: SFTPPath) async throws {
        let prefix = path.displayName + "/"
        guard !Array(files.keys).contains(where: { $0.hasPrefix(prefix) }), !directories.contains(where: { $0.hasPrefix(prefix) }) else {
            throw SFTPError.server(code: 4, message: "not empty")
        }
        directories.remove(path.displayName)
    }
}

@MainActor
struct SFTPRecursiveTransferTests {
    private let sessionFactory = SFTPTestSessionFactory()
    private func session() -> SSHSession { sessionFactory.ready(alias: "recursive-test") }
    private func temporary() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/ion-recursive-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    private func finished(_ queue: SFTPTransferQueue, _ id: UUID) async throws {
        for _ in 0..<10000 {
            if queue.batches.first(where: { $0.id == id })?.scanState.isActive == false &&
                !queue.jobs(in: id).contains(where: { $0.state.isActive }) { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw SFTPError.timeout
    }

    @Test func recursiveUploadPreservesEmptyDirectoriesAndSkipsLinkLoops() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("中文 folder")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: source.appendingPathComponent("file.txt"))
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("loop").path, withDestinationPath: source.path)
        let service = RecursiveFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.uploadRecursively([source], directory: SFTPPath("/"), session: session())
        try await finished(queue, id)
        #expect(queue.batches.first?.scanState == .complete)
        #expect(await service.directories.contains("/中文 folder/empty"))
        #expect(await service.files["/中文 folder/file.txt"] == Data("hello".utf8))
        #expect(queue.jobs(in: id).filter { $0.state == .skipped }.count == 1)
        #expect(queue.jobs(in: id).filter { $0.state == .completed }.count == 3)
    }

    @Test func recursiveDownloadOrdersParentsAndPreservesStructure() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = RecursiveFileService()
        await service.configure(directories: ["/tree", "/tree/empty", "/tree/deep"],
                                files: ["/tree/deep/中文.txt": Data("data".utf8)], links: ["/tree/loop"])
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.downloadRecursively([.init(filename: Data("tree".utf8), attributes: .init(permissions: 0o040755))],
                                              directory: SFTPPath("/"), folder: root, session: session())
        try await finished(queue, id)
        #expect(try Data(contentsOf: root.appendingPathComponent("tree/deep/中文.txt")) == Data("data".utf8))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("tree/empty").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("tree/loop").path))
        #expect(queue.jobs(in: id).filter { $0.state == .skipped }.count == 1)
        #expect(queue.jobs(in: id).filter { $0.state == .failed }.isEmpty)
    }

    @Test func localAnchorsRejectTraversalAndExistingOrReplacedSymlinkParents() throws {
        let root = try temporary(), outside = try temporary()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        for name in ["..", ".", "a/b", "a:b", "", String(repeating: "a", count: 256)] {
            #expect(throws: (any Error).self) { try SFTPLocalPath(root: root, components: [name]) }
        }
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: outside.path)
        let directory = try SFTPLocalPath(root: root, components: ["link", "child"])
        #expect(throws: (any Error).self) { try directory.createDirectory() }
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("child").path))
        let safe = try SFTPLocalPath(root: root, components: ["safe"])
        try safe.createDirectory()
        try FileManager.default.removeItem(at: safe.url)
        try FileManager.default.createSymbolicLink(atPath: safe.url.path, withDestinationPath: outside.path)
        #expect(throws: (any Error).self) { try safe.appending("file").parent() }
    }

    @Test func caseAndUnicodeMappingConflictsDoNotPublishConflictingFiles() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = RecursiveFileService()
        await service.configure(directories: ["/tree"], files: ["/tree/A": Data([1]), "/tree/a": Data([2])])
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.downloadRecursively([.init(filename: Data("tree".utf8), attributes: .init(permissions: 0o040755))],
                                              directory: SFTPPath("/"), folder: root, session: session())
        try await finished(queue, id)
        #expect(queue.batches.first?.scanState == .failed)
        #expect(queue.jobs(in: id).filter { $0.state == .failed }.count == 2)
        #expect(await service.writes.isEmpty)
        queue.retryBatch(id, session: session())
        #expect(await service.writes.isEmpty)
    }

    @Test func depthAndItemLimitsKeepIncompleteScanVisible() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("tree")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("a/b/c"), withIntermediateDirectories: true)
        let service = RecursiveFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.uploadRecursively([source], directory: SFTPPath("/"), session: session(), limits: .init(depth: 1, items: 10))
        try await finished(queue, id)
        #expect(queue.batches.first?.scanState == .failed)
        #expect(!queue.jobs(in: id).contains { $0.operation.remotePath.displayName.hasSuffix("/c") })
        let second = try queue.uploadRecursively([source], directory: SFTPPath("/"), session: session(), limits: .init(items: 1))
        try await finished(queue, second)
        #expect(queue.batches.first(where: { $0.id == second })?.scanState == .failed)
    }

    @Test func failedParentBlocksDescendantsAndCanBeSafelyRetried() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("tree")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        try Data([1, 2, 3]).write(to: source.appendingPathComponent("file"))
        let service = RecursiveFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        await service.configure(deny: ["/"])
        let ssh = session(), id = try queue.uploadRecursively([source], directory: SFTPPath("/"), session: ssh)
        try await finished(queue, id)
        #expect(queue.jobs(in: id).allSatisfy { $0.state == .failed })
        #expect(await service.writes.isEmpty)
        await service.configure()
        queue.retryBatch(id, session: ssh)
        try await finished(queue, id)
        #expect(queue.jobs(in: id).allSatisfy { $0.state == .completed })
        #expect(await service.files["/tree/file"] == Data([1, 2, 3]))
    }

    @Test func snapshotDetectsSameSizeSourceReplacementAndMetadataBudgetStopsScan() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("source")
        try Data([1, 2, 3]).write(to: file)
        let captured = try SFTPLocalPath(root: file, components: []).capturingIdentity()
        try FileManager.default.removeItem(at: file)
        try Data([4, 5, 6]).write(to: file)
        #expect(captured.identity != SFTPLocalIdentity(try captured.information()))
        let service = RecursiveFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.uploadRecursively([file], directory: SFTPPath("/" + String(repeating: "x", count: 200)),
                                            session: session(), limits: .init(pathBytes: file.path.utf8.count + 1))
        try await finished(queue, id)
        #expect(queue.batches.first?.scanState == .failed)
        #expect(queue.jobs(in: id).isEmpty)
        queue.clearFinished()
        #expect(queue.batches.isEmpty)
    }

    @Test func cancellingScanClosesItsChannelAndRemovesSessionActivity() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = RecursiveFileService(), registry = SFTPActivityRegistry()
        await service.configure(directories: ["/tree"], delay: 500_000_000)
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in service })
        let ssh = session()
        let id = try queue.downloadRecursively([.init(filename: Data("tree".utf8), attributes: .init(permissions: 0o040755))],
                                              directory: SFTPPath("/"), folder: root, session: ssh)
        #expect(registry.hasActivity(surfaceID: ssh.surfaceID!))
        queue.clearFinished()
        #expect(queue.batches.contains { $0.id == id })
        queue.cancelBatch(id)
        try await finished(queue, id)
        #expect(queue.batches.first?.scanState == .cancelled)
        #expect(!registry.hasActivities)
        #expect(await service.closed >= 1)
    }
}

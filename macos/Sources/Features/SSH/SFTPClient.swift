#if os(macOS)
import Darwin
import Foundation

enum SFTPOverwritePolicy: Sendable {
    case failIfExists
    case replace
}

struct SFTPTransferProgress: Sendable {
    enum Phase: Sendable { case transferring, verifying, committing, completed }
    struct Verification: Sendable {
        enum Stage: String, Sendable {
            case source = "Checking source file"
            case target = "Checking existing target"
            case partial = "Checking retained data"
            case result = "Checking transferred file"
            case cleanup = "Checking partial file before cleanup"
            case planLocal = "Checking local synchronization snapshot"
            case planRemote = "Checking remote synchronization snapshot"
        }
        let stage: Stage
        let bytesRead: UInt64
        let totalBytes: UInt64
    }
    let bytesTransferred: UInt64
    let totalBytes: UInt64?
    let phase: Phase
    let verification: Verification?
    init(bytesTransferred: UInt64, totalBytes: UInt64?, phase: Phase, verification: Verification? = nil) {
        self.bytesTransferred = bytesTransferred; self.totalBytes = totalBytes
        self.phase = phase; self.verification = verification
    }
}

/// Stateless operations share a bounded request dispatcher. Use a separate client
/// for each independently cancellable transfer; cancellation never stops the SSH master.
final class SFTPClient: Sendable {
    let connection: SFTPConnection

    init(connection: SFTPConnection) { self.connection = connection }

    static func connect(session: SSHSession, timeout: TimeInterval = 10) async throws -> SFTPClient {
        try await Self(connection: SFTPConnection.connect(session: session, timeout: timeout))
    }

    func close() async { await connection.close() }

    func realPath(_ path: SFTPPath) async throws -> SFTPPath {
        var payload = SFTPWriter()
        payload.string(path.bytes)
        let response = try await connection.request(type: SFTPProtocol.realpath, payload: payload.data)
        let entries = try response.entries()
        guard entries.count == 1 else { throw SFTPError.unexpectedResponse }
        return try SFTPPath(bytes: entries[0].filename)
    }

    func attributes(_ path: SFTPPath, followSymbolicLinks: Bool = false) async throws -> SFTPAttributes {
        var payload = SFTPWriter()
        payload.string(path.bytes)
        let response = try await connection.request(type: followSymbolicLinks ? SFTPProtocol.stat : SFTPProtocol.lstat,
                                                    payload: payload.data)
        if response.type == SFTPProtocol.status { try response.checkedStatus(); throw SFTPError.unexpectedResponse }
        guard response.type == SFTPProtocol.attributes else { throw SFTPError.unexpectedResponse }
        var reader = SFTPReader(response.payload)
        let result = try reader.attributes()
        try reader.finish()
        return result
    }

    func openDirectory(_ path: SFTPPath) async throws -> SFTPDirectory {
        var payload = SFTPWriter()
        payload.string(path.bytes)
        let reply = try await connection.request(type: SFTPProtocol.opendir, payload: payload.data)
        return try SFTPDirectory(connection: connection, handle: extractHandle(reply))
    }

    func listDirectory(_ path: SFTPPath, limit: Int = 10000) async throws -> [SFTPEntry] {
        guard limit >= 0, limit <= 100000 else { throw SFTPError.directoryLimitExceeded }
        let cursor = try await openDirectory(path)
        do {
            var entries: [SFTPEntry] = []
            var nameBytes = 0
            while let page = try await cursor.nextPage() {
                guard page.count <= limit - entries.count else { throw SFTPError.directoryLimitExceeded }
                for entry in page {
                    guard entry.filename.count <= 8 * 1024 * 1024 - nameBytes else { throw SFTPError.directoryLimitExceeded }
                    nameBytes += entry.filename.count
                }
                entries.append(contentsOf: page)
            }
            return entries
        } catch {
            await cursor.close()
            throw error
        }
    }

    /// A bounded range read is useful for previews and preserves 64-bit offsets.
    func read(_ path: SFTPPath, offset: UInt64 = 0, length: Int = SFTPProtocol.chunkSize) async throws -> Data? {
        guard length > 0, length <= SFTPProtocol.chunkSize else { throw SFTPError.malformedPacket }
        let handle = try await openFile(path, flags: 0x1)
        var handleOpen = true
        do {
            let data = try await readFile(handle, offset: offset, length: length)
            handleOpen = false
            try await closeHandle(handle)
            return data
        } catch {
            await Task.detached { [handleOpen] in if handleOpen { try? await self.closeHandle(handle) } }.value
            throw error
        }
    }

    func createDirectory(_ path: SFTPPath, permissions: UInt32 = 0o755) async throws {
        var payload = SFTPWriter()
        payload.string(path.bytes)
        payload.attributes(SFTPAttributes(permissions: permissions & 0o7777))
        try await statusRequest(type: SFTPProtocol.mkdir, payload: payload)
    }

    /// Read-only, one handle, bounded memory; compare both the handle and the named file.
    func readPreview(_ path: SFTPPath) async throws -> Data {
        let before = try await attributes(path)
        try Self.checkPreviewAttributes(before)
        let handle = try await openFile(path, flags: 0x1)
        var handleOpen = true
        do {
            guard Self.samePreviewAttributes(before, try await fileAttributes(handle)) else { throw SFTPError.fileChanged }
            var data = Data()
            while let chunk = try await readFile(handle, offset: UInt64(data.count)), !chunk.isEmpty {
                try Task.checkCancellation()
                guard chunk.count <= SFTPTextDocument.maximumBytes - data.count else { throw SFTPTextPreviewError.tooLarge }
                data.append(chunk)
            }
            guard Self.samePreviewAttributes(before, try await fileAttributes(handle)),
                  Self.samePreviewAttributes(before, try await attributes(path)), UInt64(data.count) == before.size else { throw SFTPError.fileChanged }
            try await closeHandle(handle)
            handleOpen = false
            return data
        } catch {
            await Task.detached { [handleOpen] in if handleOpen { try? await self.closeHandle(handle) } }.value
            throw error
        }
    }

    func removeFile(_ path: SFTPPath) async throws { try await pathRequest(type: SFTPProtocol.remove, path: path) }
    func removeEmptyDirectory(_ path: SFTPPath) async throws { try await pathRequest(type: SFTPProtocol.rmdir, path: path) }

    func rename(_ source: SFTPPath, to destination: SFTPPath, overwrite: SFTPOverwritePolicy = .failIfExists) async throws {
        var payload = SFTPWriter()
        let type: UInt8
        if overwrite == .replace {
            guard await connection.supports("posix-rename@openssh.com") else { throw SFTPError.atomicReplaceUnavailable }
            payload.string("posix-rename@openssh.com")
            type = SFTPProtocol.extended
        } else { type = SFTPProtocol.rename }
        payload.string(source.bytes)
        payload.string(destination.bytes)
        do {
            try await statusRequest(type: type, payload: payload)
        } catch let error as SFTPError {
            // Losing the acknowledgement does not prove that the server rolled back.
            if [.timeout, .cancelled, .connectionClosed, .malformedPacket, .unexpectedResponse].contains(error) {
                throw SFTPError.commitUncertain(destination)
            }
            throw error
        }
    }

    func upload(local: URL, to destination: SFTPPath, overwrite: SFTPOverwritePolicy = .failIfExists,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void = { _ in }) async throws {
        let source = try FileHandle(forReadingFrom: local)
        defer { try? source.close() }
        try await upload(source: source, to: destination, overwrite: overwrite, progress: progress)
    }

    func upload(local: SFTPLocalPath, to destination: SFTPPath, overwrite: SFTPOverwritePolicy,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        let fd: Int32
        if let name = local.components.last {
            let parent = try local.parent()
            fd = openat(parent.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        } else { fd = Darwin.open(local.root.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard fd >= 0 else { throw SFTPLocalPath.failure() }
        let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? source.close() }
        try await upload(source: source, to: destination, overwrite: overwrite, expectedIdentity: local.identity, preservesTimes: local.preservesModificationTime, synchronization: local.synchronization, progress: progress)
    }

    private func upload(source: FileHandle, to destination: SFTPPath, overwrite: SFTPOverwritePolicy,
                        expectedIdentity: SFTPLocalIdentity? = nil, preservesTimes: Bool = false, synchronization: SFTPSyncGuard? = nil, progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try Task.checkCancellation()
        if overwrite == .replace {
            guard await connection.supports("posix-rename@openssh.com") else { throw SFTPError.atomicReplaceUnavailable }
        }
        var info = stat()
        guard fstat(source.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            throw SFTPError.localIO(L10n.tr("Select a regular file to upload."))
        }
        if let expectedIdentity, expectedIdentity != SFTPLocalIdentity(info) { throw SFTPError.fileChanged }
        let total = UInt64(info.st_size)
        let temporary = try destination.temporarySibling()
        // EXCL ensures that another client cannot pre-create our temporary file.
        let handle = try await openFile(temporary, flags: 0x2 | 0x8 | 0x20)
        var offset: UInt64 = 0
        var handleOpen = true
        do {
            progress(SFTPTransferProgress(bytesTransferred: 0, totalBytes: total, phase: .transferring))
            while let data = try source.read(upToCount: SFTPProtocol.chunkSize), !data.isEmpty {
                try Task.checkCancellation()
                guard UInt64(data.count) <= total - min(total, offset) else { throw SFTPError.fileChanged }
                var payload = SFTPWriter()
                payload.string(handle)
                payload.uint64(offset)
                payload.string(data)
                try await statusRequest(type: SFTPProtocol.write, payload: payload)
                offset += UInt64(data.count)
                progress(SFTPTransferProgress(bytesTransferred: offset, totalBytes: total, phase: .transferring))
            }
            var after = stat()
            guard offset == total, fstat(source.fileDescriptor, &after) == 0,
                  after.st_size == info.st_size,
                  after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                  after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw SFTPError.fileChanged }
            try Task.checkCancellation()
            if preservesTimes {
                var metadata = SFTPWriter()
                metadata.string(handle)
                metadata.attributes(SFTPAttributes(times: SFTPTimes(access: UInt32(clamping: info.st_atimespec.tv_sec),
                                                                   modification: UInt32(clamping: info.st_mtimespec.tv_sec))))
                try await statusRequest(type: 10, payload: metadata) // SSH_FXP_FSETSTAT, on the unpublished temporary file.
            }
            if await connection.supports("fsync@openssh.com") {
                var payload = SFTPWriter()
                payload.string("fsync@openssh.com")
                payload.string(handle)
                try await statusRequest(type: SFTPProtocol.extended, payload: payload)
            }
            handleOpen = false
            try await closeHandle(handle)
            progress(SFTPTransferProgress(bytesTransferred: offset, totalBytes: total, phase: .committing))
            try Task.checkCancellation()
            if let synchronization { try await synchronization.validate(client: self) }
            try await rename(temporary, to: destination, overwrite: overwrite)
            progress(SFTPTransferProgress(bytesTransferred: offset, totalBytes: total, phase: .completed))
        } catch {
            // Cleanup is deliberately not in the cancelled task. A lost channel
            // can leave the unique .part file, but never publishes partial target data.
            await Task.detached { [handleOpen] in
                if handleOpen { try? await self.closeHandle(handle) }
                try? await self.removeFile(temporary)
            }.value
            throw error
        }
    }

    func download(_ source: SFTPPath, to destination: URL, overwrite: SFTPOverwritePolicy = .failIfExists,
                  progress: @escaping @Sendable (SFTPTransferProgress) -> Void = { _ in }) async throws {
        try await download(source, destination: destination, anchored: nil, overwrite: overwrite, progress: progress)
    }

    func download(_ source: SFTPPath, to destination: SFTPLocalPath, overwrite: SFTPOverwritePolicy,
                  progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try await download(source, destination: destination.url, anchored: destination, overwrite: overwrite, progress: progress)
    }

    private func download(_ source: SFTPPath, destination: URL, anchored: SFTPLocalPath?, overwrite: SFTPOverwritePolicy,
                          progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try Task.checkCancellation()
        let sourceAttributes = try await attributes(source, followSymbolicLinks: true)
        if sourceAttributes.permissions != nil && !sourceAttributes.isRegularFile {
            throw SFTPError.localIO(L10n.tr("Select a regular file to download."))
        }
        let parent = try anchored?.parent()
        let temporaryName = ".ion-download-\(UUID().uuidString).part"
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(temporaryName)
        let fd = parent.map { openat($0.fd, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600) }
            ?? Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let local = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
            try? local.close()
            if let parent { _ = unlinkat(parent.fd, temporaryName, 0) } else { try? FileManager.default.removeItem(at: temporary) }
        }
        let handle = try await openFile(source, flags: 0x1)
        var offset: UInt64 = 0
        var handleOpen = true
        do {
            let attributes = try await fileAttributes(handle)
            if attributes.permissions != nil && !attributes.isRegularFile {
                throw SFTPError.localIO(L10n.tr("Select a regular file to download."))
            }
            progress(SFTPTransferProgress(bytesTransferred: 0, totalBytes: attributes.size, phase: .transferring))
            while true {
                try Task.checkCancellation()
                let data = try await readFile(handle, offset: offset)
                guard let data else { break }
                guard !data.isEmpty, data.count <= SFTPProtocol.chunkSize,
                      offset <= UInt64.max - UInt64(data.count) else { throw SFTPError.malformedPacket }
                if let expected = attributes.size, UInt64(data.count) > expected - min(expected, offset) {
                    throw SFTPError.fileChanged
                }
                try local.write(contentsOf: data)
                offset += UInt64(data.count)
                progress(SFTPTransferProgress(bytesTransferred: offset, totalBytes: attributes.size, phase: .transferring))
            }
            let finalAttributes = try await fileAttributes(handle)
            guard finalAttributes.size == attributes.size, finalAttributes.times?.modification == attributes.times?.modification,
                  attributes.size.map({ $0 == offset }) ?? true else { throw SFTPError.fileChanged }
            handleOpen = false
            try await closeHandle(handle)
            if anchored?.preservesModificationTime == true, let times = attributes.times {
                var values = [timeval(tv_sec: Int(times.access), tv_usec: 0), timeval(tv_sec: Int(times.modification), tv_usec: 0)]
                guard futimes(local.fileDescriptor, &values) == 0 else { throw SFTPLocalPath.failure() }
            }
            try local.synchronize()
            try local.close()
            progress(SFTPTransferProgress(bytesTransferred: offset, totalBytes: attributes.size, phase: .committing))
            try Task.checkCancellation()
            if let synchronization = anchored?.synchronization { try await synchronization.validate(client: self) }
            let result: Int32
            if let parent, let name = anchored?.components.last {
                result = overwrite == .replace ? renameat(parent.fd, temporaryName, parent.fd, name)
                    : linkat(parent.fd, temporaryName, parent.fd, name, 0)
            } else {
                result = overwrite == .replace ? Darwin.rename(temporary.path, destination.path) : Darwin.link(temporary.path, destination.path)
            }
            guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            progress(SFTPTransferProgress(bytesTransferred: offset, totalBytes: attributes.size, phase: .completed))
        } catch {
            await Task.detached { [handleOpen] in if handleOpen { try? await self.closeHandle(handle) } }.value
            throw error
        }
    }

    private func pathRequest(type: UInt8, path: SFTPPath) async throws {
        var payload = SFTPWriter()
        payload.string(path.bytes)
        try await statusRequest(type: type, payload: payload)
    }

    func statusRequest(type: UInt8, payload: SFTPWriter) async throws {
        try await connection.request(type: type, payload: payload.data).checkedStatus()
    }

    func openFile(_ path: SFTPPath, flags: UInt32) async throws -> Data {
        var payload = SFTPWriter()
        payload.string(path.bytes)
        payload.uint32(flags)
        payload.attributes(SFTPAttributes(permissions: 0o600))
        return try await extractHandle(connection.request(type: SFTPProtocol.open, payload: payload.data))
    }

    private func extractHandle(_ packet: SFTPPacket) throws -> Data {
        if packet.type == SFTPProtocol.status { try packet.checkedStatus(); throw SFTPError.unexpectedResponse }
        guard packet.type == SFTPProtocol.handle else { throw SFTPError.unexpectedResponse }
        var reader = SFTPReader(packet.payload)
        let handle = try reader.string()
        guard handle.count <= 256 else { throw SFTPError.malformedPacket }
        try reader.finish()
        return handle
    }

    func fileAttributes(_ handle: Data) async throws -> SFTPAttributes {
        var payload = SFTPWriter()
        payload.string(handle)
        let response = try await connection.request(type: SFTPProtocol.fstat, payload: payload.data)
        if response.type == SFTPProtocol.status { try response.checkedStatus(); throw SFTPError.unexpectedResponse }
        guard response.type == SFTPProtocol.attributes else { throw SFTPError.unexpectedResponse }
        var reader = SFTPReader(response.payload)
        let value = try reader.attributes()
        try reader.finish()
        return value
    }

    func closeHandle(_ handle: Data) async throws {
        var payload = SFTPWriter()
        payload.string(handle)
        try await statusRequest(type: SFTPProtocol.close, payload: payload)
    }

    func readFile(_ handle: Data, offset: UInt64, length: Int = SFTPProtocol.chunkSize) async throws -> Data? {
        var payload = SFTPWriter()
        payload.string(handle)
        payload.uint64(offset)
        payload.uint32(UInt32(length))
        let response = try await connection.request(type: SFTPProtocol.read, payload: payload.data)
        if response.type == SFTPProtocol.status {
            do { try response.checkedStatus() } catch let error as SFTPError where error.isEndOfFile { return nil }
            throw SFTPError.unexpectedResponse
        }
        guard response.type == SFTPProtocol.data else { throw SFTPError.unexpectedResponse }
        var reader = SFTPReader(response.payload)
        let data = try reader.string()
        try reader.finish()
        return data
    }
}

actor SFTPDirectory {
    private let connection: SFTPConnection
    private let handle: Data
    private var closed = false
    private var reading = false

    init(connection: SFTPConnection, handle: Data) { self.connection = connection; self.handle = handle }

    func nextPage() async throws -> [SFTPEntry]? {
        guard !closed else { return nil }
        guard !reading else { throw SFTPError.cursorBusy }
        reading = true
        defer { reading = false }
        var payload = SFTPWriter()
        payload.string(handle)
        let response = try await connection.request(type: SFTPProtocol.readdir, payload: payload.data)
        do {
            let entries = try response.entries()
            guard !entries.isEmpty else { throw SFTPError.malformedPacket }
            return entries.filter { $0.filename != Data(".".utf8) && $0.filename != Data("..".utf8) }
        } catch let error as SFTPError where error.isEndOfFile {
            await close()
            return nil
        }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        var payload = SFTPWriter()
        payload.string(handle)
        _ = try? await connection.request(type: SFTPProtocol.close, payload: payload.data).checkedStatus()
    }

    deinit {
        if !closed {
            let connection = self.connection
            var payload = SFTPWriter()
            payload.string(handle)
            let data = payload.data
            Task { _ = try? await connection.request(type: SFTPProtocol.close, payload: data) }
        }
    }
}
#endif

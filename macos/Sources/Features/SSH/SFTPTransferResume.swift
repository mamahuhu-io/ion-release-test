#if os(macOS)
import CryptoKit
import Darwin
import Foundation

enum SFTPResumeError: Error, LocalizedError, Sendable {
    case paused
    case invalid(String)
    case unsupported
    var errorDescription: String? {
        switch self {
        case .unsupported: L10n.tr("This server does not provide enough file metadata for safe resume. Transfer from the beginning without pause.")
        case .paused: L10n.tr("Paused. The partial file is retained.")
        case .invalid(let reason): reason + L10n.tr(" Resume was refused; cancel or restart from the beginning.")
        }
    }
}

struct SFTPResumeRequest: Sendable {
    let upload: Bool
    let local: SFTPLocalPath
    let remote: SFTPPath
    let overwrite: SFTPOverwritePolicy
    var source: SFTPResumeLocation { upload ? .local(local) : .remote(remote) }
    var target: SFTPResumeLocation { upload ? .remote(remote) : .local(local) }
    init?(job: SFTPTransferJob) throws {
        let url: URL
        switch job.operation {
        case .upload(let value, _): upload = true; url = value
        case .download(_, let value): upload = false; url = value
        default: return nil
        }
        local = try job.recursive?.local ?? SFTPLocalPath(root: url.deletingLastPathComponent(), components: [url.lastPathComponent])
        remote = job.operation.remotePath; overwrite = job.overwrite
    }
}

enum SFTPResumeLocation: Sendable {
    case local(SFTPLocalPath), remote(SFTPPath)
    var displayName: String {
        switch self {
        case .local(let path): path.url.path
        case .remote(let path): path.displayName
        }
    }
}

struct SFTPResumeIdentity: Sendable, Equatable {
    let attributes: SFTPAttributes
    let local: SFTPLocalIdentity?
    let changeSeconds: Int?
    let changeNanoseconds: Int?
    func sameObject(_ other: Self) -> Bool {
        guard let local, let rhs = other.local else { return self.local == nil && other.local == nil }
        return local.device == rhs.device && local.inode == rhs.inode
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.attributes.size == rhs.attributes.size && lhs.attributes.permissions == rhs.attributes.permissions &&
        lhs.attributes.owner == rhs.attributes.owner && lhs.attributes.times?.modification == rhs.attributes.times?.modification &&
        lhs.local == rhs.local && lhs.changeSeconds == rhs.changeSeconds && lhs.changeNanoseconds == rhs.changeNanoseconds
    }
}

struct SFTPResumeFingerprint: Sendable, Equatable {
    let identity: SFTPResumeIdentity
    let digest: Data
}

struct SFTPResumeRecord: Sendable {
    let request: SFTPResumeRequest
    let temporary: SFTPResumeLocation
    let source: SFTPResumeFingerprint
    let target: SFTPResumeFingerprint?
    let temporaryIdentity: SFTPResumeIdentity
    let targetParent: SFTPResumeLocation
    let parentIdentity: SFTPResumeIdentity
    let canonicalParent: SFTPPath?
    var offset: UInt64 = 0
    var prefixDigest = Data(SHA256.hash(data: Data()))
}

/// Only immutable checkpoints cross tasks; the lock makes pause versus final commit one atomic decision.
final class SFTPTransferControl: @unchecked Sendable {
    private let lock = NSLock()
    private var wantsPause = false
    private var committing = false
    private var checkpoint: SFTPResumeRecord?
    private var candidate: SFTPResumeLocation?
    var createdTemporary: SFTPResumeLocation? { lock.lock(); defer { lock.unlock() }; return candidate }
    func creating(_ location: SFTPResumeLocation) { lock.lock(); defer { lock.unlock() }; candidate = location }
    var record: SFTPResumeRecord? { lock.lock(); defer { lock.unlock() }; return checkpoint }
    var isCommitting: Bool { lock.lock(); defer { lock.unlock() }; return committing }
    func store(_ record: SFTPResumeRecord?) { lock.lock(); defer { lock.unlock() }; checkpoint = record }
    func requestPause() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !committing else { return false }; wantsPause = true; return true
    }
    func check() throws {
        try Task.checkCancellation()
        lock.lock(); defer { lock.unlock() }
        if wantsPause && !committing { throw SFTPResumeError.paused }
    }
    func beginCommit() throws {
        try check()
        lock.lock(); defer { lock.unlock() }
        if wantsPause { throw SFTPResumeError.paused }
        committing = true
    }
    func reset() { lock.lock(); defer { lock.unlock() }; if !committing { wantsPause = false } }
}

/// A handle is confined to one transfer invocation; paused records contain paths and hashes, never handles.
private final class SFTPResumeFile {
    let location: SFTPResumeLocation
    let local: FileHandle?
    let remote: Data?
    let client: SFTPClient
    init(location: SFTPResumeLocation, local: FileHandle? = nil, remote: Data? = nil, client: SFTPClient) {
        self.location = location; self.local = local; self.remote = remote; self.client = client
    }
    func identity() async throws -> SFTPResumeIdentity {
        if let local {
            var info = stat()
            guard fstat(local.fileDescriptor, &info) == 0 else { throw SFTPLocalPath.failure() }
            return Self.identity(info)
        }
        return try await .init(attributes: client.fileAttributes(remote!), local: nil, changeSeconds: nil, changeNanoseconds: nil)
    }
    static func identity(_ info: stat) -> SFTPResumeIdentity {
        .init(attributes: .init(size: UInt64(max(0, info.st_size)), owner: .init(uid: info.st_uid, gid: info.st_gid),
              permissions: UInt32(info.st_mode), times: .init(access: UInt32(clamping: info.st_atimespec.tv_sec), modification: UInt32(clamping: info.st_mtimespec.tv_sec))),
              local: SFTPLocalIdentity(info), changeSeconds: info.st_ctimespec.tv_sec, changeNanoseconds: info.st_ctimespec.tv_nsec)
    }
    func read(_ offset: UInt64, length: Int) async throws -> Data? {
        if let local { return try autoreleasepool { try local.seek(toOffset: offset); return try local.read(upToCount: length) } }
        return try await client.readFile(remote!, offset: offset, length: length)
    }
    func write(_ data: Data, offset: UInt64) async throws {
        if let local { try autoreleasepool { try local.seek(toOffset: offset); try local.write(contentsOf: data) }; return }
        var payload = SFTPWriter(); payload.string(remote!); payload.uint64(offset); payload.string(data)
        try await client.statusRequest(type: SFTPProtocol.write, payload: payload)
    }
    func finish() async throws {
        if let local { try local.close() } else if let remote { try await client.closeHandle(remote) }
    }
    func close() async { try? await finish() }
}

extension SFTPClient {
    var supportsResumableTransfers: Bool { true }

    private func resumeIdentity(_ location: SFTPResumeLocation) async throws -> SFTPResumeIdentity {
        switch location {
        case .local(let path): return SFTPResumeFile.identity(try path.information())
        case .remote(let path): return try await .init(attributes: attributes(path, followSymbolicLinks: false), local: nil, changeSeconds: nil, changeNanoseconds: nil)
        }
    }
    private func resumeOpen(_ location: SFTPResumeLocation, writable: Bool = false, create: Bool = false) async throws -> SFTPResumeFile {
        let file: SFTPResumeFile
        switch location {
        case .local(let path):
            let flags = (writable ? O_RDWR : O_RDONLY) | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (create ? O_CREAT | O_EXCL : 0)
            let fd: Int32
            if let name = path.components.last { let parent = try path.parent(); fd = openat(parent.fd, name, flags, 0o600) } else { fd = Darwin.open(path.root.path, flags, 0o600) }
            guard fd >= 0 else { throw SFTPLocalPath.failure() }
            file = .init(location: location, local: FileHandle(fileDescriptor: fd, closeOnDealloc: true), client: self)
        case .remote(let path):
            if !create {
                let attributes = try await attributes(path, followSymbolicLinks: false)
                guard attributes.permissions != nil, attributes.size != nil else { throw SFTPResumeError.unsupported }
                guard attributes.isRegularFile else { throw SFTPResumeError.invalid(L10n.tr("The remote path is no longer a regular file.")) }
            }
            file = try await .init(location: location, remote: openFile(path, flags: (writable ? 3 : 1) | (create ? 0x28 : 0)), client: self)
        }
        do {
            let info = try await file.identity()
            guard info.attributes.permissions != nil, info.attributes.size != nil else { throw SFTPResumeError.unsupported }
            guard info.attributes.isRegularFile,
                  info == (try await resumeIdentity(location)) else { throw SFTPResumeError.invalid(L10n.tr("The file changed while opening it.")) }
            return file
        } catch { await file.close(); throw error }
    }
    private func resumeHash(_ file: SFTPResumeFile, count: UInt64, prefixCount: UInt64 = 0,
                            startOffset: UInt64 = 0, initialHash: SHA256 = SHA256(),
                            control: SFTPTransferControl? = nil,
                            progress: @escaping @Sendable (UInt64) -> Void = { _ in }) async throws -> SFTPVerificationReader.Hashes {
        let before = try await file.identity()
        guard before.attributes.isRegularFile, let size = before.attributes.size,
              startOffset <= size, count <= size - startOffset else { throw SFTPResumeError.invalid(L10n.tr("The partial file was truncated.")) }
        let read: @Sendable (UInt64, Int) async throws -> Data?
        if let handle = file.remote {
            read = { [client = file.client] offset, length in try await client.readFile(handle, offset: startOffset + offset, length: length) }
        } else {
            // Local FileHandle seek/read stays serial and confined to this invocation.
            let local = file.local!
            read = { offset, length in try autoreleasepool { try local.seek(toOffset: startOffset + offset); return try local.read(upToCount: length) } }
        }
        let hashes = try await SFTPVerificationReader.hash(count: count, prefixCount: prefixCount,
            window: file.remote == nil ? 1 : SFTPVerificationReader.remoteWindow, initialHash: initialHash,
            check: { try control?.check() }, read: read, progress: progress)
        guard before == (try await file.identity()), before == (try await resumeIdentity(file.location)) else { throw SFTPResumeError.invalid(L10n.tr("The file changed during verification.")) }
        return hashes
    }
    private func resumeFingerprint(_ location: SFTPResumeLocation, control: SFTPTransferControl? = nil,
                                   progress: @escaping @Sendable (UInt64, UInt64) -> Void = { _, _ in }) async throws -> SFTPResumeFingerprint? {
        do { _ = try await resumeIdentity(location) } catch let error as POSIXError where error.code == .ENOENT { return nil } catch SFTPError.server(let code, _) where code == 2 { return nil }
        let file = try await resumeOpen(location)
        do {
            let identity = try await file.identity(), count = identity.attributes.size!
            let hashes = try await resumeHash(file, count: count, control: control, progress: { progress($0, count) })
            await file.close()
            return .init(identity: identity, digest: Data(hashes.full.finalize()))
        } catch { await file.close(); throw error }
    }
    func verificationDigest(_ path: SFTPPath, progress: @escaping @Sendable (UInt64, UInt64) -> Void) async throws -> Data {
        let file = try await resumeOpen(.remote(path))
        do {
            let size = try await file.identity().attributes.size!
            let hashes = try await resumeHash(file, count: size, progress: { progress($0, size) })
            await file.close()
            return Data(hashes.full.finalize())
        } catch { await file.close(); throw error }
    }

    private func resumeCheckParent(_ record: SFTPResumeRecord) async throws {
        let current = try await resumeIdentity(record.targetParent)
        guard current.attributes.isDirectory, record.parentIdentity.sameObject(current) else { throw SFTPResumeError.invalid(L10n.tr("The destination directory was replaced.")) }
        if case .remote(let parent) = record.targetParent {
            guard try await realPath(parent) == record.canonicalParent else { throw SFTPResumeError.invalid(L10n.tr("The destination directory now resolves elsewhere.")) }
        }
    }

    func transferResumable(_ request: SFTPResumeRequest, control: SFTPTransferControl,
                           progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        guard !control.isCommitting else { throw SFTPResumeError.invalid(L10n.tr("A final commit has already started. Verify the destination first.")) }
        try control.check()
        let source = try await resumeOpen(request.source)
        var temporary: SFTPResumeFile?
        do {
            let sourceIdentity = try await source.identity()
            if let expected = request.local.identity, request.upload, sourceIdentity.local != expected { throw SFTPError.fileChanged }
            let total = sourceIdentity.attributes.size!
            let savedOffset = control.record?.offset ?? 0
            let report: @Sendable (SFTPTransferProgress.Verification.Stage, UInt64, UInt64) -> Void = { stage, bytes, count in
                progress(.init(bytesTransferred: savedOffset, totalBytes: total, phase: .verifying,
                    verification: .init(stage: stage, bytesRead: bytes, totalBytes: count)))
            }
            let sourceHashes = try await resumeHash(source, count: total, prefixCount: savedOffset,
                control: control, progress: { report(.source, $0, total) })
            let sourceFingerprint = SFTPResumeFingerprint(identity: sourceIdentity, digest: Data(sourceHashes.full.finalize()))
            var record: SFTPResumeRecord
            if let saved = control.record {
                guard saved.request.upload == request.upload, saved.request.remote == request.remote,
                      saved.request.local.url == request.local.url else { throw SFTPResumeError.invalid(L10n.tr("This partial file belongs to a different transfer.")) }
                guard saved.source == sourceFingerprint else { throw SFTPResumeError.invalid(L10n.tr("The source file changed.")) }
                try await resumeCheckParent(saved)
                guard try await resumeFingerprint(request.target, control: control, progress: { report(.target, $0, $1) }) == saved.target else { throw SFTPResumeError.invalid("The destination file changed while paused.") }
                record = saved
                temporary = try await resumeOpen(saved.temporary, writable: true)
                let identity = try await temporary!.identity()
                guard saved.temporaryIdentity.sameObject(identity), saved.temporaryIdentity.attributes.permissions == identity.attributes.permissions,
                      saved.temporaryIdentity.attributes.owner == identity.attributes.owner, let size = identity.attributes.size,
                      size >= saved.offset, size <= total else { throw SFTPResumeError.invalid(L10n.tr("The partial file was replaced or has an unexpected size.")) }
                record.offset = size
            } else {
                if request.upload && request.overwrite == .replace {
                    guard await connection.supports("posix-rename@openssh.com") else { throw SFTPError.atomicReplaceUnavailable }
                }
                let target = try await resumeFingerprint(request.target, control: control, progress: { report(.target, $0, $1) })
                guard target == nil || request.overwrite == .replace else { throw SFTPError.localIO(L10n.tr("The destination exists. Confirm replacement first.")) }
                let location: SFTPResumeLocation, parent: SFTPResumeLocation
                if request.upload {
                    location = try .remote(request.remote.temporarySibling())
                    guard let path = request.remote.parentDirectory else { throw SFTPError.invalidPath }; parent = .remote(path)
                } else {
                    guard !request.local.components.isEmpty else { throw SFTPError.invalidPath }
                    let name = ".ion-download-\(UUID().uuidString).part"
                    location = try .local(SFTPLocalPath(root: request.local.root, components: Array(request.local.components.dropLast()) + [name]))
                    parent = try .local(SFTPLocalPath(root: request.local.root, components: Array(request.local.components.dropLast())))
                }
                let parentIdentity = try await resumeIdentity(parent)
                guard parentIdentity.attributes.permissions != nil else { throw SFTPResumeError.unsupported }
                guard parentIdentity.attributes.isDirectory else { throw SFTPResumeError.invalid(L10n.tr("The target parent is not a directory.")) }
                let canonical: SFTPPath?
                if case .remote(let path) = parent { canonical = try await realPath(path) } else { canonical = nil }
                control.creating(location)
                temporary = try await resumeOpen(location, writable: true, create: true)
                record = try await .init(request: request, temporary: location, source: sourceFingerprint, target: target,
                    temporaryIdentity: temporary!.identity(), targetParent: parent, parentIdentity: parentIdentity, canonicalParent: canonical)
                control.store(record)
            }
            let partial = temporary!
            var prefix = sourceHashes.prefix
            let retainedOffset = record.offset
            if record.offset > savedOffset {
                // An acknowledged checkpoint can lag an in-flight write; read only that tail.
                let tail = try await resumeHash(source, count: record.offset - savedOffset, startOffset: savedOffset,
                    initialHash: prefix, control: control, progress: { report(.source, savedOffset + $0, retainedOffset) })
                prefix = tail.full
            }
            let retained = record.offset
            let actual = try await resumeHash(partial, count: retained, control: control, progress: { report(.partial, $0, retained) })
            guard Data(actual.full.finalize()) == Data(prefix.finalize()) else { throw SFTPResumeError.invalid(L10n.tr("The partial file contents do not match the source.")) }
            record.prefixDigest = Data(prefix.finalize()); control.store(record)
            progress(.init(bytesTransferred: record.offset, totalBytes: total, phase: .transferring))
            while record.offset < total {
                try control.check()
                guard let data = try await source.read(record.offset, length: Int(min(UInt64(SFTPProtocol.chunkSize), total - record.offset))),
                      !data.isEmpty, UInt64(data.count) <= total - record.offset else { throw SFTPError.fileChanged }
                try await partial.write(data, offset: record.offset)
                prefix.update(data: data); record.offset += UInt64(data.count)
                record.prefixDigest = Data(prefix.finalize()); control.store(record)
                progress(.init(bytesTransferred: record.offset, totalBytes: total, phase: .transferring))
            }
            let finalHash = try await resumeHash(partial, count: total, control: control, progress: { bytes in
                progress(.init(bytesTransferred: total, totalBytes: total, phase: .verifying,
                    verification: .init(stage: .result, bytesRead: bytes, totalBytes: total)))
            })
            guard Data(finalHash.full.finalize()) == sourceFingerprint.digest, sourceIdentity == (try await source.identity()),
                  sourceIdentity == (try await resumeIdentity(request.source)) else { throw SFTPResumeError.invalid(L10n.tr("The source or transferred file changed.")) }
            try await resumeCheckParent(record)
            guard try await resumeFingerprint(request.target, control: control, progress: { bytes, count in
                progress(.init(bytesTransferred: total, totalBytes: total, phase: .verifying,
                    verification: .init(stage: .target, bytesRead: bytes, totalBytes: count)))
            }) == record.target else { throw SFTPResumeError.invalid(L10n.tr("The destination changed before finalization.")) }
            if request.local.preservesModificationTime, let times = sourceIdentity.attributes.times {
                if let local = partial.local {
                    var values = [timeval(tv_sec: Int(times.access), tv_usec: 0), timeval(tv_sec: Int(times.modification), tv_usec: 0)]
                    guard futimes(local.fileDescriptor, &values) == 0 else { throw SFTPLocalPath.failure() }
                } else {
                    var payload = SFTPWriter(); payload.string(partial.remote!); payload.attributes(.init(times: times))
                    try await statusRequest(type: 10, payload: payload)
                }
            }
            try partial.local?.synchronize()
            if let handle = partial.remote, await connection.supports("fsync@openssh.com") {
                var payload = SFTPWriter(); payload.string("fsync@openssh.com"); payload.string(handle)
                try await statusRequest(type: SFTPProtocol.extended, payload: payload)
            }
            try control.beginCommit()
            progress(.init(bytesTransferred: total, totalBytes: total, phase: .committing))
            if let synchronization = request.local.synchronization {
                try await synchronization.validate(client: self, progress: { verification in
                    progress(.init(bytesTransferred: total, totalBytes: total, phase: .verifying, verification: verification))
                })
            }
            try await partial.finish(); temporary = nil
            switch record.temporary {
            case .remote(let path): try await rename(path, to: request.remote, overwrite: request.overwrite)
            case .local(let path):
                let parent = try path.parent(), targetParent = try request.local.parent()
                let name = path.components.last!, targetName = request.local.components.last!
                let result = request.overwrite == .replace ? renameat(parent.fd, name, targetParent.fd, targetName)
                    : linkat(parent.fd, name, targetParent.fd, targetName, 0)
                guard result == 0 else { throw SFTPLocalPath.failure() }
                if request.overwrite == .failIfExists { _ = unlinkat(parent.fd, name, 0) }
            }
            control.store(nil)
            progress(.init(bytesTransferred: total, totalBytes: total, phase: .completed))
            await source.close()
        } catch {
            if let temporary { await temporary.close() }
            await source.close()
            throw error
        }
    }

    /// Cleanup never deletes an unverified path, even when the original source has changed.
    func discardResume(_ record: SFTPResumeRecord) async throws {
        try await discardResume(record, progress: { _ in })
    }

    func discardResume(_ record: SFTPResumeRecord, progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try await resumeCheckParent(record)
        do { _ = try await resumeIdentity(record.temporary) } catch let error as POSIXError where error.code == .ENOENT { return } catch SFTPError.server(let code, _) where code == 2 { return }
        let file = try await resumeOpen(record.temporary)
        do {
            let identity = try await file.identity()
            guard identity.attributes.size == record.offset, record.temporaryIdentity.sameObject(identity) else { throw SFTPResumeError.invalid(L10n.tr("The retained partial file cannot be identified safely.")) }
            let digest = try await resumeHash(file, count: record.offset, progress: { bytes in
                progress(.init(bytesTransferred: record.offset, totalBytes: record.source.identity.attributes.size, phase: .verifying,
                    verification: .init(stage: .cleanup, bytesRead: bytes, totalBytes: record.offset)))
            })
            guard Data(digest.full.finalize()) == record.prefixDigest else { throw SFTPResumeError.invalid(L10n.tr("The retained partial file was modified.")) }
            await file.close()
            switch record.temporary {
            case .remote(let path): try await removeFile(path)
            case .local(let path):
                let parent = try path.parent()
                guard unlinkat(parent.fd, path.components.last!, 0) == 0 else { throw SFTPLocalPath.failure() }
            }
        } catch { await file.close(); throw error }
    }
}
#endif

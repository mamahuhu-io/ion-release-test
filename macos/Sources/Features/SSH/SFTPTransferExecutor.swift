#if os(macOS)
import Foundation

/// Facts from one attempt. Only SFTPTransferQueue may apply them to live jobs.
struct SFTPTransferExecutionResult {
    var cleanupFailure: (SFTPResumeRecord, String)?
    var discoveredConflict: SFTPConflictDetails?
    var state: SFTPTransferJob.State = .completed
    var message = L10n.tr("Transfer completed.")
    var resumeBlocked = false
    var needsAttention = false
    var forceFromBeginning: Bool
}

enum SFTPTransferExecutor {
    @MainActor
    static func execute(_ job: SFTPTransferJob, connect: @escaping SFTPTransferQueue.Connect,
                        control: SFTPTransferControl, policy: () -> SFTPTransferBatch.ConflictPolicy,
                        pauseAvailability: (Bool) -> Void,
                        progress report: @escaping @Sendable (SFTPTransferProgress) -> Void) async -> SFTPTransferExecutionResult {
        var cleanupFailure: (SFTPResumeRecord, String)?
        var discoveredConflict: SFTPConflictDetails?
        var state: SFTPTransferJob.State = .completed
        var message = L10n.tr("Transfer completed.")
        var resumeBlocked = false, needsAttention = false, forceFromBeginning = job.forceFromBeginning
        do {
            try Task.checkCancellation()
            let client = try await connect(job.session)
            do {
                try Task.checkCancellation()
                if let synchronization = job.synchronization {
                    try await synchronization.validate(client: client, progress: { verification in
                        report(.init(bytesTransferred: job.progress?.bytesTransferred ?? 0, totalBytes: job.expectedBytes,
                            phase: .verifying, verification: verification))
                    })
                }
                if let context = job.recursive { try await Self.checkRecursive(job, context: context, client: client) }
                let details = try await Self.conflictDetails(job, client: client)
                let conflict = details != nil
                discoveredConflict = details
                try Task.checkCancellation()
                let policy = control.record == nil ? policy() : .ask
                var effectiveJob = job
                if conflict && policy == .skip {
                    state = .skipped
                    message = L10n.tr("Existing destination kept by this batch's policy.")
                } else if conflict && policy == .ask {
                    state = .awaitingOverwrite
                    message = L10n.tr("A target already exists. Confirm its replacement or skip this task.")
                } else {
                    if policy == .replace && job.synchronization == nil { effectiveJob.overwrite = .replace }
                    let resumable = await client.supportsResumableTransfers && job.isFileTransfer && !job.forceFromBeginning
                    pauseAvailability(resumable)
                    if resumable, let request = try SFTPResumeRequest(job: effectiveJob) {
                        do { try await client.transferResumable(request, control: control, progress: report) } catch SFTPResumeError.unsupported where control.record == nil && control.createdTemporary == nil {
                            try control.check()
                            forceFromBeginning = true
                            pauseAvailability(false)
                            try await Self.perform(effectiveJob, client: client, progress: report)
                            message = L10n.tr("Transfer completed. Pause is unavailable on this server.")
                        }
                    } else { try await Self.perform(effectiveJob, client: client, progress: report) }
                }
                await client.close()
            } catch { await client.close(); throw error }
        } catch {
            // A stale synchronization plan needs a new preview, not repeated resume attempts.
            let staleSynchronization: Bool
            if job.synchronization != nil {
                switch error {
                case SFTPResumeError.invalid, SFTPError.fileChanged: staleSynchronization = true
                case SFTPError.localIO(let reason): staleSynchronization = reason.hasPrefix("Synchronization preview is stale.")
                default: staleSynchronization = false
                }
            } else { staleSynchronization = false }
            if case SFTPError.commitUncertain = error {
                state = .uncertain
                message = error.localizedDescription + L10n.tr(" Do not retry automatically.")
                if let record = control.record { message += L10n.tr(" Partial path: ") + record.temporary.displayName }
                control.store(nil)
            } else if case SFTPResumeError.paused = error {
                state = .paused; message = error.localizedDescription
            } else if error is CancellationError || (error as? SFTPError) == .cancelled {
                state = .cancelled
                message = L10n.tr("Cancelled. Completed files were kept.")
                if let record = control.record {
                    if let error = await Self.cleanPartial(record, session: job.session, connect: connect, progress: report) {
                        message = error; cleanupFailure = (record, error)
                    }
                    control.store(nil)
                }
            } else if control.record != nil && !control.isCommitting && !staleSynchronization {
                state = .paused; message = error.localizedDescription; needsAttention = true
                if case SFTPResumeError.invalid = error { resumeBlocked = true }
                if (error as? SFTPError) == .fileChanged { resumeBlocked = true }
            } else {
                state = .failed; message = error.localizedDescription
                if case SFTPResumeError.unsupported = error { forceFromBeginning = true }
                if control.record == nil, let path = control.createdTemporary { message += L10n.tr(" A partial file may remain at ") + path.displayName }
                if let record = control.record {
                    if let cleanup = await Self.cleanPartial(record, session: job.session, connect: connect, progress: report) { message += " " + cleanup; cleanupFailure = (record, cleanup) }
                    control.store(nil)
                }
            }
        }
        return .init(cleanupFailure: cleanupFailure, discoveredConflict: discoveredConflict,
            state: state, message: message, resumeBlocked: resumeBlocked,
            needsAttention: needsAttention, forceFromBeginning: forceFromBeginning)
    }

    nonisolated static func cleanPartial(_ record: SFTPResumeRecord, session: SSHSession, connect: @escaping SFTPTransferQueue.Connect, progress: @escaping @Sendable (SFTPTransferProgress) -> Void = { _ in }) async -> String? {
        await Task.detached {
            do {
                let client = try await connect(session)
                do { try await client.discardResume(record, progress: progress); await client.close() } catch { await client.close(); throw error }
                return nil as String?
            } catch { return L10n.tr("Partial file retained at ") + record.temporary.displayName + ". " + error.localizedDescription }
        }.value
    }

    private static func conflictDetails(_ job: SFTPTransferJob, client: any SFTPFileService) async throws -> SFTPConflictDetails? {
        guard job.synchronization == nil, job.overwrite == .failIfExists else { return nil }
        let source: SFTPAttributes?, target: SFTPAttributes
        switch job.operation {
        case .upload(let url, let path):
            do { target = try await client.attributes(path, followSymbolicLinks: false) } catch SFTPError.server(let code, _) where code == 2 { return nil }
            source = try? (job.recursive?.local ?? SFTPLocalPath(root: url.deletingLastPathComponent(), components: [url.lastPathComponent])).attributes()
        case .download(let path, let url):
            let local = try job.recursive?.local ?? SFTPLocalPath(root: url.deletingLastPathComponent(), components: [url.lastPathComponent])
            do { target = try local.attributes() } catch let error as POSIXError where error.code == .ENOENT { return nil }
            source = try? await client.attributes(path, followSymbolicLinks: false)
        default: return nil
        }
        return .init(source: source, target: target)
    }

    private static func checkRecursive(_ job: SFTPTransferJob, context: SFTPRecursiveContext,
                                       client: any SFTPFileService) async throws {
        let path = job.operation.remotePath
        let root = context.remoteRoot
        guard path.bytes.starts(with: root.bytes),
              path.bytes.count > root.bytes.count,
              root.bytes.last == 47 || path.bytes[root.bytes.count] == 47 else { throw SFTPError.invalidPath }
        var parent = root
        let suffix = path.bytes.dropFirst(root.bytes.count).split(separator: 47)
        for component in suffix.dropLast() {
            let attributes = try await client.attributes(parent, followSymbolicLinks: false)
            guard attributes.isDirectory else { throw SFTPError.localIO(L10n.tr("A symbolic link or non-directory blocks the remote path.")) }
            parent = try parent.appending(component: Data(component))
        }
        let attributes = try await client.attributes(parent, followSymbolicLinks: false)
        guard attributes.isDirectory else { throw SFTPError.localIO(L10n.tr("Remote parent is not a directory.")) }
        guard try await client.realPath(parent) == parent else { throw SFTPError.localIO(L10n.tr("Remote path changed or resolves outside the selected directory.")) }
        if case .upload = job.operation, let expected = context.sourceAttributes {
            if let expected = context.local.identity,
               expected != SFTPLocalIdentity(try context.local.information()) { throw SFTPError.fileChanged }
            let actual = try context.local.attributes()
            guard actual.isRegularFile, actual.size == expected.size,
                  actual.times?.modification == expected.times?.modification else { throw SFTPError.fileChanged }
        }
        if case .download = job.operation, let expected = context.sourceAttributes {
            let actual = try await client.attributes(path, followSymbolicLinks: false)
            guard actual.isRegularFile, actual.size == expected.size,
                  actual.times?.modification == expected.times?.modification else { throw SFTPError.fileChanged }
        }
    }

    private static func perform(_ job: SFTPTransferJob, client: any SFTPFileService,
                                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try Task.checkCancellation()
        switch job.operation {
        case .upload(let url, let target):
            if let local = job.recursive?.local {
                try await client.upload(local: local, to: target, overwrite: job.overwrite, progress: progress)
            } else { try await client.upload(local: url, to: target, overwrite: job.overwrite, progress: progress) }
        case .download(let source, let url):
            if let local = job.recursive?.local {
                try await client.download(source, to: local, overwrite: job.overwrite, progress: progress)
            } else { try await client.download(source, to: url, overwrite: job.overwrite, progress: progress) }
        case .ensureLocalDirectory(_, let local): try local.createDirectory()
        case .syncDeleteLocal(_, let local, let directory):
            try Task.checkCancellation()
            let parent = try local.parent()
            guard let name = local.components.last,
                  unlinkat(parent.fd, name, directory ? AT_REMOVEDIR : 0) == 0 else { throw SFTPLocalPath.failure() }
        case .ensureRemoteDirectory(let path):
            do {
                let attributes = try await client.attributes(path, followSymbolicLinks: false)
                guard attributes.isDirectory else { throw SFTPError.localIO(L10n.tr("A non-directory or symbolic link blocks the target directory.")) }
            } catch SFTPError.server(let code, _) where code == 2 {
                do { try await client.createDirectory(path, permissions: 0o755) } catch let error as SFTPError {
                    if [.cancelled, .timeout, .connectionClosed, .malformedPacket, .unexpectedResponse].contains(error) {
                        throw SFTPError.commitUncertain(path)
                    }
                    throw error
                } catch is CancellationError { throw SFTPError.commitUncertain(path) }
            }
        case .scanReport: throw SFTPError.localIO(L10n.tr("Scan reports cannot be retried; scan the source again."))
        default:
            do {
                switch job.operation {
                case .createDirectory(let path): try await client.createDirectory(path, permissions: 0o755)
                case .rename(let source, let target): try await client.rename(source, to: target, overwrite: .failIfExists)
                case .delete(let path, let directory):
                    if directory { try await client.removeEmptyDirectory(path) } else { try await client.removeFile(path) }
                default: break
                }
            } catch let error as SFTPError {
                if [.cancelled, .timeout, .connectionClosed, .malformedPacket, .unexpectedResponse].contains(error) {
                    throw SFTPError.commitUncertain(job.operation.remotePath)
                }
                throw error
            } catch is CancellationError { throw SFTPError.commitUncertain(job.operation.remotePath) }
        }
    }

}
#endif

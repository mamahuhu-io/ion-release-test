#if os(macOS)
import Combine
import Darwin
import Foundation

protocol SFTPFileService: SFTPBrowserService {
    var supportsResumableTransfers: Bool { get async }
    func transferResumable(_ request: SFTPResumeRequest, control: SFTPTransferControl,
                           progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws
    func discardResume(_ record: SFTPResumeRecord) async throws
    func discardResume(_ record: SFTPResumeRecord, progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws
    func read(_ path: SFTPPath, offset: UInt64, length: Int) async throws -> Data?
    func verificationDigest(_ path: SFTPPath, progress: @escaping @Sendable (UInt64, UInt64) -> Void) async throws -> Data
    func readPreview(_ path: SFTPPath) async throws -> Data
    func attributes(_ path: SFTPPath, followSymbolicLinks: Bool) async throws -> SFTPAttributes
    func upload(local: URL, to destination: SFTPPath, overwrite: SFTPOverwritePolicy,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws
    func download(_ source: SFTPPath, to destination: URL, overwrite: SFTPOverwritePolicy,
                  progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws
    func upload(local: SFTPLocalPath, to destination: SFTPPath, overwrite: SFTPOverwritePolicy,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws
    func download(_ source: SFTPPath, to destination: SFTPLocalPath, overwrite: SFTPOverwritePolicy,
                  progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws
    func createDirectory(_ path: SFTPPath, permissions: UInt32) async throws
    func rename(_ source: SFTPPath, to destination: SFTPPath, overwrite: SFTPOverwritePolicy) async throws
    func removeFile(_ path: SFTPPath) async throws
    func removeEmptyDirectory(_ path: SFTPPath) async throws
}

extension SFTPClient: SFTPFileService {}

extension SFTPFileService {
    var supportsResumableTransfers: Bool { false }
    func transferResumable(_ request: SFTPResumeRequest, control: SFTPTransferControl,
                           progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        throw SFTPError.localIO(L10n.tr("Pause and resume are unavailable for this file service."))
    }
    func discardResume(_ record: SFTPResumeRecord) async throws { throw SFTPError.localIO(L10n.tr("Partial cleanup is unavailable.")) }

    func discardResume(_ record: SFTPResumeRecord, progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try await discardResume(record)
    }

    func read(_ path: SFTPPath, offset: UInt64, length: Int) async throws -> Data? {
        throw SFTPError.localIO(L10n.tr("Content comparison is unavailable for this service."))
    }
    func verificationDigest(_ path: SFTPPath, progress: @escaping @Sendable (UInt64, UInt64) -> Void) async throws -> Data {
        let before = try await attributes(path, followSymbolicLinks: false)
        guard before.isRegularFile, let size = before.size else { throw SFTPError.fileChanged }
        let hashes = try await SFTPVerificationReader.hash(count: size, read: { try await self.read(path, offset: $0, length: $1) }, progress: { progress($0, size) })
        let after = try await attributes(path, followSymbolicLinks: false)
        guard after.isRegularFile, after.size == before.size, after.permissions == before.permissions,
              after.times?.modification == before.times?.modification else { throw SFTPError.fileChanged }
        return Data(hashes.full.finalize())
    }

    func upload(local: SFTPLocalPath, to destination: SFTPPath, overwrite: SFTPOverwritePolicy,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        throw SFTPError.localIO(L10n.tr("This file service does not support anchored recursive uploads."))
    }
    func download(_ source: SFTPPath, to destination: SFTPLocalPath, overwrite: SFTPOverwritePolicy,
                  progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        throw SFTPError.localIO(L10n.tr("This file service does not support anchored recursive downloads."))
    }
}

struct SFTPTransferJob: Identifiable, Sendable {
    enum Operation: Sendable {
        case upload(URL, SFTPPath)
        case download(SFTPPath, URL)
        case createDirectory(SFTPPath)
        case ensureRemoteDirectory(SFTPPath)
        case ensureLocalDirectory(SFTPPath, SFTPLocalPath)
        case scanReport(SFTPPath, URL?)
        case syncDeleteLocal(SFTPPath, SFTPLocalPath, directory: Bool)
        case rename(SFTPPath, SFTPPath)
        case delete(SFTPPath, directory: Bool)

        var remotePath: SFTPPath {
            switch self {
            case .upload(_, let path), .download(let path, _), .createDirectory(let path), .delete(let path, _): path
            case .syncDeleteLocal(let path, _, _): path
            case .ensureRemoteDirectory(let path), .ensureLocalDirectory(let path, _), .scanReport(let path, _): path
            case .rename(_, let target): target
            }
        }
        var localURL: URL? {
            switch self {
            case .upload(let url, _), .download(_, let url): url
            case .ensureLocalDirectory(_, let path), .syncDeleteLocal(_, let path, _): path.url
            case .scanReport(_, let url): url
            default: nil
            }
        }
        var title: String {
            switch self {
            case .upload: L10n.tr("Upload")
            case .download: L10n.tr("Download")
            case .createDirectory, .ensureRemoteDirectory: L10n.tr("New directory")
            case .ensureLocalDirectory: L10n.tr("Local directory")
            case .scanReport: L10n.tr("Scan result")
            case .rename: L10n.tr("Rename")
            case .delete, .syncDeleteLocal: L10n.tr("Delete")
            }
        }
    }
    enum State: String, Sendable {
        case queued = "Queued", running = "Running", cancelling = "Cancelling"
        case paused = "Paused", pausing = "Pausing"
        case awaitingOverwrite = "Confirm replacement"
        case completed = "Completed", failed = "Failed", cancelled = "Cancelled"
        case uncertain = "Check destination", skipped = "Skipped", verified = "Verified"

        var isActive: Bool { [.queued, .running, .pausing, .paused, .cancelling, .awaitingOverwrite].contains(self) }
        var canRetry: Bool { self == .failed || self == .cancelled }
    }
    let id: UUID
    var session: SSHSession
    let operation: Operation
    let accessURL: URL?
    var batchID: UUID?
    var expectedBytes: UInt64?
    var dependencyID: UUID?
    var recursive: SFTPRecursiveContext?
    var synchronization: SFTPSyncGuard?
    var synchronizationAction: SFTPSyncItem.Action?
    var synchronizationReportKind: SFTPSyncItem.ReportKind?
    var synchronizationRelativePath: String?
    var compactName: String { synchronizationRelativePath ?? operation.remotePath.displayName }
    var isUnchanged: Bool { synchronizationAction == .keep && synchronizationReportKind == .unchanged && state == .skipped }
    var isKept: Bool { synchronizationAction == .keep && !isUnchanged && state == .skipped }
    var isNonExecutingKeep: Bool { isUnchanged || isKept }
    var isSkippedSynchronizationReport: Bool {
        guard synchronizationAction == .skip, state == .skipped else { return false }
        if case .scanReport = operation { return true }
        return false
    }
    var canCancel: Bool {
        if case .scanReport = operation { return false }
        return state.isActive && state != .cancelling
    }
    var displayTitle: String { isUnchanged ? L10n.tr("Unchanged") : isKept ? L10n.tr("Keep") : operation.title }
    var canRetry: Bool {
        guard !cleanupNeedsAttention else { return false }
        if case .scanReport = operation { return false }
        return state.canRetry
    }
    var conflictDetails: SFTPConflictDetails?
    var supportsPause = false
    var forceFromBeginning = false
    var cleanupRestarting = false
    var cleanupNeedsAttention = false
    var protectsHistory: Bool { state.isActive || state == .uncertain || cleanupNeedsAttention }
    // Synchronization authorization is valid only while its snapshots revalidate.
    var retryOverwritePolicy: SFTPOverwritePolicy { synchronization?.item.action == .update ? .replace : .failIfExists }
    var resumeNeedsAttention = false
    var resumeBlocked = false
    var partialBytes: UInt64 = 0
    var partialPath: String?
    var isFileTransfer: Bool {
        switch operation {
        case .upload, .download: true
        default: false
        }
    }
    var canPause: Bool { isFileTransfer && (state == .queued || (state == .running && supportsPause && progress?.phase != .committing)) }
    var state: State = .queued
    var progress: SFTPTransferProgress?
    var message: String?
    var metrics = SFTPTransferMetrics()
    var overwrite: SFTPOverwritePolicy = .failIfExists
    var attempt = UUID()
    var statusDescription: String {
        if isUnchanged { return L10n.tr("Unchanged") }
        if isKept { return L10n.tr("Keep") }
        if state == .cancelling && cleanupRestarting {
            return progress?.verification == nil ? L10n.tr("Waiting to restart…") : L10n.tr("Preparing restart…")
        }
        guard state == .running else { return L10n.string(state.rawValue) }
        guard let progress else {
            switch operation {
            case .upload, .download: return L10n.tr("Preparing transfer…")
            default: return L10n.tr("Working…")
            }
        }
        switch progress.phase {
        case .transferring: return progress.totalBytes == 0 ? L10n.tr("Preparing empty file…") : L10n.tr("Transferring…")
        case .verifying: return progress.verification.map { L10n.string($0.stage.rawValue) } ?? L10n.tr("Verifying contents…")
        case .committing: return L10n.tr("Finalizing file…")
        case .completed: return L10n.tr("Finishing task…")
        }
    }
}

/// Rolling samples contain counters only; retrying starts a fresh estimate.
struct SFTPTransferMetrics: Sendable {
    private var samples: [(time: TimeInterval, bytes: UInt64)] = []
    private(set) var bytesPerSecond: Double?
    private(set) var secondsRemaining: Double?
    private var lastSampleAt: TimeInterval?

    func isCurrent(at time: TimeInterval) -> Bool {
        lastSampleAt.map { time >= $0 && time - $0 <= 3 } ?? false
    }

    mutating func record(_ progress: SFTPTransferProgress, at time: TimeInterval) {
        bytesPerSecond = nil
        secondsRemaining = nil
        guard case .transferring = progress.phase else { samples.removeAll(); lastSampleAt = nil; return }
        lastSampleAt = time
        if let last = samples.last, time <= last.time || progress.bytesTransferred < last.bytes {
            samples.removeAll()
        }
        samples.append((time, progress.bytesTransferred))
        while samples.count > 2 && (samples[1].time < time - 3 || samples.count > 32) { samples.removeFirst() }
        guard let first = samples.first, let last = samples.last,
              last.time - first.time >= 1, last.bytes - first.bytes >= 262144,
              progress.totalBytes.map({ $0 >= 1048576 }) ?? true else { return }
        let speed = Double(last.bytes - first.bytes) / (last.time - first.time)
        guard speed.isFinite, speed > 0 else { return }
        bytesPerSecond = speed
        if let total = progress.totalBytes, total > progress.bytesTransferred {
            secondsRemaining = Double(total - progress.bytesTransferred) / speed
        }
    }

    static func size(_ bytes: UInt64) -> String {
        let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"]
        var value = Double(bytes), index = 0
        while value >= 1024 && index < units.count - 1 { value /= 1024; index += 1 }
        return index == 0 ? "\(bytes) B" : String(format: "%.1f %@", value, units[index])
    }

    static func remaining(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "" }
        if seconds < 60 { return L10n.tr("Less than a minute remaining") }
        if seconds < 3600 { return L10n.tr("About \(Int(ceil(seconds / 60))) min remaining") }
        if seconds > 86400 { return L10n.tr("More than a day remaining") }
        return L10n.tr("About \(Int(ceil(seconds / 3600))) hr remaining")
    }
}

struct SFTPTaskSummary {
    let active: Int
    let paused: Int
    let attention: Int
    let finished: Int
    init(_ jobs: [SFTPTransferJob]) {
        active = jobs.filter { $0.state.isActive }.count
        paused = jobs.filter { $0.state == .paused }.count
        attention = jobs.filter { [.failed, .uncertain, .awaitingOverwrite].contains($0.state) || $0.resumeNeedsAttention || $0.cleanupNeedsAttention }.count
        finished = jobs.filter { !$0.state.isActive }.count
    }
    var text: String {
        if active == 0 && attention == 0 { return finished == 0 ? L10n.tr("No file tasks") : L10n.tr("\(finished) finished") }
        return L10n.tr("\(active - paused) active") + (paused > 0 ? L10n.tr(" · \(paused) paused") : "") + (attention > 0 ? L10n.tr(" · \(attention) need attention") : "")
    }
}

private final class SFTPScopedAccess {
    let url: URL
    let scoped: Bool
    init(_ url: URL) { self.url = url; scoped = url.startAccessingSecurityScopedResource() }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

/// Limit UI updates without retaining file chunks or creating a task for every chunk.
final class SFTPProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -Double.infinity
    private var lastPhase: SFTPTransferProgress.Phase?
    private var lastStage: SFTPTransferProgress.Verification.Stage?
    func accepts(_ progress: SFTPTransferProgress) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        let changedStage = lastPhase != progress.phase || lastStage != progress.verification?.stage
        let finishedVerification = progress.verification.map { $0.bytesRead == $0.totalBytes } ?? false
        if !changedStage && !finishedVerification && progress.phase != .committing && progress.phase != .completed && now - last < 0.1 { return false }
        lastPhase = progress.phase; lastStage = progress.verification?.stage
        last = now
        return true
    }
}

@MainActor
final class SFTPTransferQueue: ObservableObject {
    typealias Connect = @Sendable (SSHSession) async throws -> any SFTPFileService
    static let shared = SFTPTransferQueue()
    lazy var conflictDecisions = SFTPConflictDecisions(queue: self)
    @Published private(set) var jobs: [SFTPTransferJob] = []
    @Published private(set) var batches: [SFTPTransferBatch] = []
    static let activeLimit = 10000
    static let retainedLimit = 20000
    @Published private(set) var managementError: String?
    private var lastScheduledSession: UUID?
    private var suspendsPump = false
    private let connect: Connect
    private let registry: SFTPActivityRegistry
    private let concurrency: Int
    private var tasks: [UUID: Task<Void, Never>] = [:]
    // Reserve slots before returning IDs to the scanner. Every admission path
    // includes these reservations, including not-yet-filled slots in a chunk.
    private var scanReservations: [UUID: Int] = [:]
    private var scanBuffers: [UUID: [SFTPTransferJob]] = [:]
    private var scanFlushTasks: [UUID: Task<Void, Never>] = [:]
    private var reservedScanCount: Int { scanReservations.values.reduce(0, +) }
    private var admissionActiveCount: Int { jobs.filter { $0.state.isActive }.count + reservedScanCount }
    private var admissionRecordCount: Int { jobs.count + reservedScanCount }
    private var scanTasks: [UUID: Task<Void, Never>] = [:]
    private var registeredIDs: Set<UUID> = []
    private var access: [UUID: SFTPScopedAccess] = [:]
    private var transferControls: [UUID: SFTPTransferControl] = [:]
    private struct PartialCleanup {
        let job: SFTPTransferJob
        let record: SFTPResumeRecord
        let state: SFTPTransferJob.State
        let restart: SSHSession?
    }
    private var pendingCleanups: [UUID: PartialCleanup] = [:]
    private var retainedCleanups: [UUID: SFTPResumeRecord] = [:]
    private var droppedAccess: [UUID: SFTPDropAccess] = [:]

    init(concurrency: Int = 2, registry: SFTPActivityRegistry? = nil,
         connect: @escaping Connect = { try await SFTPClient.connect(session: $0) }) {
        self.concurrency = max(1, min(concurrency, 2))
        self.registry = registry ?? .shared
        self.connect = connect
    }

    func jobs(for sessionID: UUID) -> [SFTPTransferJob] { jobs.filter { $0.session.id == sessionID } }

    @discardableResult
    func enqueue(_ operation: SFTPTransferJob.Operation, session: SSHSession, accessURL: URL? = nil) throws -> UUID {
        guard session.acceptsNewOperations else { throw SSHSessionError.connectionUnavailable }
        clearOldHistory()
        guard admissionActiveCount < Self.activeLimit, admissionRecordCount < Self.retainedLimit else { throw SFTPError.localIO(L10n.tr("The active queue is full. No files were accepted.")) }
        let job = SFTPTransferJob(id: UUID(), session: session, operation: operation, accessURL: accessURL ?? operation.localURL)
        jobs.append(job)
        register(job)
        pump()
        return job.id
    }

    func jobs(in batchID: UUID) -> [SFTPTransferJob] { jobs.filter { $0.batchID == batchID } }

    /// Admission is atomic. Remote permissions are checked by each service operation;
    /// preflight cannot promise permissions will remain unchanged until execution.
    @discardableResult
    func enqueueBatch(_ requests: [SFTPTransferRequest], session: SSHSession,
                      direction: SFTPTransferBatch.Direction, sourceDirectories: [String],
                      destinationDirectory: String) throws -> UUID {
        guard session.acceptsNewOperations else { throw SSHSessionError.connectionUnavailable }
        guard !requests.isEmpty, requests.count <= Self.activeLimit,
              requests.count <= Self.activeLimit - admissionActiveCount else {
            throw SFTPError.localIO(L10n.tr("The batch exceeds the active queue capacity. No files were accepted."))
        }
        var targets = Set<String>()
        for request in requests {
            let target: String
            switch (direction, request.operation) {
            case (.upload, .upload(let url, let path)):
                guard url.isFileURL, path.bytes.first == 47 else { throw SFTPError.invalidPath }
                target = path.bytes.base64EncodedString()
            case (.download, .download(let path, let url)):
                guard url.isFileURL, path.bytes.first == 47 else { throw SFTPError.invalidPath }
                target = url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
            default: throw SFTPError.localIO(L10n.tr("A transfer batch must contain files in one direction. No files were accepted."))
            }
            guard targets.insert(target).inserted else {
                throw SFTPError.localIO(L10n.tr("Multiple files map to the same destination. No files were accepted."))
            }
        }
        clearOldHistory()
        guard requests.count <= Self.retainedLimit - admissionRecordCount else {
            throw SFTPError.localIO(L10n.tr("Too many retained task records. Verify uncertain results and clear finished batches. No files were accepted."))
        }
        managementError = nil
        let batchID = UUID()
        let accepted = requests.map { request in
            SFTPTransferJob(id: UUID(), session: session, operation: request.operation,
                            accessURL: request.accessURL ?? request.operation.localURL,
                            batchID: batchID, expectedBytes: request.expectedBytes)
        }
        batches.append(SFTPTransferBatch(id: batchID, sessionID: session.id, host: session.alias,
                                         direction: direction, sourceDirectories: sourceDirectories,
                                         destinationDirectory: destinationDirectory,
                                         jobIDs: accepted.map(\.id), createdAt: Date()))
        jobs.append(contentsOf: accepted)
        accepted.forEach(register)
        pump()
        return batchID
    }

    func validateDroppedUploadCapacity(_ count: Int) throws {
        guard scanTasks.count < 2, count <= Self.activeLimit - admissionActiveCount,
              count <= Self.retainedLimit - admissionRecordCount else {
            throw SFTPError.localIO(L10n.tr("The upload queue is busy or full. Wait for a scan to finish or clear finished tasks, then try again. Nothing was accepted."))
        }
    }

    @discardableResult
    func enqueueDroppedUpload(_ intent: SFTPDroppedUpload) throws -> UUID {
        try validateDroppedUploadCapacity(intent.sources.count)
        let id = try uploadRecursively(intent.sources, directory: intent.directory, session: intent.session)
        droppedAccess[id] = intent.access
        return id
    }

    @discardableResult
    func enqueueSynchronization(_ plan: SFTPSyncPlan, deletionConfirmed: Bool = false) throws -> UUID {
        guard plan.deletionCount == 0 || deletionConfirmed else { throw SFTPError.localIO(L10n.tr("Mirror deletions require a separate confirmation.")) }
        guard plan.session.acceptsNewOperations else { throw SSHSessionError.connectionUnavailable }
        guard !plan.hasConflicts, plan.changeCount > 0 else {
            throw SFTPError.localIO(L10n.tr("Resolve preview conflicts or choose a plan with changes."))
        }
        let removable = oldHistoryIDs()
        try Self.validateSynchronizationCapacity(executions: plan.changeCount, records: plan.items.count,
            active: admissionActiveCount, retained: admissionRecordCount - removable.count)
        let batchID = UUID()
        let accepted = try SFTPSynchronizationAdmission.jobs(for: plan, batchID: batchID)
        clearOldHistory()
        batches.append(SFTPTransferBatch(id: batchID, sessionID: plan.session.id, host: plan.session.alias,
            direction: plan.direction, sourceDirectories: [plan.direction == .upload ? plan.localRoot.path : plan.remoteRoot.displayName],
            destinationDirectory: plan.direction == .upload ? plan.remoteRoot.displayName : plan.localRoot.path,
            jobIDs: accepted.map(\.id), createdAt: Date(),
            synchronizationMode: plan.options.deletesTargetOnly ? L10n.tr("Mirror synchronization") : L10n.tr("Directory synchronization"),
            comparison: plan.options.comparesContents ? .contents : .metadata))
        jobs.append(contentsOf: accepted)
        accepted.filter { $0.state.isActive }.forEach(register)
        pump()
        return batchID
    }

    static func validateSynchronizationCapacity(executions: Int, records: Int, active: Int, retained: Int) throws {
        guard executions <= Self.activeLimit - active else {
            throw SFTPError.localIO(L10n.tr("Not enough active queue capacity for synchronization changes. Nothing was accepted. Wait for active tasks to finish, then try again."))
        }
        guard records <= Self.retainedLimit - retained else {
            throw SFTPError.localIO(L10n.tr("Not enough retained record capacity for the complete synchronization report. Nothing was accepted. Clear finished tasks or resolve protected records, then try again."))
        }
    }

    var recursiveConnect: Connect { connect }

    @discardableResult
    func beginScan(session: SSHSession, direction: SFTPTransferBatch.Direction, sources: [String], destination: String,
                   scan: @escaping @Sendable (SFTPDirectoryScanner.Emit) async throws -> Void) throws -> UUID {
        guard session.acceptsNewOperations else { throw SSHSessionError.connectionUnavailable }
        clearOldHistory()
        guard scanTasks.count < 2, admissionRecordCount < Self.retainedLimit, batches.count < Self.retainedLimit else {
            throw SFTPError.localIO(L10n.tr("Too many scans or retained records. Wait for an active scan to finish."))
        }
        let id = UUID()
        batches.append(SFTPTransferBatch(id: id, sessionID: session.id, host: session.alias, direction: direction,
                                         sourceDirectories: sources, destinationDirectory: destination,
                                         jobIDs: [], scanState: .scanning, createdAt: Date()))
        registeredIDs.insert(id)
        registry.register(id: id, session: session, cancellationID: id) { [weak self] in self?.cancelBatch(id) }
        scanTasks[id] = Task { [weak self] in
            var state = SFTPTransferBatch.ScanState.complete
            var message: String?
            do {
                try await scan { [weak self] request in
                    guard let self else { throw CancellationError() }
                    let (jobID, yields) = try await self.appendScanned(request, batchID: id, session: session)
                    // Keep the large admission frame synchronous. Only this
                    // existing emitter continuation suspends between chunks.
                    if yields { await Task.yield() }
                    return jobID
                }
                try Task.checkCancellation()
            } catch {
                state = error is CancellationError || (error as? SFTPError) == .cancelled ? .cancelled : .failed
                message = state == .cancelled ? L10n.tr("Scan cancelled. Completed files remain; undiscovered items were not transferred.") : error.localizedDescription
                if case SFTPError.directoryLimitExceeded = error {
                    message = L10n.tr("Scan limit reached. This batch is incomplete; select a smaller directory or fewer items.")
                }
            }
            guard let self else { return }
            self.flushScanned(id)
            if state == .complete && self.jobs(in: id).contains(where: { job in
                if case .scanReport = job.operation { return job.state == .failed }
                return false
            }) {
                state = .failed
                message = L10n.tr("Some items could not be scanned or mapped safely. Review the scan results.")
            }
            if let index = self.batches.firstIndex(where: { $0.id == id }) {
                self.batches[index].scanState = state
                self.batches[index].scanMessage = message
            }
            self.scanTasks.removeValue(forKey: id)
            self.removeActivity(id)
            self.pump()
        }
        return id
    }

    private func appendScanned(_ request: SFTPTransferRequest, batchID: UUID, session: SSHSession) throws -> (UUID, Bool) {
        try Task.checkCancellation()
        guard batches.contains(where: { $0.id == batchID && $0.scanState == .scanning }) else { throw CancellationError() }
        if scanReservations[batchID] == nil {
            let available = min(128, Self.retainedLimit - admissionRecordCount, Self.activeLimit - admissionActiveCount)
            guard available > 0 else {
                throw SFTPError.localIO(L10n.tr("Queue capacity reached during scan. This batch is incomplete."))
            }
            scanReservations[batchID] = available
            scanFlushTasks[batchID] = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 16_000_000); try Task.checkCancellation() } catch { return }
                self?.flushScanned(batchID)
            }
        }
        let job = SFTPTransferJob(id: UUID(), session: session, operation: request.operation,
                                  accessURL: request.accessURL ?? request.operation.localURL, batchID: batchID,
                                  expectedBytes: request.expectedBytes, dependencyID: request.dependencyID,
                                  recursive: request.recursive, state: request.initialState, message: request.message)
        scanBuffers[batchID, default: []].append(job)
        let full = scanBuffers[batchID]?.count == scanReservations[batchID]
        if full { flushScanned(batchID) }
        return (job.id, full)
    }

    /// IDs become authoritative together and remain in discovery order. Terminal
    /// scan events flush immediately; slow scans publish within one frame.
    private func flushScanned(_ batchID: UUID, schedule: Bool = true) {
        scanFlushTasks.removeValue(forKey: batchID)?.cancel()
        scanReservations.removeValue(forKey: batchID)
        guard let accepted = scanBuffers.removeValue(forKey: batchID), !accepted.isEmpty,
              let index = batches.firstIndex(where: { $0.id == batchID }) else { return }
        // Build each published value once. Individual appends reuse Array's
        // normal growth buckets while retaining only one old UI snapshot.
        do {
            var batch = batches[index]
            for job in accepted { batch.jobIDs.append(job.id) }
            batches[index] = batch
            var updated = jobs
            for job in accepted { updated.append(job) }
            jobs = updated
        }
        accepted.filter { $0.state.isActive }.forEach(register)
        if schedule { pump() }
    }

    func pause(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].canPause,
              jobs[index].session.acceptsNewOperations else { return }
        if jobs[index].state == .queued {
            jobs[index].state = .paused; jobs[index].metrics = SFTPTransferMetrics()
        } else if transferControls[id]?.requestPause() == true {
            jobs[index].state = .pausing; jobs[index].metrics = SFTPTransferMetrics()
        }
    }

    func resume(_ id: UUID, session: SSHSession) {
        guard session.acceptsNewOperations, let index = jobs.firstIndex(where: { $0.id == id && $0.session.id == session.id }),
              jobs[index].state == .paused, !jobs[index].resumeBlocked else { return }
        transferControls[id]?.reset()
        jobs[index].resumeNeedsAttention = false
        jobs[index].state = .queued; jobs[index].attempt = UUID(); jobs[index].overwrite = jobs[index].retryOverwritePolicy
        jobs[index].metrics = SFTPTransferMetrics(); jobs[index].message = L10n.tr("Waiting to verify retained contents.")
        if let batch = jobs[index].batchID, let batchIndex = batches.firstIndex(where: { $0.id == batch }) { batches[batchIndex].policy = .ask }
        register(jobs[index]); pump()
    }

    func restart(_ id: UUID, session: SSHSession) {
        guard session.acceptsNewOperations, let job = jobs.first(where: { $0.id == id && $0.session.id == session.id && $0.state == .paused }) else { return }
        if transferControls[id]?.record != nil { finishPartial(job, state: .cancelled, restart: session) } else { cancel(id); retry(id, session: session) }
    }

    private func finishPartial(_ job: SFTPTransferJob, state: SFTPTransferJob.State, restart: SSHSession? = nil) {
        guard let record = transferControls[job.id]?.record ?? retainedCleanups[job.id],
              let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        jobs[index].state = .cancelling; jobs[index].metrics = SFTPTransferMetrics()
        jobs[index].cleanupRestarting = restart != nil
        jobs[index].progress = nil
        jobs[index].message = restart == nil ? L10n.tr("Waiting to verify and remove partial data.") : L10n.tr("Waiting to verify and remove partial data before restarting.")
        pendingCleanups[job.id] = .init(job: job, record: record, state: state, restart: restart)
        pump()
    }

    func retryCleanup(_ id: UUID, session: SSHSession) {
        guard session.acceptsNewOperations, let job = jobs.first(where: {
            $0.id == id && $0.session.id == session.id && $0.cleanupNeedsAttention && !$0.state.isActive
        }), retainedCleanups[id] != nil else { return }
        register(job)
        finishPartial(job, state: job.state)
    }

    /// Called only after the UI explains that the partial file itself will remain.
    func forgetCleanup(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id && $0.cleanupNeedsAttention && !$0.state.isActive }) else { return }
        retainedCleanups.removeValue(forKey: id)
        jobs[index].cleanupNeedsAttention = false
        jobs[index].partialPath = nil; jobs[index].partialBytes = 0
        jobs[index].message = L10n.tr("Cleanup record removed. The partial file was not deleted.")
        access.removeValue(forKey: id)
    }

    private func recordCleanupResult(_ record: SFTPResumeRecord, error: String?, index: Int) {
        let id = jobs[index].id
        jobs[index].cleanupNeedsAttention = error != nil
        jobs[index].partialBytes = error == nil ? 0 : record.offset
        jobs[index].partialPath = error == nil ? nil : record.temporary.displayName
        retainedCleanups[id] = error == nil ? nil : record
        if error == nil { access.removeValue(forKey: id) }
    }

    private func startPartialCleanup(_ cleanup: PartialCleanup) {
        let job = cleanup.job, record = cleanup.record, state = cleanup.state, restart = cleanup.restart
        let connect = connect
        let throttle = SFTPProgressThrottle()
        tasks[job.id] = Task { [weak self] in
            let error = await SFTPTransferExecutor.cleanPartial(record, session: job.session, connect: connect, progress: { [weak self] progress in
                guard throttle.accepts(progress) else { return }
                Task { @MainActor [weak self] in self?.updateProgress(job, progress) }
            })
            guard let self, let index = self.jobs.firstIndex(where: { $0.id == job.id && $0.attempt == job.attempt }) else { return }
            self.jobs[index].state = state
            self.jobs[index].cleanupRestarting = false
            self.jobs[index].message = error ?? L10n.tr("Partial file removed. Completed files were kept.")
            self.recordCleanupResult(record, error: error, index: index)
            self.transferControls.removeValue(forKey: job.id); self.tasks.removeValue(forKey: job.id)
            self.removeActivity(job.id)
            if error == nil, let restart { self.retry(job.id, session: restart) }
            self.pump()
        }
    }

    func cancel(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var updated = jobs
        for index in updated.indices where ids.contains(updated[index].id) && updated[index].state.isActive {
            let id = updated[index].id
            if let task = tasks[id] {
                updated[index].state = .cancelling
                task.cancel()
            } else if transferControls[id]?.record != nil {
                // Apply the snapshot first; cleanup owns this task until its channel has closed.
                jobs = updated
                finishPartial(updated[index], state: .cancelled)
                updated = jobs
            } else {
                transferControls.removeValue(forKey: id)
                updated[index].state = .cancelled
                updated[index].message = L10n.tr("Cancelled before writing the target.")
                removeActivity(id)
                access.removeValue(forKey: id)
            }
        }
        jobs = updated
        pump()
    }

    func cancelBatch(_ id: UUID) {
        flushScanned(id, schedule: false)
        if let index = batches.firstIndex(where: { $0.id == id && $0.scanState.isActive }) {
            batches[index].scanState = .cancelling
            scanTasks[id]?.cancel()
        }
        cancel(ids: Set(jobs(in: id).map(\.id)))
    }

    func retryBatch(_ id: UUID, session: SSHSession) {
        guard batches.first(where: { $0.id == id })?.sessionID == session.id,
              session.acceptsNewOperations else { return }
        let candidates = jobs(in: id).filter { $0.canRetry }
        guard !candidates.isEmpty else { return }
        guard candidates.count <= Self.activeLimit - admissionActiveCount else {
            managementError = L10n.tr("Not enough active queue capacity. No files in this batch were retried.")
            return
        }
        managementError = nil
        if let index = batches.firstIndex(where: { $0.id == id }) { batches[index].policy = .ask }
        let ids = Set(candidates.map(\.id))
        var updated = jobs
        for index in updated.indices where ids.contains(updated[index].id) {
            updated[index].session = session
            updated[index].state = .queued
            updated[index].attempt = UUID()
            updated[index].overwrite = updated[index].retryOverwritePolicy
            updated[index].metrics = SFTPTransferMetrics()
            updated[index].progress = nil
            updated[index].message = nil
        }
        jobs = updated
        for job in jobs where ids.contains(job.id) { register(job) }
        pump()
    }

    func setPolicy(_ policy: SFTPTransferBatch.ConflictPolicy, batchID: UUID, session: SSHSession) {
        guard session.acceptsNewOperations,
              let index = batches.firstIndex(where: { $0.id == batchID && $0.sessionID == session.id }) else { return }
        batches[index].policy = policy
        suspendsPump = true
        for job in jobs(in: batchID) where job.state == .awaitingOverwrite && transferControls[job.id]?.record == nil {
            switch policy {
            case .ask: break
            case .skip: skip(job.id)
            case .replace: replace(job.id, session: session)
            }
        }
        suspendsPump = false
        pump()
    }

    func skip(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id && $0.state == .awaitingOverwrite }) else { return }
        if transferControls[id]?.record != nil { finishPartial(jobs[index], state: .skipped); return }
        jobs[index].state = .skipped
        jobs[index].message = L10n.tr("Existing destination kept.")
        removeActivity(id)
        access.removeValue(forKey: id)
    }

    private func register(_ job: SFTPTransferJob) {
        registeredIDs.insert(job.id)
        registry.register(id: job.id, session: job.session, cancellationID: job.batchID, terminalExit: { [weak self] in
            guard let self, let current = self.jobs.first(where: { $0.id == job.id }) else { return }
            if [.paused, .pausing].contains(current.state) || ([.queued, .awaitingOverwrite].contains(current.state) && self.transferControls[job.id]?.record != nil) { self.cancel(job.id) }
        }, cancel: { [weak self] in
            if let id = job.batchID { self?.cancelBatch(id) } else { self?.cancel(job.id) }
        })
    }

    func cancel(_ id: UUID) { cancel(ids: [id]) }

    func cancel(sessionID: UUID) {
        for batch in batches where batch.sessionID == sessionID && batch.scanState.isActive { cancelBatch(batch.id) }
        cancel(ids: Set(jobs(for: sessionID).filter({ $0.state.isActive }).map(\.id)))
    }

    func retry(_ id: UUID, session: SSHSession) {
        guard session.acceptsNewOperations,
              let index = jobs.firstIndex(where: { $0.id == id && $0.session.id == session.id }),
              jobs[index].canRetry,
              admissionActiveCount < Self.activeLimit else { return }
        if let id = jobs[index].batchID, let batchIndex = batches.firstIndex(where: { $0.id == id }) {
            batches[batchIndex].policy = .ask
        }
        jobs[index].session = session
        jobs[index].state = .queued
        jobs[index].attempt = UUID()
        jobs[index].overwrite = jobs[index].retryOverwritePolicy // Ordinary retries require fresh consent; sync snapshots revalidate.
        jobs[index].metrics = SFTPTransferMetrics()
        jobs[index].progress = nil
        jobs[index].partialBytes = 0; jobs[index].partialPath = nil
        jobs[index].conflictDetails = nil
        jobs[index].message = nil
        register(jobs[index])
        pump()
    }

    func replace(_ id: UUID, session: SSHSession) {
        guard session.acceptsNewOperations,
              let index = jobs.firstIndex(where: { $0.id == id && $0.session.id == session.id }),
              jobs[index].state == .awaitingOverwrite else { return }
        jobs[index].session = session
        jobs[index].metrics = SFTPTransferMetrics()
        jobs[index].progress = nil
        jobs[index].overwrite = .replace
        jobs[index].state = .queued
        jobs[index].attempt = UUID()
        pump()
    }

    func clearFinished(sessionID: UUID? = nil) {
        let removable = Set(batches.filter { batch in
            (sessionID == nil || batch.sessionID == sessionID) && !batch.scanState.isActive &&
            !jobs(in: batch.id).contains { $0.protectsHistory }
        }.map(\.id))
        jobs.removeAll { job in
            (sessionID == nil || job.session.id == sessionID) &&
            (job.batchID.map { removable.contains($0) } ?? !job.protectsHistory)
        }
        batches.removeAll { removable.contains($0.id) }
    }

    func acknowledgeUncertain(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id && $0.state == .uncertain }) else { return }
        if jobs[index].batchID == nil { jobs.remove(at: index) } else {
            jobs[index].state = .verified
            jobs[index].message = L10n.tr("Destination checked. This record was acknowledged without retrying or modifying the file.")
        }
    }

    /// Compute reclamation before admission, so a rejected plan cannot mutate history.
    private func oldHistoryIDs() -> Set<UUID> {
        let groups = Dictionary(grouping: jobs, by: { $0.batchID ?? $0.id })
        let scanning = Set(batches.filter { $0.scanState.isActive }.map(\.id))
        var remaining = jobs.filter { !$0.state.isActive }.count
        var removed = Set<UUID>(), visited = Set<UUID>()
        for job in jobs where remaining >= 200 {
            let groupID = job.batchID ?? job.id
            guard visited.insert(groupID).inserted, !scanning.contains(groupID),
                  let group = groups[groupID], !group.contains(where: { $0.protectsHistory }) else { continue }
            removed.formUnion(group.map(\.id))
            remaining -= group.count
        }
        return removed
    }

    private func clearOldHistory() {
        let removed = oldHistoryIDs()
        let removedBatches = Set(jobs.filter { removed.contains($0.id) }.compactMap(\.batchID))
        jobs.removeAll { removed.contains($0.id) }
        batches.removeAll { removedBatches.contains($0.id) }
    }

    private func nextQueuedIndex() -> Int? {
        let records = jobs
        let completed = Set(records.filter { $0.state == .completed || $0.state == .verified }.map(\.id))
        let unfinishedCopies = Set(records.filter { $0.synchronization != nil && $0.synchronization?.item.action != .delete &&
            $0.state != .completed && $0.state != .verified }.compactMap(\.batchID))
        let queued = records.indices.filter { index in
            guard records[index].state == .queued else { return false }
            if records[index].synchronization?.item.action == .delete {
                guard let batchID = records[index].batchID, !unfinishedCopies.contains(batchID) else { return false }
            }
            guard let id = records[index].dependencyID else { return true }
            return completed.contains(id)
        }
        var sessions: [UUID] = []
        for index in records.indices where !sessions.contains(records[index].session.id) { sessions.append(records[index].session.id) }
        guard !sessions.isEmpty else { return nil }
        let next = lastScheduledSession.flatMap { sessions.firstIndex(of: $0) }.map { ($0 + 1) % sessions.count } ?? 0
        for offset in 0..<sessions.count {
            let sessionID = sessions[(next + offset) % sessions.count]
            if let index = queued.first(where: { records[$0].session.id == sessionID }) { return index }
        }
        return nil
    }

    private func pump() {
        guard !suspendsPump else { return }
        while tasks.count < concurrency, let id = jobs.first(where: { pendingCleanups[$0.id] != nil })?.id,
              let cleanup = pendingCleanups.removeValue(forKey: id) {
            startPartialCleanup(cleanup)
        }
        defer {
            let active = Set(scanTasks.keys).union(jobs.filter { $0.state.isActive }.compactMap(\.batchID))
            droppedAccess = droppedAccess.filter { active.contains($0.key) }
        }
        let failedCopies = Set(jobs.filter { $0.synchronization != nil && $0.synchronization?.item.action != .delete &&
            !$0.state.isActive && $0.state != .completed && $0.state != .verified }.compactMap(\.batchID))
        var states = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0.state) })
        for index in jobs.indices where jobs[index].state == .queued {
            if jobs[index].synchronization?.item.action == .delete,
               let batchID = jobs[index].batchID, failedCopies.contains(batchID) {
                jobs[index].state = .failed
                states[jobs[index].id] = .failed
                jobs[index].message = L10n.tr("A synchronization copy did not complete. Mirror deletions were not started.")
                removeActivity(jobs[index].id)
                continue
            }
            if let id = jobs[index].dependencyID,
               let parent = states[id],
               !parent.isActive && parent != .completed && parent != .verified {
                jobs[index].state = .failed
                states[jobs[index].id] = .failed
                jobs[index].message = L10n.tr("Required earlier operation did not complete. Resolve its result before retrying.")
                removeActivity(jobs[index].id)
            }
        }
        while tasks.count < concurrency, let index = nextQueuedIndex() {
            lastScheduledSession = jobs[index].session.id
            if access[jobs[index].id] == nil, let url = jobs[index].accessURL { access[jobs[index].id] = SFTPScopedAccess(url) }
            jobs[index].state = .running
            let job = jobs[index]
            let connect = connect
            let throttle = SFTPProgressThrottle()
            let control = transferControls[job.id] ?? SFTPTransferControl()
            transferControls[job.id] = control
            tasks[job.id] = Task { [weak self] in
                let report: @Sendable (SFTPTransferProgress) -> Void = { [weak self] progress in
                    guard throttle.accepts(progress) else { return }
                    Task { @MainActor [weak self] in self?.updateProgress(job, progress) }
                }
                let result = await SFTPTransferExecutor.execute(job, connect: connect, control: control, policy: { [weak self] in
                    self?.batches.first { $0.id == job.batchID }?.policy ?? .ask
                }, pauseAvailability: { [weak self] supported in
                    guard let self, let index = self.jobs.firstIndex(where: { $0.id == job.id && $0.attempt == job.attempt }) else { return }
                    self.jobs[index].supportsPause = supported
                }, progress: report)
                var cleanupFailure = result.cleanupFailure
                let discoveredConflict = result.discoveredConflict
                var state = result.state, message = result.message
                let resumeBlocked = result.resumeBlocked, needsAttention = result.needsAttention
                let forceFromBeginning = result.forceFromBeginning
                guard let self, self.jobs.contains(where: { $0.id == job.id && $0.attempt == job.attempt }) else { return }
                if self.jobs.first(where: { $0.id == job.id })?.state == .cancelling && [.paused, .awaitingOverwrite].contains(state) {
                    if let record = control.record {
                        if let error = await SFTPTransferExecutor.cleanPartial(record, session: job.session, connect: connect, progress: report) {
                            message = error; cleanupFailure = (record, error)
                        } else { message = L10n.tr("Cancelled; partial file removed.") }
                        control.store(nil)
                    } else { message = L10n.tr("Cancelled before writing the target.") }
                    state = .cancelled
                }
                guard let index = self.jobs.firstIndex(where: { $0.id == job.id && $0.attempt == job.attempt }) else { return }
                self.jobs[index].conflictDetails = state == .awaitingOverwrite ? discoveredConflict : nil
                self.jobs[index].message = message
                self.jobs[index].state = state
                self.jobs[index].resumeNeedsAttention = state == .paused && needsAttention
                self.jobs[index].forceFromBeginning = forceFromBeginning
                self.jobs[index].metrics = state == .paused ? SFTPTransferMetrics() : self.jobs[index].metrics
                if state == .paused {
                    self.jobs[index].partialBytes = control.record?.offset ?? 0
                    self.jobs[index].partialPath = control.record?.temporary.displayName
                    self.jobs[index].resumeBlocked = resumeBlocked
                    if let record = control.record { self.jobs[index].progress = .init(bytesTransferred: record.offset, totalBytes: record.source.identity.attributes.size, phase: .transferring) }
                }
                if let (record, error) = cleanupFailure { self.recordCleanupResult(record, error: error, index: index) }
                self.tasks.removeValue(forKey: job.id)
                if cleanupFailure == nil && state != .paused && !(state == .awaitingOverwrite && control.record != nil) { self.access.removeValue(forKey: job.id) }
                if state != .paused && state != .awaitingOverwrite { self.removeActivity(job.id); self.transferControls.removeValue(forKey: job.id) }
                self.pump()
            }
        }
    }

    private func removeActivity(_ id: UUID) {
        registry.remove(id: id)
        registeredIDs.remove(id)
    }

    private func updateProgress(_ job: SFTPTransferJob, _ progress: SFTPTransferProgress) {
        guard let index = jobs.firstIndex(where: { $0.id == job.id && $0.attempt == job.attempt }),
              jobs[index].state == .running || (jobs[index].state == .cancelling && progress.verification?.stage == .cleanup) else { return }
        jobs[index].metrics.record(progress, at: ProcessInfo.processInfo.systemUptime)
        jobs[index].progress = progress
    }

    deinit {
        tasks.values.forEach { $0.cancel() }
        scanTasks.values.forEach { $0.cancel() }
        scanFlushTasks.values.forEach { $0.cancel() }
        let ids = registeredIDs
        let registry = registry
        Task { @MainActor in ids.forEach { registry.remove(id: $0) } }
    }
}
#endif

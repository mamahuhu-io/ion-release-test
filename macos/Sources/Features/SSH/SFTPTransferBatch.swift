#if os(macOS)
import Foundation
import Combine

struct SFTPTransferRequest: Sendable {
    let operation: SFTPTransferJob.Operation
    var accessURL: URL?
    var expectedBytes: UInt64?
    var dependencyID: UUID?
    var recursive: SFTPRecursiveContext?
    var initialState: SFTPTransferJob.State = .queued
    var message: String?
}

struct SFTPTransferBatch: Identifiable, Sendable {
    enum Direction: String, Sendable { case upload = "Upload", download = "Download" }
    enum ConflictPolicy: String, CaseIterable, Sendable {
        case ask = "Ask for each file", skip = "Skip existing files", replace = "Replace existing files"
    }
    let id: UUID
    let sessionID: UUID
    let host: String
    let direction: Direction
    let sourceDirectories: [String]
    let destinationDirectory: String
    var jobIDs: [UUID]
    enum ScanState: String, Sendable {
        case notRequired = "", scanning = "Scanning…", cancelling = "Cancelling scan…"
        case complete = "Scan finished", failed = "Incomplete scan", cancelled = "Scan cancelled"
        var isActive: Bool { self == .scanning || self == .cancelling }
    }
    var scanState: ScanState = .notRequired
    var scanMessage: String?
    let createdAt: Date
    var policy: ConflictPolicy = .ask
    var synchronizationMode: String?
    enum Comparison: String, Sendable {
        case metadata = "Size and modification time"
        case contents = "SHA-256 contents"
    }
    var comparison: Comparison?
}

/// Build once per render; sorting and drawing batches must not rescan the entire queue.
struct SFTPTransferBatchIndex {
    let jobs: [UUID: [SFTPTransferJob]]
    let protectedBatchIDs: Set<UUID>
    init(_ records: [SFTPTransferJob]) {
        var grouped: [UUID: [SFTPTransferJob]] = [:], protected = Set<UUID>()
        for job in records {
            guard let batchID = job.batchID else { continue }
            grouped[batchID, default: []].append(job)
            if job.protectsHistory { protected.insert(batchID) }
        }
        jobs = grouped; protectedBatchIDs = protected
    }
}

/// File results remain authoritative even when all byte counters reach their totals.
struct SFTPBatchSummary {
    let count: Int
    let completed: Int
    let failed: Int
    let cancelled: Int
    let skipped: Int
    let unchanged: Int
    let kept: Int
    let preparing: Int
    let transferring: Int
    let verifying: Int
    let committing: Int
    let added: Int
    let updated: Int
    let deleted: Int
    let verified: Int
    let cleanupPending: Int
    let uncertain: Int
    let active: Int
    let paused: Int
    let conflicts: Int
    let transferredBytes: UInt64
    let totalBytes: UInt64?

    init(_ jobs: [SFTPTransferJob]) {
        count = jobs.count
        var completed = 0, failed = 0, cancelled = 0, unchanged = 0
        var kept = 0, skipped = 0, preparing = 0, transferring = 0
        var verifying = 0, committing = 0, added = 0, updated = 0
        var deleted = 0, verified = 0, cleanupPending = 0, uncertain = 0
        var active = 0, paused = 0, conflicts = 0
        var transferred: UInt64 = 0, total: UInt64 = 0
        var known = true
        for job in jobs {
            if job.state == .completed { completed += 1 }
            if job.state == .failed { failed += 1 }
            if job.state == .cancelled { cancelled += 1 }
            if job.isUnchanged { unchanged += 1 }
            if job.isKept { kept += 1 }
            if job.state == .skipped && !job.isNonExecutingKeep { skipped += 1 }
            if job.state == .running && job.progress == nil { preparing += 1 }
            if job.state == .running && job.progress?.phase == .transferring { transferring += 1 }
            if job.state == .running && job.progress?.phase == .verifying { verifying += 1 }
            if job.state == .running && (job.progress?.phase == .committing || job.progress?.phase == .completed) { committing += 1 }
            if job.state == .completed && job.synchronizationAction == .add { added += 1 }
            if job.state == .completed && job.synchronizationAction == .update { updated += 1 }
            if job.state == .completed && job.synchronizationAction == .delete { deleted += 1 }
            if job.state == .verified { verified += 1 }
            if job.cleanupNeedsAttention { cleanupPending += 1 }
            if job.state == .uncertain { uncertain += 1 }
            if job.state.isActive { active += 1 }
            if job.state == .paused { paused += 1 }
            if job.state == .awaitingOverwrite { conflicts += 1 }

            // Preview reports (Keep/Skip) are results, not payload to transfer.
            // A skipped transfer also contributes no remaining byte work.
            if case .scanReport = job.operation { continue }
            if job.state == .skipped { continue }
            let size = job.progress?.totalBytes ?? job.expectedBytes
            guard let size else { known = false; continue }
            let bytes = job.state == .completed ? size : min(job.progress?.bytesTransferred ?? 0, size)
            let nextTotal = total.addingReportingOverflow(size)
            let nextTransferred = transferred.addingReportingOverflow(bytes)
            if nextTotal.overflow || nextTransferred.overflow { known = false; continue }
            total = nextTotal.partialValue
            transferred = nextTransferred.partialValue
        }
        self.completed = completed
        self.failed = failed
        self.cancelled = cancelled
        self.unchanged = unchanged
        self.kept = kept
        self.skipped = skipped
        self.preparing = preparing
        self.transferring = transferring
        self.verifying = verifying
        self.committing = committing
        self.added = added
        self.updated = updated
        self.deleted = deleted
        self.verified = verified
        self.cleanupPending = cleanupPending
        self.uncertain = uncertain
        self.active = active
        self.paused = paused
        self.conflicts = conflicts
        transferredBytes = transferred
        totalBytes = known ? total : nil
    }
    var isFinishedSuccessfully: Bool {
        count > 0 && completed + skipped + unchanged + kept + verified == count && cleanupPending == 0
    }
    static func visibleJobs(_ jobs: [SFTPTransferJob], showUnchanged: Bool = false) -> [SFTPTransferJob] {
        jobs.filter { showUnchanged || !$0.isNonExecutingKeep }
    }
    static func fileJobs(_ jobs: [SFTPTransferJob]) -> [SFTPTransferJob] {
        jobs.filter { !$0.isSkippedSynchronizationReport }
    }
    var synchronizationText: String {
        var parts = [L10n.tr("\(count) items")]
        let results = [(added, "added"), (updated, "updated"), (deleted, "deleted"),
                       (completed - added - updated - deleted, "completed"), (unchanged, "unchanged"), (kept, "kept"),
                       (active - paused, "active"), (failed, "failed"), (cancelled, "cancelled"),
                       (skipped, "skipped"), (cleanupPending, L10n.tr("cleanup needed")), (uncertain, L10n.tr("to verify")), (verified, "verified")]
        for (count, label) in results where count > 0 { parts.append("\(count) \(L10n.string(label))") }
        if paused > 0 { parts.append(L10n.tr("\(paused) paused")) }
        return parts.joined(separator: " · ")
    }
    var phaseDescription: String? {
        let phases = [(preparing, "preparing"), (transferring, "transferring"), (verifying, "verifying"), (committing, "finalizing")]
            .filter { $0.0 > 0 }.map { "\($0.0) \(L10n.string($0.1))" }
        return phases.isEmpty ? nil : phases.joined(separator: " · ")
    }
    var text: String { synchronizationText }
}
/// Shared by a tab's titlebar and transfer window; focus changes do not change membership.
@MainActor
final class SFTPTabTransferScope: ObservableObject {
    let id = UUID()
    @Published var surfaceIDs: Set<UUID> = []
}

/// The titlebar summarizes every split in the selected tab, including older SSH connections.
struct SFTPToolbarPresentation {
    let sessionIDs: Set<UUID>
    let panelVisible: Bool
    let summary: SFTPTransferMenuSummary
    let canOpenFiles: Bool
    var canToggleFiles: Bool { panelVisible || canOpenFiles }

    static func ownedSessionIDs(surfaceID: UUID?, sessions: [UUID: SSHSession], jobs: [SFTPTransferJob]) -> Set<UUID> {
        ownedSessionIDs(surfaceIDs: Set(surfaceID.map { [$0] } ?? []), sessions: sessions, jobs: jobs)
    }

    static func ownedSessionIDs(surfaceIDs: Set<UUID>, sessions: [UUID: SSHSession], jobs: [SFTPTransferJob]) -> Set<UUID> {
        Set(sessions.values.filter { $0.surfaceID.map { surfaceIDs.contains($0) } ?? false }.map(\.id))
            .union(jobs.filter { $0.session.surfaceID.map { surfaceIDs.contains($0) } ?? false }.map { $0.session.id })
    }

    init(surfaceIDs: Set<UUID>, sessions: [UUID: SSHSession],
         jobs: [SFTPTransferJob], batches: [SFTPTransferBatch], panelVisible: Bool, selectedSurfaceID: UUID? = nil) {
        let ownedIDs = Self.ownedSessionIDs(surfaceIDs: surfaceIDs, sessions: sessions, jobs: jobs)
        sessionIDs = ownedIDs
        self.panelVisible = panelVisible
        canOpenFiles = sessions.values.contains {
            guard let surfaceID = $0.surfaceID else { return false }
            return (selectedSurfaceID.map { $0 == surfaceID } ?? surfaceIDs.contains(surfaceID)) && $0.acceptsNewOperations
        }
        summary = SFTPTransferMenuSummary(jobs: jobs.filter { ownedIDs.contains($0.session.id) },
                                          batches: batches.filter { ownedIDs.contains($0.sessionID) })
    }

    var badgeCount: Int { summary.activeCount + summary.scanningCount }
    var showsTransfers: Bool { badgeCount > 0 || summary.attentionCount > 0 }
    var badgeText: String { badgeCount == 0 ? "" : badgeCount > 99 ? "99+" : String(badgeCount) }
    var transferTitle: String { L10n.tr("This tab's transfers · ") + summary.text }
}

/// History never holds terminal chrome open; unresolved results remain visible in the global menu.
struct SFTPTransferMenuSummary: Equatable {
    let activeCount: Int
    let pausedCount: Int
    let scanningCount: Int
    let attentionCount: Int
    let finishedCount: Int
    init(jobs: [SFTPTransferJob], batches: [SFTPTransferBatch]) {
        activeCount = jobs.filter { $0.state.isActive }.count
        pausedCount = jobs.filter { $0.state == .paused }.count
        finishedCount = jobs.filter { !$0.state.isActive }.count
        scanningCount = batches.filter { $0.scanState.isActive }.count
        let attention = jobs.filter { [.failed, .uncertain, .awaitingOverwrite].contains($0.state) || $0.resumeNeedsAttention || $0.cleanupNeedsAttention }
        let reportedBatches = Set(attention.compactMap(\.batchID))
        attentionCount = attention.count + batches.filter { $0.scanState == .failed && !reportedBatches.contains($0.id) }.count
    }
    var text: String {
        if activeCount == 0 && scanningCount == 0 && attentionCount == 0 {
            return finishedCount == 0 ? L10n.tr("No file tasks") : L10n.tr("\(finishedCount) finished")
        }
        var parts = [L10n.tr("\(activeCount - pausedCount) active")]
        if pausedCount > 0 { parts.append(L10n.tr("\(pausedCount) paused")) }
        if scanningCount > 0 { parts.append(L10n.tr("\(scanningCount) scanning")) }
        if attentionCount > 0 { parts.append(L10n.tr("\(attentionCount) need attention")) }
        return parts.joined(separator: " · ")
    }
    var menuTitle: String {
        if attentionCount > 0 { return L10n.tr("Transfers ⚠︎ \(attentionCount)") }
        let active = activeCount + scanningCount
        return active > 0 ? L10n.tr("Transfers (\(active))") : L10n.tr("Transfers")
    }
    var status: String {
        if activeCount == 0 && scanningCount == 0 { return L10n.tr("No active transfers") }
        return L10n.tr("\(activeCount - pausedCount) active · \(scanningCount) scanning") + (pausedCount > 0 ? L10n.tr(" · \(pausedCount) paused") : "")
    }
}
#endif

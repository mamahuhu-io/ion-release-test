#if os(macOS)
import Foundation

/// Metadata is a discovery-time aid, not proof of identical contents or permission to overwrite.
struct SFTPConflictDetails: Sendable {
    let source: SFTPAttributes?
    let target: SFTPAttributes
    var allowsReplacement: Bool {
        (source?.permissions == nil || source?.isRegularFile == true) &&
        (target.permissions == nil || target.isRegularFile)
    }
}

/// Shared by every presentation of one queue. Deferring never resolves or cancels a task.
@MainActor
final class SFTPConflictDecisions {
    enum Choice { case replace, skip, later }
    private weak var queue: SFTPTransferQueue?
    private var deferredBatches: Set<UUID> = []
    private var deferredAttempts: Set<UUID> = []
    init(queue: SFTPTransferQueue) { self.queue = queue }

    func waiting(in sessions: Set<UUID>? = nil) -> [SFTPTransferJob] {
        queue?.jobs.filter { $0.state == .awaitingOverwrite && $0.synchronization == nil &&
            (sessions == nil || sessions!.contains($0.session.id)) } ?? []
    }
    func next(in sessions: Set<UUID>? = nil, automatically: Bool = true) -> SFTPTransferJob? {
        waiting(in: sessions).first { job in
            !automatically || (!deferredAttempts.contains(job.attempt) && !(job.batchID.map { deferredBatches.contains($0) } ?? false))
        }
    }
    func canApplyToBatch(_ job: SFTPTransferJob) -> Bool {
        job.batchID != nil && job.synchronization == nil && job.partialPath == nil
    }
    func isCurrent(_ job: SFTPTransferJob) -> Bool {
        waiting().contains { $0.id == job.id && $0.attempt == job.attempt }
    }
    func deferPresentation(_ job: SFTPTransferJob) {
        deferredAttempts.formIntersection(Set(queue?.jobs.map(\.attempt) ?? []))
        deferredBatches.formIntersection(Set(queue?.batches.map(\.id) ?? []))
        if let id = job.batchID { deferredBatches.insert(id) } else { deferredAttempts.insert(job.attempt) }
    }
    func activate(in sessions: Set<UUID>? = nil) {
        for job in waiting(in: sessions) {
            deferredAttempts.remove(job.attempt)
            if let id = job.batchID { deferredBatches.remove(id) }
        }
    }
    @discardableResult
    func choose(_ choice: Choice, for job: SFTPTransferJob, applyToBatch: Bool) -> Bool {
        guard let queue, isCurrent(job) else { return false }
        if case .later = choice { deferPresentation(job); return true }
        if case .replace = choice {
            guard job.session.acceptsNewOperations, job.conflictDetails?.allowsReplacement != false else { return false }
        }
        if applyToBatch, canApplyToBatch(job), job.session.acceptsNewOperations, let batch = job.batchID {
            queue.setPolicy(choice == .replace ? .replace : .skip, batchID: batch, session: job.session)
        } else if case .replace = choice { queue.replace(job.id, session: job.session) } else { queue.skip(job.id) }
        return true
    }
}
#endif

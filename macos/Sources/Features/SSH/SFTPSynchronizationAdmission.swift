#if os(macOS)
import Foundation

/// Builds a reviewed plan atomically, without mutating queue state or starting work.
enum SFTPSynchronizationAdmission {
    static func jobs(for plan: SFTPSyncPlan, batchID: UUID) throws -> [SFTPTransferJob] {
        var accepted: [SFTPTransferJob] = []
        var directories: [String: UUID] = [:]
        let ordered = plan.items.filter { $0.action != .delete } + plan.items.filter { $0.action == .delete }.sorted {
            $0.components.count == $1.components.count ? $0.relativePath < $1.relativePath : $0.components.count > $1.components.count
        }
        var previousDeletion: UUID?
        for item in ordered {
            let local = try SFTPLocalPath(root: plan.localRoot, components: item.components)
            let remote = try item.components.reduce(plan.remoteRoot) { try $0.appending(component: Data($1.utf8)) }
            let source = plan.direction == .upload ? item.local : item.remote
            let target = plan.direction == .upload ? item.remote : item.local
            let operation: SFTPTransferJob.Operation
            if !item.transfers { operation = .scanReport(remote, local.url) } else if item.action == .delete {
                operation = plan.direction == .upload ? .delete(remote, directory: target?.attributes.isDirectory == true)
                    : .syncDeleteLocal(remote, local, directory: target?.attributes.isDirectory == true)
            } else if source?.attributes.isDirectory == true {
                operation = plan.direction == .upload ? .ensureRemoteDirectory(remote) : .ensureLocalDirectory(remote, local)
            } else { operation = plan.direction == .upload ? .upload(local.url, remote) : .download(remote, local.url) }
            let parent = item.components.dropLast().joined(separator: "/")
            var anchored = local
            anchored.preservesModificationTime = true
            anchored.synchronization = SFTPSyncGuard(localRoot: plan.localRoot, remoteRoot: plan.remoteRoot,
                item: item, localRootSnapshot: plan.localRootSnapshot, remoteRootSnapshot: plan.remoteRootSnapshot)
            if plan.direction == .upload { anchored.identity = item.local?.identity }
            let context = SFTPRecursiveContext(local: anchored, remoteRoot: plan.remoteRoot, sourceAttributes: source?.attributes)
            var job = SFTPTransferJob(id: UUID(), session: plan.session, operation: operation,
                                     accessURL: plan.localRoot, batchID: batchID, expectedBytes: source?.attributes.isRegularFile == true ? source?.attributes.size : 0,
                                     dependencyID: item.action == .delete ? previousDeletion : directories[parent], recursive: item.transfers && !(item.action == .delete && plan.direction == .download) ? context : nil,
                                     synchronization: item.transfers ? anchored.synchronization : nil,
                                     synchronizationAction: item.action,
                                     synchronizationReportKind: item.reportKind,
                                     synchronizationRelativePath: item.relativePath,
                                     state: item.transfers ? .queued : .skipped, message: item.reason)
            if target?.attributes.isRegularFile == true { job.overwrite = .replace }
            if item.transfers && source?.attributes.isDirectory == true { directories[item.relativePath] = job.id }
            if item.action == .delete { previousDeletion = job.id }
            accepted.append(job)
        }
        return accepted
    }
}
#endif

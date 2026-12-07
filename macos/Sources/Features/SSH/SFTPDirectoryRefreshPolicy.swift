#if os(macOS)
import Foundation

struct SFTPDirectoryRefreshPolicy {
    struct Change {
        var directories: Set<SFTPPath> = []
        var settledDirectories: Set<SFTPPath> = []
    }
    private struct Snapshot {
        let attempt: UUID
        let state: SFTPTransferJob.State
    }
    private var previous: [UUID: Snapshot] = [:]
    private var touchedGroups: [UUID: Set<SFTPPath>] = [:]
    private var initialized = false

    mutating func observe(jobs: [SFTPTransferJob], batches: [SFTPTransferBatch], sessionID: UUID) -> Change {
        let owned = jobs.filter { $0.session.id == sessionID }
        defer {
            previous = Dictionary(uniqueKeysWithValues: owned.map { ($0.id, Snapshot(attempt: $0.attempt, state: $0.state)) })
            initialized = true
        }
        guard initialized else { return Change() }
        var change = Change()
        for job in owned where [.completed, .failed, .cancelled, .uncertain].contains(job.state) {
            let old = previous[job.id]
            guard old?.attempt != job.attempt || old?.state != job.state else { continue }
            let directories = Set(job.operation.affectedRemoteDirectories)
            guard !directories.isEmpty else { continue }
            change.directories.formUnion(directories)
            touchedGroups[job.batchID ?? job.id, default: []].formUnion(directories)
        }
        var active = Set(owned.filter { $0.state.isActive }.map { $0.batchID ?? $0.id })
        active.formUnion(batches.filter { $0.sessionID == sessionID && $0.scanState.isActive }.map(\.id))
        for id in Array(touchedGroups.keys) where !active.contains(id) {
            change.settledDirectories.formUnion(touchedGroups.removeValue(forKey: id) ?? [])
        }
        return change
    }
}

extension SFTPTransferJob.Operation {
    var affectedRemoteDirectories: [SFTPPath] {
        switch self {
        case .upload(_, let path), .createDirectory(let path), .ensureRemoteDirectory(let path), .delete(let path, _):
            return path.parentDirectory.map { [$0] } ?? []
        case .rename(let source, let target):
            return [source.parentDirectory, target.parentDirectory].compactMap { $0 }
        case .download, .ensureLocalDirectory, .scanReport, .syncDeleteLocal: return []
        }
    }
}

extension SFTPPath {
    var parentDirectory: SFTPPath? {
        var value = bytes
        while value.count > 1 && value.last == 47 { value.removeLast() }
        guard let slash = value.lastIndex(of: 47) else { return nil }
        return try? SFTPPath(bytes: slash == value.startIndex ? Data([47]) : Data(value[..<slash]))
    }
}
#endif

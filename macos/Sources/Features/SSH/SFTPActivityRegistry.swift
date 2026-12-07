#if os(macOS)
import Foundation

/// Shared close policy independent of the browser's visibility or window ownership.
@MainActor
final class SFTPActivityRegistry {
    static let shared = SFTPActivityRegistry()
    private struct Activity {
        let sessionID: UUID
        let surfaceID: UUID?
        let cancellationID: UUID
        let terminalExit: (() -> Void)?
        let cancel: () -> Void
    }
    private var activities: [UUID: Activity] = [:]

    var hasActivities: Bool { !activities.isEmpty }
    func hasActivity(sessionID: UUID) -> Bool { activities.values.contains { $0.sessionID == sessionID } }
    func hasActivity(surfaceID: UUID) -> Bool { activities.values.contains { $0.surfaceID == surfaceID } }
    func register(id: UUID, session: SSHSession, cancellationID: UUID? = nil, terminalExit: (() -> Void)? = nil, cancel: @escaping () -> Void) {
        activities[id] = Activity(sessionID: session.id, surfaceID: session.surfaceID, cancellationID: cancellationID ?? id, terminalExit: terminalExit, cancel: cancel)
    }
    func remove(id: UUID) { activities.removeValue(forKey: id) }
    func terminalExited(sessionID: UUID) {
        let hooks = activities.values.filter { $0.sessionID == sessionID }.compactMap(\.terminalExit)
        hooks.forEach { $0() }
    }
    func cancel(sessionID: UUID) {
        let owned = activities.filter { $0.value.sessionID == sessionID }
        var cancelled: Set<UUID> = []
        for activity in owned.values where cancelled.insert(activity.cancellationID).inserted { activity.cancel() }
        // Session release has already been authorized, or its connection was lost.
        // Do not prompt again during automatic termination after the last window closes.
        owned.keys.forEach { activities.removeValue(forKey: $0) }
    }
}
#endif

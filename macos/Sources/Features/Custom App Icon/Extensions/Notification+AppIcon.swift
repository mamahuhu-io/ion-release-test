import AppKit

extension Notification.Name {
    /// Distributed Notification for DockTilePlugin to update icon
    ///
    /// Ion -> DockTilePlugin
    static let ghosttyIconDidChange = Notification.Name("io.mamahuhu.ion.iconDidChange")
}

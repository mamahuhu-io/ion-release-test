import Foundation
import AppKit

class ServiceProvider: NSObject {
    static private let errorNoString = NSString(string: L10n.tr("Could not load any text from the clipboard."))

    /// The target for an open operation
    private enum OpenTarget {
        case tab
        case window
    }

    @objc func openTab(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        openTerminal(from: pasteboard, target: .tab, error: error)
    }

    @objc func openWindow(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        openTerminal(from: pasteboard, target: .window, error: error)
    }

    private func openTerminal(
        from pasteboard: NSPasteboard,
        target: OpenTarget,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }

        guard let pathURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            error.pointee = Self.errorNoString
            return
        }

        // Keep the incoming order as we deduplicate. File paths are truncated
        // to their directories because that's the only thing we can open.
        var seenDirectories: Set<URL> = []
        let directoryURLs = pathURLs
            .map { url -> URL in
                /// We check file system resources here because
                /// NSURL doesn't append `/` when reading string contents from pasteboard
                ///     ```
                ///     NSURL(pasteboardPropertyList: "/System/Library".propertyList(), ofType: .fileURL)?.hasDirectoryPath
                ///     ```
                let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? url.hasDirectoryPath
                return isDirectory ? url : url.deletingLastPathComponent()
            }
            .filter { seenDirectories.insert($0).inserted }

        guard !directoryURLs.isEmpty else {
            error.pointee = Self.errorNoString
            return
        }

        delegate.openTerminalService(directories: directoryURLs, inTabs: target == .tab)
    }
}

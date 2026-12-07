#if os(macOS)
import AppKit
import Foundation

/// Read the entire native drop as file URLs, rejecting mixed payloads instead of silently accepting a subset.
enum SFTPDropPasteboard {
    static func canRead(_ pasteboard: NSPasteboard) -> Bool {
        guard let items = pasteboard.pasteboardItems else { return false }
        return supportsFileURLs(items.map { $0.string(forType: .fileURL) })
    }
    static func supportsFileURLs(_ values: [String?]) -> Bool {
        guard !values.isEmpty, values.count <= SFTPDirectoryScanner.Limits().items else { return false }
        return values.allSatisfy { value in
            guard let value, let url = URL(string: value) else { return false }
            return url.isFileURL && (url.host == nil || url.host == "" || url.host == "localhost")
        }
    }
    static func read(_ pasteboard: NSPasteboard) throws -> [URL] {
        guard canRead(pasteboard),
              let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              urls.count == pasteboard.pasteboardItems?.count else {
            throw SFTPError.localIO(L10n.tr("Could not read all dropped items as local files. Try the Upload… button."))
        }
        try SFTPDroppedUpload.validateURLs(urls)
        return urls
    }
}

/// Keep the original URL objects and their sandbox grants through confirmation, scanning and queued transfers.
final class SFTPDropAccess: @unchecked Sendable {
    private let scoped: [URL]
    init(_ urls: [URL]) { scoped = urls.filter { $0.startAccessingSecurityScopedResource() } }
    deinit { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
}

struct SFTPDroppedUpload: Identifiable, Sendable {
    let id = UUID()
    let session: SSHSession
    let directory: SFTPPath
    let sources: [URL]
    let fileCount: Int
    let folderCount: Int
    let linkCount: Int
    let mergedCount: Int
    let access: SFTPDropAccess

    static func validateURLs(_ urls: [URL]) throws {
        let limits = SFTPDirectoryScanner.Limits()
        guard !urls.isEmpty, urls.count <= limits.items,
              urls.reduce(0, { $0 + $1.path.utf8.count }) <= limits.pathBytes else {
            throw SFTPError.localIO(L10n.tr("Too many dropped items or paths. Drop a smaller selection. Nothing was accepted."))
        }
        guard urls.allSatisfy({ $0.isFileURL && ($0.host == nil || $0.host == "" || $0.host == "localhost") &&
            $0.path.hasPrefix("/") && SFTPLocalPath.validComponent($0.lastPathComponent) }) else {
            throw SFTPError.localIO(L10n.tr("Only files and folders saved on this Mac are supported. Save the items locally before dropping them."))
        }
    }

    static func prepare(_ urls: [URL], session: SSHSession, directory: SFTPPath, access: SFTPDropAccess) throws -> Self {
        try validateURLs(urls)
        var seen = Set<String>(), directories: [String] = []
        var sources: [URL] = [], files = 0, folders = 0, links = 0
        // Sort ancestors before descendants without resolving symlinks or discarding security-scoped URL objects.
        let sorted = urls.sorted { $0.standardizedFileURL.path < $1.standardizedFileURL.path }
        for url in sorted {
            try Task.checkCancellation()
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted, !directories.contains(where: { path.hasPrefix($0 + "/") }) else { continue }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { links += 1 } else if values.isDirectory == true {
                guard FileManager.default.isReadableFile(atPath: url.path) else { throw SFTPError.localIO(L10n.tr("A dropped folder is not readable. Nothing was accepted.")) }
                folders += 1; directories.append(path)
            } else if values.isRegularFile == true && FileManager.default.isReadableFile(atPath: url.path) { files += 1 } else {
                throw SFTPError.localIO(L10n.tr("A dropped item is not a readable file or folder. Nothing was accepted."))
            }
            sources.append(url)
        }
        var names = Set<String>()
        for url in sources {
            let name = url.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
            guard names.insert(name).inserted else {
                throw SFTPError.localIO(L10n.tr("Some dropped items would use the same name on the server. Rename them or upload separately. Nothing was accepted."))
            }
        }
        guard files + folders > 0 else { throw SFTPError.localIO(L10n.tr("Only symbolic links were dropped. Symbolic links are skipped; nothing was accepted.")) }
        return Self(session: session, directory: directory, sources: sources, fileCount: files, folderCount: folders,
                    linkCount: links, mergedCount: urls.count - sources.count, access: access)
    }
}
#endif

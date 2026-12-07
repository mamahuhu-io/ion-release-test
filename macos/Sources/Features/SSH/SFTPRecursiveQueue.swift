#if os(macOS)
import Foundation

extension SFTPTransferQueue {
    @discardableResult
    func uploadRecursively(_ urls: [URL], directory: SFTPPath, session: SSHSession,
                           limits: SFTPDirectoryScanner.Limits = .init()) throws -> UUID {
        guard !urls.isEmpty, urls.count <= limits.items, urls.reduce(0, { $0 + $1.path.utf8.count }) <= limits.pathBytes else { throw SFTPError.invalidPath }
        return try beginScan(session: session, direction: .upload,
                             sources: urls.map(\.path), destination: directory.displayName) { emit in
            try await SFTPDirectoryScanner(limits: limits).upload(urls, directory: directory, emit: emit)
        }
    }

    @discardableResult
    func downloadRecursively(_ entries: [SFTPEntry], directory: SFTPPath, folder: URL, session: SSHSession,
                             limits: SFTPDirectoryScanner.Limits = .init()) throws -> UUID {
        guard !entries.isEmpty, entries.count <= limits.items else { throw SFTPError.invalidPath }
        let connect = recursiveConnect
        return try beginScan(session: session, direction: .download,
                             sources: [directory.displayName], destination: folder.path) { emit in
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let client = try await connect(session)
            do {
                try await SFTPDirectoryScanner(limits: limits).download(entries, directory: directory, folder: folder, client: client, emit: emit)
                await client.close()
            } catch { await client.close(); throw error }
        }
    }
}
#endif

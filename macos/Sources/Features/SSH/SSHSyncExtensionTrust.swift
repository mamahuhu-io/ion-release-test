import Foundation
import Security

struct SSHSyncExtensionIdentity: Codable, Equatable, Sendable {
    let path: String
    let resolved: String
    let digest: String
}

enum SSHSyncExtensionTrust {
    /// App wrappers seal a standalone helper, which still uses the same v1 protocol.
    /// Never assess an unrelated enclosing app as a substitute for the selected code.
    private static func location(_ original: URL) throws -> (executable: URL, app: URL?) {
        let source = original.resolvingSymlinksInPath()
        guard source.pathExtension == "app" else { return (source, nil) }
        guard try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              let files = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey]) else { throw SSHSyncExtensionError.unavailable }
        var size = 0, count = 0
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
            size += values.fileSize ?? 0; count += 1
            guard values.isSymbolicLink != true, size <= 64 * 1024 * 1024, count <= 1024 else { throw SSHSyncExtensionError.unavailable }
        }
        let plist = source.appendingPathComponent("Contents/Info.plist")
        guard try plist.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max <= 16 * 1024,
              let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any],
              info["CFBundlePackageType"] as? String == "APPL", let relative = info["IonSyncExecutable"] as? String,
              relative.range(of: "^Contents/Helpers/[A-Za-z0-9_.-]{1,128}$", options: .regularExpression) != nil else { throw SSHSyncExtensionError.invalid }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(source as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures), nil) == errSecSuccess else { throw SSHSyncExtensionError.changed }
        return (source.appendingPathComponent(relative), source)
    }

    static func inspect(_ path: String) async throws -> (SSHSyncExtensionIdentity, Data) {
        let task = Task.detached(priority: .utility) { () throws -> (SSHSyncExtensionIdentity, Data) in
            try Task.checkCancellation()
            let original = URL(fileURLWithPath: path), source = try location(original), url = source.executable
            let file: (bytes: Data, digest: String, official: Bool)
            do { file = try ExtensionFileTrust.inspect(url) } catch let error as ExtensionFileError {
                switch error {
                case .unavailable, .signatureUnavailable: throw SSHSyncExtensionError.unavailable
                case .changed: throw SSHSyncExtensionError.changed
                }
            }
            return (.init(path: original.path, resolved: url.path, digest: file.digest), file.bytes)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    static func checkSystemPolicy(_ identity: SSHSyncExtensionIdentity) async throws {
        let source = try location(URL(fileURLWithPath: identity.path))
        guard source.executable.path == identity.resolved else { throw SSHSyncExtensionError.changed }
        let quarantined = ExtensionFileTrust.isQuarantined([source.executable] + [source.app].compactMap { $0 })
        if quarantined {
            do {
                _ = try await SSHSyncExtensionProcess.run(executable: URL(fileURLWithPath: "/usr/sbin/spctl"),
                    arguments: ["--assess", "--type", "execute", source.app?.path ?? identity.resolved], limit: 64 * 1024, timeout: 10)
            } catch is CancellationError { throw CancellationError() } catch { throw SSHSyncExtensionError.systemPolicy }
        }
    }

    static func install(_ bytes: Data, identity: SSHSyncExtensionIdentity, directory: URL) async throws -> URL {
        do { return try await ExtensionFileTrust.install(bytes, digest: identity.digest, directory: directory) } catch is ExtensionFileError {
            throw SSHSyncExtensionError.changed
        }
    }

    static func verify(_ identity: SSHSyncExtensionIdentity, executable: URL) async throws {
        do {
            try ExtensionFileTrust.validateInstalledFile(executable)
            let (original, _) = try await inspect(identity.path)
            guard original == identity else { throw SSHSyncExtensionError.changed }
            try await ExtensionFileTrust.verifyCopy(executable, digest: original.digest)
            try await checkSystemPolicy(identity)
        } catch is CancellationError { throw CancellationError() } catch let error as SSHSyncExtensionError { throw error } catch { throw SSHSyncExtensionError.changed }
    }
}

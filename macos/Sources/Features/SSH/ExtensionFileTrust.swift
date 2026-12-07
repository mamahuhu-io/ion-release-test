import CryptoKit
import Darwin
import Foundation
import Security

enum ExtensionFileError: Error { case unavailable, signatureUnavailable, changed }

/// File mechanisms shared by explicitly trusted extension types. Caller-specific
/// publisher requirements, app layout and persisted identities stay in adapters.
enum ExtensionFileTrust {
    static func inspect(_ url: URL, requirementText: String? = nil) throws -> (bytes: Data, digest: String, official: Bool) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 64 * 1024 * 1024,
              FileManager.default.isExecutableFile(atPath: url.path) else { throw ExtensionFileError.unavailable }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var bytes = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            guard bytes.count + chunk.count <= 64 * 1024 * 1024 else { throw ExtensionFileError.unavailable }
            bytes.append(chunk)
        }
        let magic = Array(bytes.prefix(4)).map(Int.init)
        guard [[0xcf, 0xfa, 0xed, 0xfe], [0xce, 0xfa, 0xed, 0xfe], [0xfe, 0xed, 0xfa, 0xcf],
               [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca], [0xca, 0xfe, 0xba, 0xbf]].contains(magic) else { throw ExtensionFileError.unavailable }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { throw ExtensionFileError.signatureUnavailable }
        let valid = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil)
        guard valid == errSecSuccess || valid == errSecCSUnsigned else { throw ExtensionFileError.changed }
        let official: Bool
        if let requirementText {
            var requirement: SecRequirement?
            let created = SecRequirementCreateWithString(requirementText as CFString, [], &requirement)
            official = created == errSecSuccess && requirement != nil &&
                SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
        } else {
            official = false
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return (bytes, digest, official)
    }

    static func validateInstalledFile(_ executable: URL) throws {
        let directory = try executable.deletingLastPathComponent().resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let file = try executable.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard directory.isDirectory == true, directory.isSymbolicLink == false,
              file.isRegularFile == true, file.isSymbolicLink == false else { throw ExtensionFileError.changed }
    }

    static func install(_ bytes: Data, digest: String, directory: URL) async throws -> URL {
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            guard digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw ExtensionFileError.changed }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink == false else { throw ExtensionFileError.changed }
            let executable = directory.appendingPathComponent(digest)
            if (try? FileManager.default.attributesOfItem(atPath: executable.path)) != nil {
                try validateInstalledFile(executable)
            }
            try bytes.write(to: executable, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: executable.path)
            try Task.checkCancellation()
            return executable
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    static func verifyCopy(_ executable: URL, digest: String, official: Bool = false, requirementText: String? = nil) async throws {
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            try validateInstalledFile(executable)
            let copy = try inspect(executable, requirementText: requirementText)
            guard copy.digest == digest, copy.official == official else { throw ExtensionFileError.changed }
        }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    static func isQuarantined(_ urls: [URL]) -> Bool {
        urls.contains { url in
            url.path.withCString { path in
                "com.apple.quarantine".withCString { name in getxattr(path, name, nil, 0, 0, 0) > 0 }
            }
        }
    }
}

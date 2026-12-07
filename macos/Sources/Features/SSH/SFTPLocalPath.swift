#if os(macOS)
import Darwin
import Foundation

/// All descendant operations are relative to opened directories, never a joined symlink path.
struct SFTPLocalPath: Sendable {
    let root: URL
    let components: [String]
    var identity: SFTPLocalIdentity?
    var preservesModificationTime = false
    var synchronization: SFTPSyncGuard?

    init(root: URL, components: [String]) throws {
        guard root.isFileURL, components.allSatisfy(Self.validComponent) else { throw SFTPError.invalidPath }
        self.root = root
        self.components = components
    }
    static func validComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":") &&
        !name.utf8.contains(0) && name.utf8.count <= 255
    }
    var url: URL { components.reduce(root) { $0.appendingPathComponent($1) } }
    func appending(_ name: String) throws -> Self { try Self(root: root, components: components + [name]) }

    func openDirectory() throws -> SFTPLocalDirectory {
        var fd = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Self.failure() }
        do {
            for name in components {
                let next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard next >= 0 else { throw Self.failure() }
                Darwin.close(fd)
                fd = next
            }
            return SFTPLocalDirectory(fd: fd)
        } catch { Darwin.close(fd); throw error }
    }
    func parent() throws -> SFTPLocalDirectory {
        guard !components.isEmpty else { throw SFTPError.invalidPath }
        return try Self(root: root, components: Array(components.dropLast())).openDirectory()
    }
    func information() throws -> stat {
        var info = stat()
        if let name = components.last {
            let parent = try parent()
            guard fstatat(parent.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.failure() }
        } else {
            guard lstat(root.path, &info) == 0 else { throw Self.failure() }
        }
        return info
    }
    func capturingIdentity() throws -> Self {
        var result = self
        result.identity = SFTPLocalIdentity(try information())
        return result
    }
    func attributes() throws -> SFTPAttributes {
        let info = try information()
        return SFTPAttributes(size: UInt64(max(0, info.st_size)), permissions: UInt32(info.st_mode),
                              times: SFTPTimes(access: UInt32(clamping: info.st_atimespec.tv_sec),
                                               modification: UInt32(clamping: info.st_mtimespec.tv_sec)))
    }
    func createDirectory() throws {
        let parent = try parent()
        let name = components.last!
        if mkdirat(parent.fd, name, 0o755) != 0 && errno != EEXIST { throw Self.failure() }
        let fd = openat(parent.fd, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Self.failure() }
        Darwin.close(fd)
    }
    static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

struct SFTPLocalIdentity: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanoseconds: Int
    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }
}

final class SFTPLocalDirectory: @unchecked Sendable {
    let fd: Int32
    init(fd: Int32) { self.fd = fd }
    deinit { Darwin.close(fd) }

    func names(limit: Int) throws -> [String] {
        let copy = dup(fd)
        guard copy >= 0 else { throw SFTPLocalPath.failure() }
        guard let stream = fdopendir(copy) else { Darwin.close(copy); throw SFTPLocalPath.failure() }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw SFTPLocalPath.failure() }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                tuple.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(validatingCString: $0) }
            }
            guard let name else { throw SFTPError.localIO(L10n.tr("A local filename is not valid UTF-8; this directory was not fully scanned.")) }
            if name == "." || name == ".." { continue }
            guard names.count < limit else { throw SFTPError.directoryLimitExceeded }
            names.append(name)
        }
        return names.sorted()
    }
}
#endif

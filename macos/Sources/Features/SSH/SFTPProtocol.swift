#if os(macOS)
import Foundation

/// SFTP v3 (draft-ietf-secsh-filexfer-02). Bounds apply before allocating payloads.
enum SFTPProtocol {
    static let maximumPacket = 1024 * 1024
    static let chunkSize = 32 * 1024
    static let maximumRequests = 16
    static let maximumNames = 10000

    static let initialize: UInt8 = 1
    static let version: UInt8 = 2
    static let open: UInt8 = 3
    static let close: UInt8 = 4
    static let read: UInt8 = 5
    static let write: UInt8 = 6
    static let lstat: UInt8 = 7
    static let fstat: UInt8 = 8
    static let opendir: UInt8 = 11
    static let readdir: UInt8 = 12
    static let remove: UInt8 = 13
    static let mkdir: UInt8 = 14
    static let rmdir: UInt8 = 15
    static let realpath: UInt8 = 16
    static let stat: UInt8 = 17
    static let rename: UInt8 = 18
    static let status: UInt8 = 101
    static let handle: UInt8 = 102
    static let data: UInt8 = 103
    static let name: UInt8 = 104
    static let attributes: UInt8 = 105
    static let extended: UInt8 = 200
}

enum SFTPError: Error, LocalizedError, Equatable, Sendable {
    case malformedPacket
    case unsupportedVersion(UInt32)
    case connectionClosed
    case timeout
    case cancelled
    case tooManyRequests
    case invalidPath
    case directoryLimitExceeded
    case cursorBusy
    case unexpectedResponse
    case server(code: UInt32, message: String)
    case atomicReplaceUnavailable
    case localIO(String)
    case fileChanged
    case commitUncertain(SFTPPath)

    var errorDescription: String? {
        switch self {
        case .malformedPacket: L10n.tr("The server sent an invalid SFTP packet.")
        case .unsupportedVersion(let version): L10n.tr("SFTP version \(version) is unsupported.")
        case .connectionClosed: L10n.tr("The SFTP channel is closed. Reopen the file connection.")
        case .timeout: L10n.tr("The SFTP operation timed out.")
        case .cancelled: L10n.tr("The SFTP operation was cancelled.")
        case .tooManyRequests: L10n.tr("Too many SFTP operations are running.")
        case .invalidPath: L10n.tr("The file path is invalid.")
        case .directoryLimitExceeded: L10n.tr("The directory exceeds the requested listing limit. Use paged browsing.")
        case .cursorBusy: L10n.tr("This directory is already loading a page.")
        case .unexpectedResponse: L10n.tr("The server returned an unexpected SFTP response.")
        case .server(let code, let message):
            switch code {
            case 2: L10n.tr("The remote path does not exist. \(message)")
            case 3: L10n.tr("Permission denied for the SSH login account. \(message)")
            case 8: L10n.tr("The server does not support this operation. \(message)")
            default: L10n.tr("SFTP error \(code): \(message)")
            }
        case .atomicReplaceUnavailable: L10n.tr("The server cannot safely replace this file.")
        case .localIO(let message): message
        case .fileChanged: L10n.tr("The source file changed during transfer.")
        case .commitUncertain(let path): L10n.tr("The server may have committed \(path.displayName). Refresh before retrying.")
        }
    }

    var isEndOfFile: Bool {
        if case .server(let code, _) = self { return code == 1 }
        return false
    }
}

/// Filenames retain their original bytes. Display decoding is never used for file operations.
struct SFTPPath: Hashable, Sendable {
    let bytes: Data

    init(_ path: String) throws { try self.init(bytes: Data(path.utf8)) }

    init(bytes: Data) throws {
        guard !bytes.isEmpty, bytes.count <= 65536, !bytes.contains(0) else { throw SFTPError.invalidPath }
        self.bytes = bytes
    }

    var displayName: String {
        String(bytes: bytes, encoding: .utf8) ?? bytes.map { String(format: "\\x%02X", $0) }.joined()
    }
    var utf8String: String? { String(data: bytes, encoding: .utf8) }

    func appending(component: Data) throws -> Self {
        guard !component.isEmpty, !component.contains(47),
              component != Data(".".utf8), component != Data("..".utf8) else { throw SFTPError.invalidPath }
        var result = bytes
        if result.last != 47 { result.append(47) }
        result.append(component)
        return try Self(bytes: result)
    }

    func temporarySibling() throws -> Self {
        var parent = bytes
        if let slash = parent.lastIndex(of: 47) {
            parent = Data(parent.prefix(through: slash))
        } else {
            parent = Data("./".utf8)
        }
        parent.append(Data(".ion-upload-\(UUID().uuidString).part".utf8))
        return try Self(bytes: parent)
    }
}

struct SFTPOwner: Equatable, Sendable {
    let uid: UInt32
    let gid: UInt32
}

struct SFTPTimes: Equatable, Sendable {
    let access: UInt32
    let modification: UInt32
}

struct SFTPAttributes: Equatable, Sendable {
    var size: UInt64?
    var owner: SFTPOwner?
    var permissions: UInt32?
    var times: SFTPTimes?

    var isDirectory: Bool { permissions.map { $0 & 0o170000 == 0o040000 } ?? false }
    var isRegularFile: Bool { permissions.map { $0 & 0o170000 == 0o100000 } ?? false }
    var isSymbolicLink: Bool { permissions.map { $0 & 0o170000 == 0o120000 } ?? false }
    var modificationDate: Date? { times.map { Date(timeIntervalSince1970: Double($0.modification)) } }
}

struct SFTPEntry: Equatable, Sendable {
    let filename: Data
    let attributes: SFTPAttributes
    var displayName: String {
        String(bytes: filename, encoding: .utf8) ?? filename.map { String(format: "\\x%02X", $0) }.joined()
    }
}

struct SFTPPacket: Sendable {
    let type: UInt8
    let payload: Data

    func encoded() throws -> Data {
        guard payload.count < SFTPProtocol.maximumPacket else { throw SFTPError.malformedPacket }
        var writer = SFTPWriter()
        writer.uint32(UInt32(payload.count + 1))
        writer.byte(type)
        writer.data.append(payload)
        return writer.data
    }
}

struct SFTPWriter {
    var data = Data()

    mutating func byte(_ value: UInt8) { data.append(value) }
    mutating func uint32(_ value: UInt32) {
        data.append(contentsOf: [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
                                 UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)])
    }
    mutating func uint64(_ value: UInt64) {
        uint32(UInt32(truncatingIfNeeded: value >> 32))
        uint32(UInt32(truncatingIfNeeded: value))
    }
    mutating func string(_ value: Data) {
        precondition(value.count <= SFTPProtocol.maximumPacket)
        uint32(UInt32(value.count))
        data.append(value)
    }
    mutating func string(_ value: String) { string(Data(value.utf8)) }
    mutating func attributes(_ value: SFTPAttributes) {
        var flags: UInt32 = 0
        if value.size != nil { flags |= 1 }
        if value.owner != nil { flags |= 2 }
        if value.permissions != nil { flags |= 4 }
        if value.times != nil { flags |= 8 }
        uint32(flags)
        if let size = value.size { uint64(size) }
        if let owner = value.owner { uint32(owner.uid); uint32(owner.gid) }
        if let permissions = value.permissions { uint32(permissions) }
        if let times = value.times { uint32(times.access); uint32(times.modification) }
    }
}

struct SFTPReader {
    private let data: Data
    private(set) var offset = 0
    var remaining: Int { data.count - offset }

    init(_ data: Data) { self.data = Data(data) }
    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= remaining else { throw SFTPError.malformedPacket }
        defer { offset += count }
        return data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + count))
    }
    mutating func uint32() throws -> UInt32 {
        try bytes(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
    mutating func uint64() throws -> UInt64 {
        let high = try uint32()
        return try (UInt64(high) << 32) | UInt64(uint32())
    }
    mutating func string() throws -> Data {
        let length = try uint32()
        guard length <= SFTPProtocol.maximumPacket else { throw SFTPError.malformedPacket }
        return try bytes(Int(length))
    }
    mutating func attributes() throws -> SFTPAttributes {
        let flags = try uint32()
        guard flags & ~UInt32(0x8000000f) == 0 else { throw SFTPError.malformedPacket }
        var value = SFTPAttributes()
        if flags & 1 != 0 { value.size = try uint64() }
        if flags & 2 != 0 { value.owner = try SFTPOwner(uid: uint32(), gid: uint32()) }
        if flags & 4 != 0 { value.permissions = try uint32() }
        if flags & 8 != 0 { value.times = try SFTPTimes(access: uint32(), modification: uint32()) }
        if flags & 0x80000000 != 0 {
            let count = try uint32()
            guard count <= 128 else { throw SFTPError.malformedPacket }
            for _ in 0..<count { _ = try string(); _ = try string() }
        }
        return value
    }
    func finish() throws {
        guard remaining == 0 else { throw SFTPError.malformedPacket }
    }
}

extension SFTPPacket {
    func checkedStatus() throws {
        guard type == SFTPProtocol.status else { throw SFTPError.unexpectedResponse }
        var reader = SFTPReader(payload)
        let code = try reader.uint32()
        let message = try reader.string()
        _ = try reader.string() // Language tag.
        try reader.finish()
        guard code == 0 else { throw SFTPError.server(code: code, message: String(bytes: message, encoding: .utf8) ?? L10n.tr("The server reported an error.")) }
    }

    func entries() throws -> [SFTPEntry] {
        if type == SFTPProtocol.status { try checkedStatus(); throw SFTPError.unexpectedResponse }
        guard type == SFTPProtocol.name else { throw SFTPError.unexpectedResponse }
        var reader = SFTPReader(payload)
        let count = try reader.uint32()
        guard count <= SFTPProtocol.maximumNames else { throw SFTPError.malformedPacket }
        var entries: [SFTPEntry] = []
        for _ in 0..<count {
            let filename = try reader.string()
            _ = try reader.string() // Human-readable longname is not an operation path.
            let attributes = try reader.attributes()
            _ = try SFTPPath(bytes: filename)
            entries.append(SFTPEntry(filename: filename, attributes: attributes))
        }
        try reader.finish()
        return entries
    }
}
#endif

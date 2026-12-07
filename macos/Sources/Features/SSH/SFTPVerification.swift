#if os(macOS)
import CryptoKit
import Foundation

/// Ordered hashing over a bounded read window. No file handles cross child tasks.
enum SFTPVerificationReader {
    static let remoteWindow = 8
    struct Hashes: Sendable {
        var full: SHA256
        var prefix: SHA256
    }
    private struct Chunk: Sendable {
        let offset: UInt64
        let data: Data
    }

    private static func chunk(offset: UInt64, length: Int, check: @escaping @Sendable () throws -> Void,
                              read: @escaping @Sendable (UInt64, Int) async throws -> Data?) async throws -> Chunk {
        var data = Data()
        // Short reads are legal; fill only this chunk before advancing.
        while data.count < length {
            try Task.checkCancellation(); try check()
            guard let part = try await read(offset + UInt64(data.count), length - data.count),
                  !part.isEmpty, part.count <= length - data.count else { throw SFTPError.fileChanged }
            data.append(part)
        }
        return Chunk(offset: offset, data: data)
    }

    static func hash(count: UInt64, prefixCount: UInt64 = 0, window: Int = remoteWindow,
                     initialHash: SHA256 = SHA256(), check: @escaping @Sendable () throws -> Void = {},
                     read: @escaping @Sendable (UInt64, Int) async throws -> Data?,
                     progress: @escaping @Sendable (UInt64) -> Void = { _ in }) async throws -> Hashes {
        guard prefixCount <= count else { throw SFTPError.fileChanged }
        let width = max(1, min(window, remoteWindow))
        var hashes = Hashes(full: initialHash, prefix: SHA256()), offset: UInt64 = 0
        progress(0)
        while offset < count {
            try Task.checkCancellation(); try check()
            let start = offset
            let chunks: [Chunk]
            if width == 1 {
                // Local handles stay serial without creating one child task per read.
                chunks = [try await chunk(offset: start, length: Int(min(UInt64(SFTPProtocol.chunkSize), count - start)), check: check, read: read)]
            } else {
                chunks = try await withThrowingTaskGroup(of: Chunk.self) { group in
                    var next = start
                    for _ in 0..<width where next < count {
                        let position = next, length = Int(min(UInt64(SFTPProtocol.chunkSize), count - next))
                        group.addTask { try await chunk(offset: position, length: length, check: check, read: read) }
                        next += UInt64(length)
                    }
                    var completed: [Chunk] = []
                    for try await chunk in group { completed.append(chunk) }
                    return completed.sorted { $0.offset < $1.offset }
                }
            }
            for chunk in chunks {
                try Task.checkCancellation(); try check()
                let end = chunk.offset + UInt64(chunk.data.count)
                if chunk.offset < prefixCount && prefixCount < end {
                    let length = Int(prefixCount - chunk.offset)
                    hashes.full.update(data: chunk.data.prefix(length))
                    hashes.prefix = hashes.full
                    hashes.full.update(data: chunk.data.dropFirst(length))
                } else {
                    hashes.full.update(data: chunk.data)
                    if end == prefixCount { hashes.prefix = hashes.full }
                }
                offset = end
            }
            progress(offset)
        }
        try Task.checkCancellation(); try check()
        return hashes
    }
}
#endif

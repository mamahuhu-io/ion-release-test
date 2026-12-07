#if os(macOS)
import Darwin
import Foundation

/// Pipe syscalls are serialized with shutdown; blocking waits stay off Swift's cooperative executor.
private final class SFTPWire: @unchecked Sendable {
    private let channel: SSHSubsystemChannel
    private let readDescriptor: Int32
    private let writeDescriptor: Int32
    private let lock = NSLock()
    private var closed = false
    private let readQueue = DispatchQueue(label: "io.mamahuhu.ion.sftp.read", qos: .utility)
    private let writeQueue = DispatchQueue(label: "io.mamahuhu.ion.sftp.write", qos: .utility)

    init(_ channel: SSHSubsystemChannel) throws {
        self.channel = channel
        self.readDescriptor = channel.reader.fileDescriptor
        self.writeDescriptor = channel.writer.fileDescriptor
        for fd in [readDescriptor, writeDescriptor] {
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
        }
        guard fcntl(writeDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw POSIXError(.EIO) }
    }

    func shutdown() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        if !wasClosed { channel.close() }
    }

    func readPacket(timeout: TimeInterval? = nil) async throws -> SFTPPacket {
        let deadline = timeout.map { ProcessInfo.processInfo.systemUptime + $0 }
        return try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                do {
                    let header = try self.read(count: 4, deadline: deadline)
                    var reader = SFTPReader(header)
                    let length = try reader.uint32()
                    guard length > 0, length <= SFTPProtocol.maximumPacket else { throw SFTPError.malformedPacket }
                    let body = try self.read(count: Int(length), deadline: deadline)
                    continuation.resume(returning: SFTPPacket(type: body[0], payload: Data(body.dropFirst())))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func write(_ packet: SFTPPacket, timeout: TimeInterval) async throws {
        let data = try packet.encoded()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                do {
                    var offset = 0
                    while offset < data.count {
                        try self.wait(fd: self.writeDescriptor, event: Int16(POLLOUT), deadline: deadline)
                        self.lock.lock()
                        if self.closed { self.lock.unlock(); throw SFTPError.connectionClosed }
                        let written = data.withUnsafeBytes { buffer in
                            Darwin.write(self.writeDescriptor, buffer.baseAddress!.advanced(by: offset), data.count - offset)
                        }
                        let error = errno
                        self.lock.unlock()
                        if written > 0 { offset += written } else if written < 0 && [EINTR, EAGAIN].contains(error) { continue } else { throw SFTPError.connectionClosed }
                    }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func read(count: Int, deadline: TimeInterval?) throws -> Data {
        var result = Data(count: count)
        var offset = 0
        while offset < count {
            try wait(fd: readDescriptor, event: Int16(POLLIN), deadline: deadline)
            lock.lock()
            if closed { lock.unlock(); throw SFTPError.connectionClosed }
            let received = result.withUnsafeMutableBytes { buffer in
                Darwin.read(readDescriptor, buffer.baseAddress!.advanced(by: offset), count - offset)
            }
            let error = errno
            lock.unlock()
            if received > 0 { offset += received } else if received < 0 && [EINTR, EAGAIN].contains(error) { continue } else { throw SFTPError.connectionClosed }
        }
        return result
    }

    private func wait(fd: Int32, event: Int16, deadline: TimeInterval?) throws {
        while true {
            lock.lock()
            let isClosed = closed
            lock.unlock()
            if isClosed { throw SFTPError.connectionClosed }
            if let deadline, ProcessInfo.processInfo.systemUptime >= deadline { throw SFTPError.timeout }
            var descriptor = pollfd(fd: fd, events: event, revents: 0)
            let result = poll(&descriptor, 1, 50)
            if result > 0 { return } // read/write distinguish EOF, HUP and pipe errors.
            if result < 0 && errno != EINTR { throw SFTPError.connectionClosed }
        }
    }
}

actor SFTPConnection {
    private struct Pending {
        let continuation: CheckedContinuation<SFTPPacket, Error>
        let timer: Task<Void, Never>
        let responseType: UInt8
        let maximumData: Int?
    }

    let extensions: [String: Data]
    private let wire: SFTPWire
    private let timeout: TimeInterval
    private var pending: [UInt32: Pending] = [:]
    private var nextID: UInt32 = 0
    private var failure: Error?
    private var readerTask: Task<Void, Never>?

    private init(wire: SFTPWire, extensions: [String: Data], timeout: TimeInterval) {
        self.wire = wire
        self.extensions = extensions
        self.timeout = timeout
    }

    static func connect(session: SSHSession, timeout: TimeInterval = 10) async throws -> SFTPConnection {
        try Task.checkCancellation()
        guard timeout > 0, timeout <= 300, timeout.isFinite else { throw SFTPError.timeout }
        let channel = try await Task.detached { try SSHMultiplexTransport.openSFTP(session) }.value
        let wire: SFTPWire
        do { wire = try SFTPWire(channel) } catch { channel.close(); throw error }
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                var initPacket = SFTPWriter()
                initPacket.uint32(3)
                try await wire.write(SFTPPacket(type: SFTPProtocol.initialize, payload: initPacket.data), timeout: timeout)
                let packet = try await wire.readPacket(timeout: timeout)
                guard packet.type == SFTPProtocol.version else { throw SFTPError.unexpectedResponse }
                var reader = SFTPReader(packet.payload)
                let version = try reader.uint32()
                guard version == 3 else { throw SFTPError.unsupportedVersion(version) }
                var extensions: [String: Data] = [:]
                var extensionCount = 0
                while reader.remaining > 0 {
                    guard extensionCount < 128,
                          let name = String(bytes: try reader.string(), encoding: .utf8) else { throw SFTPError.malformedPacket }
                    guard extensions[name] == nil else { throw SFTPError.malformedPacket }
                    extensions[name] = try reader.string()
                    extensionCount += 1
                }
                try Task.checkCancellation()
                let connection = SFTPConnection(wire: wire, extensions: extensions, timeout: timeout)
                await connection.startReader()
                return connection
            } onCancel: { wire.shutdown() }
        } catch {
            wire.shutdown()
            if Task.isCancelled { throw SFTPError.cancelled }
            throw error
        }
    }

    func supports(_ name: String) -> Bool { extensions[name] == Data("1".utf8) }

    func request(type: UInt8, payload: Data) async throws -> SFTPPacket {
        if Task.isCancelled { fail(SFTPError.cancelled); throw SFTPError.cancelled }
        if let failure { throw failure }
        guard pending.count < SFTPProtocol.maximumRequests else { throw SFTPError.tooManyRequests }
        nextID &+= 1
        while pending[nextID] != nil { nextID &+= 1 }
        let id = nextID
        var maximumData: Int?
        if type == SFTPProtocol.read {
            var reader = SFTPReader(payload)
            _ = try reader.string()
            _ = try reader.uint64()
            maximumData = Int(try reader.uint32())
            try reader.finish()
        }
        let responseType = Self.responseType(for: type)
        var body = SFTPWriter()
        body.uint32(id)
        body.data.append(payload)
        let packet = SFTPPacket(type: type, payload: body.data)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let failure { continuation.resume(throwing: failure); return }
                guard pending.count < SFTPProtocol.maximumRequests else {
                    continuation.resume(throwing: SFTPError.tooManyRequests)
                    return
                }
                let timer = Task { [weak self, timeout] in
                    do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                    await self?.expire(id: id)
                }
                pending[id] = Pending(continuation: continuation, timer: timer, responseType: responseType, maximumData: maximumData)
                Task { [weak self, wire, timeout] in
                    do { try await wire.write(packet, timeout: timeout) } catch { await self?.fail(error) }
                }
            }
        } onCancel: {
            Task { await self.fail(SFTPError.cancelled) }
        }
    }

    func close() { fail(SFTPError.connectionClosed) }

    private func startReader() {
        readerTask = Task.detached { [weak self, wire] in
            do {
                while !Task.isCancelled {
                    let packet = try await wire.readPacket()
                    guard let self else { wire.shutdown(); return }
                    await self.receive(packet)
                }
            } catch { await self?.fail(error) }
        }
    }

    private func receive(_ packet: SFTPPacket) {
        guard failure == nil else { return }
        do {
            guard [SFTPProtocol.status, SFTPProtocol.handle, SFTPProtocol.data,
                   SFTPProtocol.name, SFTPProtocol.attributes].contains(packet.type) else { throw SFTPError.unexpectedResponse }
            var reader = SFTPReader(packet.payload)
            let id = try reader.uint32()
            guard let request = pending[id], packet.type == SFTPProtocol.status || packet.type == request.responseType else {
                throw SFTPError.unexpectedResponse
            }
            let response = SFTPPacket(type: packet.type, payload: try reader.bytes(reader.remaining))
            try Self.validate(response, responseType: request.responseType, maximumData: request.maximumData)
            pending.removeValue(forKey: id)
            request.timer.cancel()
            request.continuation.resume(returning: response)
        } catch { fail(error) }
    }

    private static func responseType(for request: UInt8) -> UInt8 {
        switch request {
        case SFTPProtocol.open, SFTPProtocol.opendir: SFTPProtocol.handle
        case SFTPProtocol.read: SFTPProtocol.data
        case SFTPProtocol.stat, SFTPProtocol.lstat, SFTPProtocol.fstat: SFTPProtocol.attributes
        case SFTPProtocol.realpath, SFTPProtocol.readdir: SFTPProtocol.name
        default: SFTPProtocol.status
        }
    }

    private static func validate(_ packet: SFTPPacket, responseType: UInt8, maximumData: Int?) throws {
        var reader = SFTPReader(packet.payload)
        switch packet.type {
        case SFTPProtocol.status:
            do { try packet.checkedStatus() } catch SFTPError.server { return }
            guard responseType == SFTPProtocol.status else { throw SFTPError.unexpectedResponse }
            return
        case SFTPProtocol.handle:
            guard try reader.string().count <= 256 else { throw SFTPError.malformedPacket }
        case SFTPProtocol.data:
            let data = try reader.string()
            guard let maximumData, !data.isEmpty, data.count <= maximumData else { throw SFTPError.malformedPacket }
        case SFTPProtocol.attributes:
            _ = try reader.attributes()
        case SFTPProtocol.name:
            guard try !packet.entries().isEmpty else { throw SFTPError.malformedPacket }
            return
        default: throw SFTPError.unexpectedResponse
        }
        try reader.finish()
    }

    private func expire(id: UInt32) {
        guard pending[id] != nil else { return }
        fail(SFTPError.timeout)
    }

    private func fail(_ error: Error) {
        guard failure == nil else { return }
        failure = error
        wire.shutdown()
        readerTask?.cancel()
        readerTask = nil
        let requests = Array(pending.values)
        pending.removeAll()
        for request in requests {
            request.timer.cancel()
            request.continuation.resume(throwing: error)
        }
    }

    deinit {
        readerTask?.cancel()
        wire.shutdown()
        for request in pending.values {
            request.timer.cancel()
            request.continuation.resume(throwing: SFTPError.connectionClosed)
        }
    }
}
#endif

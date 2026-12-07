import CryptoKit
import Foundation
import Testing
@testable import Ghostty

private actor VerificationFixture {
    let data: Data
    let shortReads: Bool
    let delay: UInt64
    var active = 0
    private(set) var peak = 0
    private(set) var bytesRead = 0
    init(data: Data, shortReads: Bool = false, delay: UInt64 = 1_000_000) { self.data = data; self.shortReads = shortReads; self.delay = delay }
    func read(_ offset: UInt64, _ length: Int) async throws -> Data? {
        active += 1; peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(nanoseconds: offset == 0 ? delay * 2 : delay)
        let size = min(length, shortReads ? 8191 : length, max(0, data.count - Int(offset)))
        guard size > 0 else { return nil }
        bytesRead += size
        return data.subdata(in: Int(offset)..<(Int(offset) + size))
    }
}

struct SFTPVerificationTests {
    @Test(arguments: [false, true])
    func orderedHashesIncludeUnalignedPrefixWithOneBoundedPass(shortReads: Bool) async throws {
        let data = Data((0..<400_001).map { UInt8(truncatingIfNeeded: $0 / 71) })
        let fixture = VerificationFixture(data: data, shortReads: shortReads), prefix = 123_457
        let result = try await SFTPVerificationReader.hash(count: UInt64(data.count), prefixCount: UInt64(prefix)) {
            try await fixture.read($0, $1)
        }
        #expect(Data(result.full.finalize()) == Data(SHA256.hash(data: data)))
        #expect(Data(result.prefix.finalize()) == Data(SHA256.hash(data: data.prefix(prefix))))
        #expect(await fixture.bytesRead == data.count)
        let peak = await fixture.peak
        #expect(peak > 1 && peak <= SFTPVerificationReader.remoteWindow)
        #expect(await fixture.active == 0)
    }

    @Test func emptyFileAndSingleReaderKeepExactHashes() async throws {
        let empty = try await SFTPVerificationReader.hash(count: 0, read: { _, _ in Issue.record("Unexpected empty-file read"); return nil })
        #expect(Data(empty.full.finalize()) == Data(SHA256.hash(data: Data())))
        let data = Data(repeating: 42, count: 100_000), fixture = VerificationFixture(data: Data(repeating: 42, count: 100_000))
        let result = try await SFTPVerificationReader.hash(count: UInt64(data.count), prefixCount: UInt64(data.count), window: 1) {
            try await fixture.read($0, $1)
        }
        #expect(Data(result.full.finalize()) == Data(result.prefix.finalize()))
        #expect(await fixture.peak == 1)
    }

    @Test func fixedLatencyBenchmarkPreservesBytesWithBoundedConcurrency() async throws {
        let data = Data(repeating: 71, count: 4 * 1_048_576), clock = ContinuousClock()
        var seconds: [Double] = []
        for window in [1, SFTPVerificationReader.remoteWindow] {
            let fixture = VerificationFixture(data: data, delay: 5_000_000), start = clock.now
            let hashes = try await SFTPVerificationReader.hash(count: UInt64(data.count), prefixCount: 3 * 1_048_576,
                window: window, read: { try await fixture.read($0, $1) })
            let elapsed = start.duration(to: clock.now).components
            seconds.append(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
            #expect(Data(hashes.full.finalize()) == Data(SHA256.hash(data: data)))
            #expect(await fixture.bytesRead == data.count)
        }
        // Timing is evidence, not a flaky correctness threshold on loaded machines.
        print("Verification benchmark: 4 MiB, 5 ms/read, serial=\(seconds[0])s, window8=\(seconds[1])s")
    }

    @Test func truncatedAndOversizedReadsFailWithoutTrustedDigest() async throws {
        await #expect(throws: SFTPError.self) { try await SFTPVerificationReader.hash(count: 100, read: { _, _ in nil }) }
        await #expect(throws: SFTPError.self) {
            try await SFTPVerificationReader.hash(count: 100, read: { _, length in Data(repeating: 1, count: length + 1) })
        }
    }

    @Test func cancellationAndPauseDrainPendingReads() async throws {
        let data = Data(repeating: 1, count: 1_048_576), fixture = VerificationFixture(data: Data(repeating: 1, count: 1_048_576))
        let control = SFTPTransferControl()
        let worker = Task {
            try await SFTPVerificationReader.hash(count: UInt64(data.count), check: { try control.check() }, read: { try await fixture.read($0, $1) })
        }
        while await fixture.peak < 2 { await Task.yield() }
        #expect(control.requestPause())
        await #expect(throws: SFTPResumeError.self) { try await worker.value }
        #expect(await fixture.active == 0)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SFTPVerificationReader.hash(count: 1, read: { _, _ in Data([1]) })
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }
}

import Combine
import Darwin
import Foundation
import Testing
@testable import Ghostty

/// Opt-in, deterministic admission/summary benchmark; never opens SSH or cloud services.
@MainActor
struct SFTPMaintenancePerformanceTests {
    private struct MemorySnapshot {
        let resident: Double
        let inUse: Double
        let footprint: Double
        let peakFootprint: Double
    }
    private func memory() -> MemorySnapshot {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        var vm = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let vmResult = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }
        return .init(resident: result == KERN_SUCCESS ? Double(info.resident_size) : 0,
            inUse: Double(stats.size_in_use), footprint: vmResult == KERN_SUCCESS ? Double(vm.phys_footprint) : 0,
            peakFootprint: vmResult == KERN_SUCCESS ? Double(vm.ledger_phys_footprint_peak) : 0)
    }

    @Test func admissionAndSummaryBaseline() async throws {
        guard let output = ProcessInfo.processInfo.environment["ION_MAINTENANCE_PERFORMANCE_OUTPUT"] else { return }
        let factory = SFTPTestSessionFactory()
        var samples: [[String: Double]] = []
        let environment = ProcessInfo.processInfo.environment
        let repetitions = min(5, max(1, Int(environment["ION_MAINTENANCE_PERFORMANCE_REPETITIONS"] ?? "5") ?? 5))
        for count in [1_000, 10_000] where environment["ION_MAINTENANCE_PERFORMANCE_ITEMS"].map({ $0 == String(count) }) ?? true {
            for sessionCount in [1, 2] where environment["ION_MAINTENANCE_PERFORMANCE_SESSIONS"].map({ $0 == String(sessionCount) }) ?? true {
                for repetition in 0..<repetitions {
                    let queue = SFTPTransferQueue(registry: SFTPActivityRegistry()) { _ in throw SFTPError.connectionClosed }
                    let sessions = (0..<sessionCount).map { factory.ready(alias: "benchmark-\($0)") }
                    var notifications = 0
                    let observers = [queue.$jobs.sink { _ in notifications += 1 }, queue.$batches.sink { _ in notifications += 1 }]
                    let started = ProcessInfo.processInfo.systemUptime, cpu = clock()
                    var ids: [UUID] = []
                    for session in sessions {
                        ids.append(try queue.beginScan(session: session, direction: .download, sources: ["/fixture"], destination: "/tmp/unused") { emit in
                            var parent: UUID?
                            for index in 0..<(count / sessionCount) {
                                let path = try SFTPPath("/fixture/item-\(index)")
                                parent = try await emit(.init(operation: .scanReport(path, nil), expectedBytes: 0,
                                    dependencyID: parent, initialState: .skipped, message: "Controlled scan report"))
                            }
                        })
                    }
                    while queue.batches.contains(where: { $0.scanState.isActive }) {
                        try await Task.sleep(nanoseconds: 1_000_000)
                    }
                    let elapsed = ProcessInfo.processInfo.systemUptime - started
                    let cpuSeconds = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
                    let admittedMemory = memory()
                    #expect(queue.jobs.count == count && queue.batches.allSatisfy { $0.scanState == .complete })
                    #expect(queue.jobs.allSatisfy { $0.state == .skipped && $0.message == "Controlled scan report" })
                    for id in ids {
                        let jobs = queue.jobs(in: id)
                        #expect(jobs.first?.dependencyID == nil)
                        #expect(zip(jobs.dropFirst(), jobs).allSatisfy { $0.dependencyID == $1.id })
                    }
                    let summaryStart = ProcessInfo.processInfo.systemUptime
                    var summarized = 0
                    for _ in 0..<100 {
                        let index = SFTPTransferBatchIndex(queue.jobs)
                        for id in ids { summarized += SFTPBatchSummary(index.jobs[id] ?? []).count }
                    }
                    #expect(summarized == count * 100)
                    // 100k progress callbacks through the production throttle, including terminal events.
                    let throttle = SFTPProgressThrottle(), progressStart = ProcessInfo.processInfo.systemUptime
                    var delivered = 0
                    for value in 0..<100_000 where throttle.accepts(.init(bytesTransferred: UInt64(value), totalBytes: 100_000, phase: .transferring)) {
                        delivered += 1
                    }
                    #expect(throttle.accepts(.init(bytesTransferred: 100_000, totalBytes: 100_000, phase: .completed)))
                    let summarizedMemory = memory()
                    var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
                    samples.append(["items": Double(count), "sessions": Double(sessionCount), "repetition": Double(repetition),
                        "admissionSeconds": elapsed, "processCPUSeconds": cpuSeconds, "notifications": Double(notifications),
                        "summary100Seconds": ProcessInfo.processInfo.systemUptime - summaryStart - (ProcessInfo.processInfo.systemUptime - progressStart),
                        "progress100kSeconds": ProcessInfo.processInfo.systemUptime - progressStart,
                        "progressDelivered": Double(delivered), "processPeakRSSBytes": Double(usage.ru_maxrss),
                        "admissionResidentBytes": admittedMemory.resident, "admissionHeapInUseBytes": admittedMemory.inUse,
                        "admissionFootprintBytes": admittedMemory.footprint, "admissionPeakFootprintBytes": admittedMemory.peakFootprint,
                        "summaryFootprintBytes": summarizedMemory.footprint, "summaryPeakFootprintBytes": summarizedMemory.peakFootprint,
                        "summaryResidentBytes": summarizedMemory.resident, "summaryHeapInUseBytes": summarizedMemory.inUse])
                    // Persist each completed sample so a long reference run is inspectable.
                    try JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output))
                    print("SFTP benchmark: items=\(count) sessions=\(sessionCount) repetition=\(repetition) admission=\(elapsed)s")
                    withExtendedLifetime(observers) { }
                }
            }
        }
        try JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output))
    }
}

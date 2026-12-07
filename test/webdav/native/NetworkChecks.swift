import Foundation
import Darwin

@main struct NetworkChecks {
    // Keep each operation's task/result lifetime in a separate async frame.
    // The benchmark retains only scalar evidence, never completed task handles.
    static func sample(_ row: [String: Any]) async throws -> [String: Any] {
        let target = try JSONSerialization.data(withJSONObject: row["target"]!)
        let kind = SharedDAVClient.Kind(rawValue: UInt32(row["kind"] as! Int))!
        let revision = Data((row["revision"] as? String ?? "").utf8)
        let ciphertext = (row["ciphertext"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data("ciphertext".utf8)
        let start = DispatchTime.now().uptimeNanoseconds
        let task = Task {
            return try await SharedDAVClient.run(kind: kind, target: target,
                ciphertext: kind == .save ? ciphertext : Data(), revision: revision,
                username: "user", password: row["password"] as? String ?? "test-only")
        }
        if row["cancel"] as? Bool == true {
            try await Task.sleep(nanoseconds: 100_000_000)
            task.cancel()
        }
        let reply = try await task.value
        return ["id": row["id"]!, "error": reply.errorCode ?? "", "flags": reply.flags,
                "body": row["benchmark"] as? Bool == true ? "" : reply.body.base64EncodedString(), "body_bytes": reply.body.count,
                "revision": String(data: reply.revision, encoding: .utf8) ?? "",
                "elapsed_ms": Double(DispatchTime.now().uptimeNanoseconds - start)/1_000_000]
    }

    static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS)
        return info.resident_size
    }

    static func main() async throws {
        let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [[String: Any]]
        var results = [[String: Any]]()
        for row in rows {
            var result = try await sample(row)
            result["resident_bytes_after_operation"] = residentBytes()
            results.append(result)
        }
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        fputs("process_peak_rss_bytes=\(usage.ru_maxrss)\n", stderr)
        var memory = malloc_statistics_t()
        malloc_zone_statistics(nil, &memory)
        fputs("retained_malloc_bytes=\(memory.size_in_use)\n", stderr)
        print(String(data: try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys]), encoding: .utf8)!)
    }
}

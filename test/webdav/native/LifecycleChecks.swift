import Foundation

@main struct LifecycleChecks {
    static func main() async throws {
        let config: [String: Any] = ["version": 1, "policy": "canonical-v1", "profile_id": "79dc087b-1fa9-4ebb-a903-8a91a74d9025", "directory": "/", "provider": "io.mamahuhu.ion.sync.webdav",
            "endpoint": "https://localhost:9/dav/", "username": "user", "namespace": "production", "authentication": "password"]
        let data = try JSONSerialization.data(withJSONObject: config)
        for _ in 0..<100 {
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await SharedDAVClient.run(kind: .fetch, target: data, username: "user", password: "test")
            }
            let result = try await task.value
            precondition(result.errorCode == "cancelled" && result.flags == 0)
        }
        do {
            _ = try await SharedDAVClient.run(kind: .fetch, target: Data("{}".utf8), username: "user", password: "test")
            preconditionFailure("invalid target accepted")
        } catch SharedDAVBridgeError.invalid { }
        print("PASS 100 pre-cancelled operations and invalid-target session teardown")
    }
}

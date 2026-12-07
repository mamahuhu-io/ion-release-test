// Network-free third-party protocol example and controlled test fixture.
// Build: xcrun swiftc LocalFixture.swift -o ion-sync-fixture
// NOT a cloud provider: accepts only pre-created /tmp/ion-sync-example-* directories.
import CryptoKit
import Darwin
import Foundation

let protocolName = "ion-vault-sync"
let provider = "example.local-sync"
let info: [String: Any] = ["protocol": protocolName, "version": 1, "provider_id": provider,
    "name": "Local Protocol Fixture", "extension_version": "1.0.0", "configuration": "webdav-v1",
    "authentication": ["none", "password"], "operations": ["probe", "fetch", "save"],
    "conditional_create": true, "conditional_replace": true]

func emit(_ object: [String: Any]) throws {
    try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: object, options: .sortedKeys))
}
func readInput() throws -> Data {
    var data = Data()
    while let chunk = try FileHandle.standardInput.read(upToCount: 64 * 1024), !chunk.isEmpty {
        guard data.count + chunk.count <= 64 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        data.append(chunk)
    }
    return data
}

func request() throws {
    guard let input = try JSONSerialization.jsonObject(with: readInput()) as? [String: Any],
          input["protocol"] as? String == protocolName, input["version"] as? Int == 1,
          let id = input["id"] as? String, UUID(uuidString: id) != nil,
          let operation = input["operation"] as? String,
          let target = input["target"] as? [String: Any], target["provider_id"] as? String == provider,
          let directory = target["directory"] as? String,
          let namespace = target["namespace"] as? String, ["development", "production"].contains(namespace),
          let endpoint = target["endpoint"] as? String, URL(string: endpoint)?.host == "fixture.invalid" else { exit(2) }
    let root = URL(fileURLWithPath: directory).standardizedFileURL
    let resolved = root.resolvingSymlinksInPath()
    let temporary = URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath()
    guard resolved.deletingLastPathComponent().path == temporary.path, resolved.lastPathComponent.hasPrefix("ion-sync-example-"),
          try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory == true,
          try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { exit(2) }
    let lock = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard lock >= 0, flock(lock, LOCK_EX) == 0 else { exit(2) }
    defer { _ = flock(lock, LOCK_UN); close(lock) }
    let marker = root.appendingPathComponent("mode")
    let mode = (try? String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) ?? "normal"
    try Data(String(getpid()).utf8).write(to: root.appendingPathComponent("started"), options: .atomic)
    if mode == "delay" { usleep(200_000) }
    if mode == "hang" || mode == "ignore-term" {
        if mode == "ignore-term" { signal(SIGTERM, SIG_IGN) }
        sleep(60)
    }
    if mode == "nonzero" { exit(7) }
    if mode == "stderr" {
        try FileHandle.standardError.write(contentsOf: Data(repeating: 65, count: 128 * 1024)); exit(0)
    }
    if mode == "oversize" {
        for _ in 0..<1024 { try FileHandle.standardOutput.write(contentsOf: Data(repeating: 65, count: 64 * 1024)) }
        exit(0)
    }
    if mode == "empty" { exit(0) }
    if mode == "malformed" { try FileHandle.standardOutput.write(contentsOf: Data("{broken".utf8)); exit(0) }
    var response: [String: Any] = ["protocol": protocolName, "version": 1, "id": mode == "wrong-id" ? UUID().uuidString : id, "status": "ok"]
    let file = root.appendingPathComponent("vault-\(namespace).enc")
    if FileManager.default.fileExists(atPath: file.path) {
        let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
        guard values.isSymbolicLink != true, (values.fileSize ?? .max) <= 32 * 1024 * 1024 else { exit(2) }
    }
    let current = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    let revision = current.map { Data(SHA256.hash(data: $0)).base64EncodedString() }
    switch operation {
    case "probe":
        response["result"] = ["conditional_create": true, "conditional_replace": true]
    case "fetch":
        response["result"] = ["exists": current != nil, "data": current?.base64EncodedString() as Any? ?? NSNull(), "revision": revision as Any? ?? NSNull()]
    case "save":
        guard let condition = input["condition"] as? [String: Any], let mode = condition["mode"] as? String,
              let encoded = input["data"] as? String, let data = Data(base64Encoded: encoded),
              !data.isEmpty, data.count <= 32 * 1024 * 1024 else { exit(2) }
        let matches = mode == "create" ? current == nil && condition["revision"] is NSNull :
            mode == "replace" && revision != nil && condition["revision"] as? String == revision
        if !matches {
            response["status"] = "error"; response["error"] = ["code": "remote_changed", "retry_after": NSNull()]
            try emit(response); return
        }
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        if (try? String(contentsOf: marker, encoding: .utf8)) == "drop-after-save" { exit(0) }
        response["result"] = ["revision": Data(SHA256.hash(data: data)).base64EncodedString()]
    default: exit(2)
    }
    try emit(response)
}

do {
    switch CommandLine.arguments.dropFirst().first {
    case "--ion-sync-info": try emit(info)
    case "--ion-sync-request": try request()
    default: exit(2)
    }
} catch { exit(2) }

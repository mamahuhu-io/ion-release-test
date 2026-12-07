import CoreFoundation
import Foundation

enum SSHSyncExtensionError: LocalizedError {
    case invalid, unavailable, untrusted, changed, timeout, outputLimit, failed, systemPolicy
    var errorDescription: String? {
        switch self {
        case .invalid: L10n.tr("The sync extension returned invalid or incompatible protocol data. Local data was preserved.")
        case .unavailable: L10n.tr("Choose a standalone macOS sync executable or a signed sync extension app, up to 64 MiB.")
        case .untrusted: L10n.tr("Trust and verify the sync extension before using it.")
        case .changed: L10n.tr("The sync extension or target configuration changed. Verify it and reconnect before syncing.")
        case .timeout: L10n.tr("The sync extension timed out. A remote write may have completed; pending changes were retained.")
        case .outputLimit: L10n.tr("The sync extension exceeded its output limit. Local data was preserved.")
        case .failed: L10n.tr("The sync extension did not finish. A remote write may have completed; pending changes were retained.")
        case .systemPolicy: L10n.tr("macOS did not approve this downloaded sync extension. Use a signed and notarized build.")
        }
    }
    var failure: SSHSyncFailure {
        .init(kind: self == .timeout ? .timeout : self == .changed ? .targetChanged : .unsupported, detail: localizedDescription)
    }
}

struct SSHSyncExtensionInfo: Sendable {
    let provider: String
    let name: String
    let version: String
    let authentication: [String]
    let encoded: Data
}

struct SSHSyncExtensionConfiguration: Codable, Equatable, Sendable {
    let profileID: UUID
    let provider: String
    let endpoint: String
    let username: String
    let directory: String
    let namespace: String
    let authentication: String

    func validate() throws {
        guard SSHSyncExtensionProtocol.token(provider), provider != "icloud-v1",
              endpoint.utf8.count <= 2048, let url = URLComponents(string: endpoint),
              url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true,
              SSHSyncExtensionProtocol.label(username, limit: 256),
              !directory.isEmpty, directory.utf8.count <= 4096, directory.hasPrefix("/"),
              directory.rangeOfCharacter(from: .controlCharacters) == nil,
              ["development", "production"].contains(namespace),
              ["none", "password"].contains(authentication), authentication == "none" || !username.isEmpty else {
            throw SSHSyncExtensionError.invalid
        }
    }

    var wire: [String: Any] {
        ["profile_id": profileID.uuidString, "provider_id": provider, "endpoint": endpoint,
         "username": username, "directory": directory, "namespace": namespace, "authentication": authentication]
    }
}

enum SSHSyncExtensionProtocol {
    static let name = "ion-vault-sync"
    static let infoLimit = 256 * 1024
    static let wireLimit = 64 * 1024 * 1024
    static let ciphertextLimit = 32 * 1024 * 1024
    static let revisionLimit = 64 * 1024
    enum Operation: String { case probe, fetch, save }
    enum Result { case probed, fetched(SSHSyncRemote?), saved(Data) }

    static func token(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil
    }
    static func label(_ value: String, limit: Int) -> Bool {
        value.utf8.count <= limit && value.rangeOfCharacter(from: .controlCharacters) == nil
    }
    static func object(_ value: Any, keys: Set<String>) throws -> [String: Any] {
        guard let value = value as? [String: Any], Set(value.keys) == keys else { throw SSHSyncExtensionError.invalid }
        return value
    }
    private static func root(_ data: Data, limit: Int) throws -> [String: Any] {
        guard data.count <= limit else { throw SSHSyncExtensionError.outputLimit }
        do { try ExtensionJSON.validate(data, limits: .init(depth: 16, nodes: 1024, arrayEntries: 64)) } catch is CancellationError {
            throw CancellationError()
        } catch { throw SSHSyncExtensionError.invalid }
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              value["protocol"] as? String == name,
              let version = value["version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), version.intValue == 1 else { throw SSHSyncExtensionError.invalid }
        return value
    }
    private static func flag(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }
    static func info(_ data: Data) throws -> SSHSyncExtensionInfo {
        let root = try object(root(data, limit: infoLimit), keys: ["protocol", "version", "provider_id", "name", "extension_version", "configuration", "authentication", "operations", "conditional_create", "conditional_replace"])
        guard let provider = root["provider_id"] as? String, token(provider), provider != "icloud-v1",
              let name = root["name"] as? String, !name.isEmpty, label(name, limit: 128),
              let version = root["extension_version"] as? String, !version.isEmpty, label(version, limit: 64),
              root["configuration"] as? String == "webdav-v1",
              let auth = root["authentication"] as? [String], !auth.isEmpty, auth.count == Set(auth).count,
              Set(auth).isSubset(of: ["none", "password"]),
              let operations = root["operations"] as? [String], operations.count == 3, Set(operations) == ["probe", "fetch", "save"],
              flag(root["conditional_create"]), flag(root["conditional_replace"]) else { throw SSHSyncExtensionError.invalid }
        return .init(provider: provider, name: name, version: version, authentication: auth,
                     encoded: try JSONSerialization.data(withJSONObject: root, options: .sortedKeys))
    }
    static func request(id: UUID, operation: Operation, target: SSHSyncExtensionConfiguration,
                        password: String?, bytes: Data? = nil, revision: Data? = nil) throws -> Data {
        try target.validate()
        if target.authentication == "password" {
            guard let password, !password.isEmpty, password.utf8.count <= 4096,
                  !password.contains("\0") else { throw SSHSyncFailure(kind: .authentication) }
        } else if password != nil { throw SSHSyncExtensionError.invalid }
        var condition: Any = NSNull()
        if operation == .save {
            guard let bytes, !bytes.isEmpty, bytes.count <= ciphertextLimit else { throw SSHSyncExtensionError.invalid }
            if let revision { guard !revision.isEmpty, revision.count <= revisionLimit else { throw SSHSyncExtensionError.invalid } }
            condition = ["mode": revision == nil ? "create" : "replace", "revision": revision.map { $0.base64EncodedString() } as Any? ?? NSNull()]
        } else if bytes != nil || revision != nil { throw SSHSyncExtensionError.invalid }
        let object: [String: Any] = ["protocol": name, "version": 1, "id": id.uuidString, "operation": operation.rawValue,
                                    "target": target.wire, "credentials": password.map { ["password": $0] } as Any? ?? NSNull(),
                                    "data": bytes.map { $0.base64EncodedString() } as Any? ?? NSNull(), "condition": condition]
        let result = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        guard result.count <= wireLimit else { throw SSHSyncExtensionError.outputLimit }
        return result
    }
    static func response(_ data: Data, id: UUID, operation: Operation) throws -> Result {
        let root = try root(data, limit: wireLimit)
        guard root["id"] as? String == id.uuidString else { throw SSHSyncExtensionError.invalid }
        if root["status"] as? String == "error" {
            _ = try object(root, keys: ["protocol", "version", "id", "status", "error"])
            let error = try object(root["error"] as Any, keys: ["code", "retry_after"])
            let kinds: [String: SSHSyncFailure.Kind] = ["offline": .offline, "authentication": .authentication,
                "target_changed": .targetChanged, "remote_changed": .remoteChanged, "quota": .quota,
                "rate_limited": .rateLimited, "service_unavailable": .serviceUnavailable, "timeout": .timeout,
                "permission": .permission, "invalid": .invalid, "unsupported": .unsupported,
                "unsafe_create": .unsupported, "unsafe_replace": .unsupported, "unsafe_conditions": .unsupported]
            guard let code = error["code"] as? String, let kind = kinds[code] else { throw SSHSyncExtensionError.invalid }
            var delay: Double?
            if !(error["retry_after"] is NSNull) {
                guard let number = error["retry_after"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      (1...86400).contains(number.intValue) else { throw SSHSyncExtensionError.invalid }
                delay = number.doubleValue
            }
            let detail: String?
            switch code {
            case "unsafe_create": detail = L10n.tr("This WebDAV service did not enforce create-only writes. Sync is blocked to prevent overwriting an existing vault. Choose a service with reliable conditional creation. Local data was preserved.")
            case "unsafe_replace": detail = L10n.tr("This WebDAV service did not enforce version-checked writes. Sync is blocked to prevent overwriting newer changes. Local data was preserved.")
            case "unsafe_conditions": detail = L10n.tr("This WebDAV service changed data during a rejected conditional write. Sync is blocked because concurrent changes cannot be protected. Local data was preserved.")
            default: detail = nil
            }
            throw SSHSyncFailure(kind: kind, retryAfter: delay, detail: detail)
        }
        _ = try object(root, keys: ["protocol", "version", "id", "status", "result"])
        guard root["status"] as? String == "ok" else { throw SSHSyncExtensionError.invalid }
        switch operation {
        case .probe:
            let result = try object(root["result"] as Any, keys: ["conditional_create", "conditional_replace"])
            guard flag(result["conditional_create"]), flag(result["conditional_replace"]) else { throw SSHSyncExtensionError.invalid }
            return .probed
        case .save:
            let result = try object(root["result"] as Any, keys: ["revision"])
            return .saved(try decode(result["revision"], limit: revisionLimit))
        case .fetch:
            let result = try object(root["result"] as Any, keys: ["exists", "data", "revision"])
            guard let exists = result["exists"] as? NSNumber, CFGetTypeID(exists) == CFBooleanGetTypeID() else { throw SSHSyncExtensionError.invalid }
            if !exists.boolValue {
                guard result["data"] is NSNull, result["revision"] is NSNull else { throw SSHSyncExtensionError.invalid }
                return .fetched(nil)
            }
            return .fetched(.init(bytes: try decode(result["data"], limit: ciphertextLimit), revision: try decode(result["revision"], limit: revisionLimit)))
        }
    }
    private static func decode(_ value: Any?, limit: Int) throws -> Data {
        guard let string = value as? String, string.utf8.count <= ((limit + 2) / 3) * 4,
              let bytes = Data(base64Encoded: string), !bytes.isEmpty, bytes.count <= limit,
              bytes.base64EncodedString() == string else { throw SSHSyncExtensionError.invalid }
        return bytes
    }
}

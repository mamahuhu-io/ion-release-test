// The synchronized app source group remains buildable before P3/P5 embed IonDAV.
#if canImport(IonDAV)
import Foundation
import IonDAV
import Security

public struct SharedDAVResult: Sendable {
    public let body: Data
    public let revision: Data
    public let flags: UInt32
    public let errorCode: String?
    public let retryAfterSeconds: UInt32
}

struct SharedDAVRequest: Sendable {
    let id: UInt64
    let method: String
    let url: URL
    let headers: [[String]]
    let body: Data
    let limit: Int
    let deadline: UInt64
}

struct SharedDAVResponse: Sendable {
    var status: UInt32 = 0
    var transportError: UInt32 = 0
    var headers: [[String]] = []
    var body = Data()
}

protocol SharedDAVTransport: Sendable {
    func send(_ request: SharedDAVRequest, authorization: String) async -> SharedDAVResponse
}

enum SharedDAVBridgeError: Error { case abi(UInt32), invalid }

/// One operation owns one handle. Neither the handle nor borrowed C memory crosses an await.
public enum SharedDAVClient {
    public enum Kind: UInt32, Sendable { case probe = 1, fetch = 2, save = 3 }

    public static func run(kind: Kind, target: Data, ciphertext: Data = Data(), revision: Data = Data(),
                           username: String, password: String) async throws -> SharedDAVResult {
        let transport = SharedDAVHTTPS()
        do {
            let result = try await execute(kind: kind, target: target, ciphertext: ciphertext, revision: revision,
                                           username: username, password: password, transport: transport)
            await transport.finish()
            return result
        } catch {
            await transport.finish()
            throw error
        }
    }

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    static func execute(kind: Kind, target: Data, ciphertext: Data = Data(), revision: Data = Data(),
                        username: String, password: String, transport: any SharedDAVTransport) async throws -> SharedDAVResult {
        // Detached worker keeps parsing, copying and the synchronous ABI off the UI actor.
        let worker = Task.detached {
            try await drive(kind: kind, target: target, ciphertext: ciphertext, revision: revision,
                            username: username, password: password, transport: transport)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    // swiftlint:disable:next function_parameter_count
    private static func drive(kind: Kind, target: Data, ciphertext: Data, revision: Data,
                              username: String, password: String, transport: any SharedDAVTransport) async throws -> SharedDAVResult {
        guard target.count <= 256 * 1024, ciphertext.count <= 32 * 1024 * 1024, revision.count <= 65536,
              let config = try JSONSerialization.jsonObject(with: target) as? [String: Any],
              config["username"] as? String == username,
              !username.contains(":"), !password.isEmpty, password.utf8.count <= 4096, !password.contains("\0"),
              ion_dav_abi_version() == ION_DAV_ABI_VERSION else { throw SharedDAVBridgeError.invalid }
        var options = ion_dav_options()
        options.struct_size = UInt32(MemoryLayout<ion_dav_options>.size)
        options.abi_version = ION_DAV_ABI_VERSION
        options.kind = kind.rawValue
        options.started_ms = now()
        let randomStatus = withUnsafeMutableBytes(of: &options.nonce) {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard randomStatus == errSecSuccess else { throw SharedDAVBridgeError.invalid }
        var handle: OpaquePointer?
        let code = target.withUnsafeBytes { configBytes in
            ciphertext.withUnsafeBytes { dataBytes in
                revision.withUnsafeBytes { revisionBytes in
                    options.target_json = view(configBytes)
                    options.ciphertext = view(dataBytes)
                    options.revision = view(revisionBytes)
                    return ion_dav_create(&options, &handle)
                }
            }
        }
        guard code == 0, let handle else { throw SharedDAVBridgeError.abi(code) }
        defer { ion_dav_destroy(handle) }
        let authorization = "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        var origin: String?
        while true {
            if Task.isCancelled { ion_dav_cancel(handle) }
            // Bound Objective-C autoreleased bridge objects to a single synchronous action.
            let (completed, planned) = try autoreleasepool { () -> (SharedDAVResult?, SharedDAVRequest?) in
                var action = ion_dav_action()
                action.struct_size = UInt32(MemoryLayout<ion_dav_action>.size)
                action.abi_version = ION_DAV_ABI_VERSION
                var required: UInt64 = 0
                let query = ion_dav_next(handle, now(), &action, nil, 0, &required)
                guard query == 0 || query == 2, required <= 34 * 1024 * 1024 else { throw SharedDAVBridgeError.abi(query) }
                var storage = Data(count: Int(required))
                let result = storage.withUnsafeMutableBytes {
                    ion_dav_next(handle, now(), &action, $0.bindMemory(to: UInt8.self).baseAddress, UInt64($0.count), &required)
                }
                guard result == 0 else { throw SharedDAVBridgeError.abi(result) }
                func bytes(_ range: ion_dav_range, sharing: Bool = false) throws -> Data {
                    guard range.offset <= storage.count, range.length <= UInt64(storage.count) - range.offset else {
                        throw SharedDAVBridgeError.invalid
                    }
                    let bounds = Int(range.offset)..<Int(range.offset + range.length)
                    return sharing ? storage[bounds] : storage.subdata(in: bounds)
                }
                if action.kind != 1 {
                    let error = try String(data: bytes(action.error_code), encoding: .utf8)
                    return (try SharedDAVResult(body: bytes(action.body, sharing: true), revision: bytes(action.revision), flags: action.flags,
                                               errorCode: error?.isEmpty == false ? error : nil, retryAfterSeconds: action.retry_after_seconds), nil)
                }
                let methods = ["", "PROPFIND", "MKCOL", "GET", "PUT", "MOVE", "DELETE", "LOCK", "UNLOCK"]
                guard action.method > 0, action.method < methods.count,
                      let urlText = try String(data: bytes(action.url), encoding: .utf8),
                      let url = URL(string: urlText), url.absoluteString == urlText,
                      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      components.scheme?.lowercased() == "https", let host = components.host,
                      components.user == nil, components.password == nil,
                      let headers = try JSONSerialization.jsonObject(with: bytes(action.headers_json)) as? [[String]] else {
                    throw SharedDAVBridgeError.invalid
                }
                let currentOrigin = "https|\(host.lowercased())|\(components.port ?? 443)"
                if let origin, origin != currentOrigin { throw SharedDAVBridgeError.invalid }
                origin = currentOrigin
                let request = try SharedDAVRequest(id: action.request_id, method: methods[Int(action.method)], url: url,
                                                   headers: headers, body: bytes(action.body, sharing: true), limit: Int(action.response_limit),
                                                   deadline: action.deadline_ms)
                return (nil, request)
            }
            if let completed { return completed }
            guard let request = planned else { throw SharedDAVBridgeError.invalid }
            let response = await transport.send(request, authorization: authorization)
            if Task.isCancelled { ion_dav_cancel(handle); continue }
            let supplied = try autoreleasepool {
                var input = ion_dav_response()
                input.struct_size = UInt32(MemoryLayout<ion_dav_response>.size)
                input.abi_version = ION_DAV_ABI_VERSION
                input.request_id = request.id
                input.now_ms = now()
                input.status_code = response.status
                input.transport_error = response.transportError
                let headersData = try JSONSerialization.data(withJSONObject: response.headers)
                return headersData.withUnsafeBytes { headerBytes in
                    response.body.withUnsafeBytes { bodyBytes in
                        input.headers_json = view(headerBytes)
                        input.body = view(bodyBytes)
                        return ion_dav_supply(handle, &input)
                    }
                }
            }
            // A deadline can expire while native IO is finishing. Read the terminal action.
            guard supplied == 0 || supplied == 5 else { throw SharedDAVBridgeError.abi(supplied) }
        }
    }

    private static func view(_ bytes: UnsafeRawBufferPointer) -> ion_dav_bytes {
        ion_dav_bytes(data: bytes.bindMemory(to: UInt8.self).baseAddress, length: UInt64(bytes.count))
    }
}

#endif

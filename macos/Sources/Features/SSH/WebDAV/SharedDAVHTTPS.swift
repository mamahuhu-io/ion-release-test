// The synchronized app source group remains buildable before P3/P5 embed IonDAV.
#if canImport(IonDAV)
import Foundation
import Security

/// No cookies, shared credentials, redirect following, or application-level retries.
final class SharedDAVHTTPS: SharedDAVTransport, @unchecked Sendable {
    private let session: URLSession
    private let sessionDelegate = SharedDAVSessionDelegate()

    init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = configuration.copy() as? URLSessionConfiguration ?? .ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 30
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: queue)
    }

    deinit { session.invalidateAndCancel() }

    func finish() async { await sessionDelegate.finish(session) }

    func send(_ request: SharedDAVRequest, authorization: String) async -> SharedDAVResponse {
        guard request.url.scheme?.lowercased() == "https", request.deadline > SharedDAVClient.now() else {
            return SharedDAVResponse(transportError: 2)
        }
        var native = URLRequest(url: request.url)
        native.httpMethod = request.method
        native.httpBody = request.body.isEmpty ? nil : request.body
        native.timeoutInterval = Double(max(1, Int64(request.deadline) - Int64(SharedDAVClient.now()))) / 1000
        for header in request.headers {
            guard header.count == 2, header[0].lowercased() != "authorization" else {
                return SharedDAVResponse(transportError: 6)
            }
            native.setValue(header[1], forHTTPHeaderField: header[0])
        }
        native.setValue(authorization, forHTTPHeaderField: "Authorization")
        native.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return await SharedDAVExchange().run(native, limit: request.limit, session: session)
    }
}

private final class SharedDAVExchange: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<SharedDAVResponse, Never>?
    private var reply = SharedDAVResponse()
    private var limit = 0
    private var expectedLength: Int?
    private var authenticationRejected = false

    func run(_ request: URLRequest, limit: Int, session: URLSession) async -> SharedDAVResponse {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume(returning: SharedDAVResponse(transportError: 4))
                    return
                }
                self.continuation = continuation
                self.limit = limit
                let task = session.dataTask(with: request)
                task.delegate = self
                self.task = task
                task.resume()
                lock.unlock()
            }
        } onCancel: {
            self.lock.lock()
            self.cancelled = true
            self.task?.cancel()
            self.lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Return the original 3xx to the core. Never send Authorization to a redirected URL.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            SharedDAVSessionDelegate.respond(challenge, completionHandler: completionHandler)
        } else {
            // Basic is supplied preemptively. Do not replay a write on an authentication challenge.
            authenticationRejected = true
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse else {
            reply.transportError = 6
            completionHandler(.cancel)
            return
        }
        reply.status = UInt32(response.statusCode)
        // Foundation exposes merged header fields, not raw duplicates. The core validates their strict syntax.
        reply.headers = response.allHeaderFields.map { [String(describing: $0.key), String(describing: $0.value)] }
        let headerSize = (try? JSONSerialization.data(withJSONObject: reply.headers).count) ?? Int.max
        guard response.expectedContentLength <= Int64(limit), reply.headers.count <= 128, headerSize <= 65536 else {
            reply.transportError = 5
            completionHandler(.cancel)
            return
        }
        // Avoid repeated large reallocations and their deferred page reclamation.
        // Unknown-length (chunked) bodies reserve only the core's validated bound.
        if response.expectedContentLength >= 0 { expectedLength = Int(response.expectedContentLength) }
        let capacity = response.expectedContentLength >= 0 ? Int(response.expectedContentLength) : limit
        reply.body.reserveCapacity(capacity)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= limit - reply.body.count else {
            reply.transportError = 5
            dataTask.cancel()
            return
        }
        reply.body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        let wasCancelled = cancelled
        self.task = nil
        lock.unlock()
        if authenticationRejected { reply.status = 401; reply.transportError = 0; reply.headers = []; reply.body = Data() }
        if wasCancelled { reply.transportError = 4 }
        if !authenticationRejected, reply.transportError == 0, let error = error as? URLError {
            #if os(iOS) && ION_DAV_TESTING && ION_CLOUD_VALIDATION
            if Bundle.main.bundleIdentifier == "io.mamahuhu.ion.ios.cloud-validation" {
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let networkPath = (error as NSError).userInfo["_NSURLErrorNWPathKey"] ?? ""
                try? Data("\(error.code.rawValue) \(networkPath)".utf8).write(
                    to: documents.appendingPathComponent("ion-webdav-test-network.txt"), options: .atomic)
            }
            #endif
            switch error.code {
            case .userAuthenticationRequired, .userCancelledAuthentication:
                reply.status = 401
            case .timedOut: reply.transportError = 2
            case .cancelled: reply.transportError = 4
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected, .clientCertificateRequired:
                reply.transportError = 3
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost:
                reply.transportError = 1
            default: reply.transportError = 6
            }
        } else if !authenticationRejected, reply.transportError == 0, error != nil { reply.transportError = 6 }
        if !authenticationRejected, reply.transportError == 0, let expectedLength,
           reply.body.count != expectedLength {
            // Some URLSession paths complete without an error after a truncated body.
            reply.transportError = 1
        }
        if reply.transportError != 0 { reply.status = 0; reply.headers = []; reply.body = Data() }
        pending?.resume(returning: reply)
    }
}

private final class SharedDAVSessionDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var invalidated = false
    private var waiters = [CheckedContinuation<Void, Never>]()

    func finish(_ session: URLSession) async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if invalidated {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
            session.finishTasksAndInvalidate()
        }
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        lock.lock()
        invalidated = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        pending.forEach { $0.resume() }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        Self.respond(challenge, completionHandler: completionHandler)
    }

    static func respond(_ challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        #if ION_DAV_TESTING
        if let data = fixtureAnchor(challenge),
           let certificate = SecCertificateCreateWithData(nil, data as CFData),
           let trust = challenge.protectionSpace.serverTrust,
           SecTrustSetAnchorCertificates(trust, [certificate] as CFArray) == errSecSuccess,
           SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
           SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        #endif
        completionHandler(.performDefaultHandling, nil)
    }

    #if ION_DAV_TESTING
    private static func fixtureAnchor(_ challenge: URLAuthenticationChallenge) -> Data? {
        let environment = ProcessInfo.processInfo.environment
        #if os(iOS) && ION_CLOUD_VALIDATION
        if Bundle.main.bundleIdentifier == "io.mamahuhu.ion.ios.cloud-validation",
           let endpoint = environment["ION_WEBDAV_FIXTURE"], let url = URL(string: endpoint),
           url.scheme == "https", url.host == challenge.protectionSpace.host,
           url.port == challenge.protectionSpace.port {
            // The dedicated iPhone test app trusts only its ephemeral test
            // anchor for this origin. The device trust store is never changed.
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            return try? Data(contentsOf: documents.appendingPathComponent("ion-webdav-test-root.der"))
        }
        #endif
        guard challenge.protectionSpace.host == (environment["ION_DAV_TEST_HOST"] ?? "localhost"),
              let path = environment["ION_DAV_TEST_CA"] else {
            return nil
        }
        return try? Data(contentsOf: URL(fileURLWithPath: path))
    }
    #endif

}

#endif

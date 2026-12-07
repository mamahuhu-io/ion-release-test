import Combine
import Foundation

/// A draft never changes the active link or stores a new password until explicit confirmation.
@MainActor
final class SSHSyncTargetSetup: ObservableObject {
    @Published var provider: String { didSet { if provider != oldValue { resetProvider() }; invalidate() } }
    @Published var name: String { didSet { invalidate() } }
    @Published var endpoint: String { didSet { invalidate() } }
    @Published var username: String { didSet { invalidate() } }
    @Published var directory: String { didSet { invalidate() } }
    @Published var authentication: String { didSet { invalidate() } }
    @Published var password = "" { didSet { if !clearingPassword { invalidate() } } }
    @Published var preservePending = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var review: SSHVaultSyncController.TargetReview?
    @Published private(set) var finished = false
    @Published private(set) var backup: URL?
    let controller: SSHVaultSyncController
    let registry: SSHSyncExtensionRegistry
    private let credentials: any SSHSyncCredentialStore
    private let makeBackend: ((SSHSyncTargetProfile, String?) throws -> any SSHVaultSyncBackend)?
    private var operation: Task<SSHVaultSyncController.TargetReview, Error>?
    private var commit: Task<URL?, Error>?
    private var generation = UUID()
    private var draft: SSHSyncExtensionConfiguration?
    private var testedConfiguration: SSHSyncExtensionConfiguration?
    @Published private(set) var entered = false
    private var clearingPassword = false

    init(controller: SSHVaultSyncController, registry: SSHSyncExtensionRegistry,
         credentials: any SSHSyncCredentialStore = SSHSyncExtensionCredentials(),
         makeBackend: ((SSHSyncTargetProfile, String?) throws -> any SSHVaultSyncBackend)? = nil) {
        self.controller = controller; self.registry = registry; self.credentials = credentials
        self.makeBackend = makeBackend
        provider = controller.target.provider
        name = controller.target.displayName
        let existing = try? registry.configuration(controller.target)
        endpoint = existing?.endpoint ?? ""
        username = existing?.username ?? ""
        directory = existing?.directory ?? "/"
        authentication = existing?.authentication ?? "password"
    }

    var authenticationOptions: [String] {
        if provider == SSHWebDAVBackend.provider { return ["password"] }
        guard let record = try? registry.installation(provider), let info = try? SSHSyncExtensionProtocol.info(record.capabilities) else { return ["password"] }
        return info.authentication
    }
    var canTest: Bool { entered && !busy && !controller.busy && !finished && (provider == SSHSyncTargetProfile.icloud.provider || !endpoint.isEmpty) }

    func open() {
        guard !entered else { return }
        do { try controller.beginTargetSetup(); entered = true } catch { self.error = SSHSyncFailure.classify(error).message(service: controller.serviceName) }
    }
    func loadLinkedTarget() {
        guard !busy, let linked = controller.linkedTarget else { return }
        do {
            let configuration = linked == .icloud ? nil : try registry.configuration(linked)
            provider = linked.provider
            name = linked == .icloud ? linked.displayName : ((try? registry.installation(linked.provider).name) ?? linked.displayName)
            endpoint = configuration?.endpoint ?? ""; username = configuration?.username ?? ""
            directory = configuration?.directory ?? "/"; authentication = configuration?.authentication ?? "password"
            password = ""
        } catch { self.error = L10n.tr("The previous destination configuration is unavailable on this Mac. Enter its settings and service password to create a new link; the encrypted backup was kept.") }
    }

    private func resetProvider() {
        password = ""
        if provider == controller.target.provider {
            let existing = try? registry.configuration(controller.target)
            endpoint = existing?.endpoint ?? ""; username = existing?.username ?? ""; directory = existing?.directory ?? "/"
            authentication = existing?.authentication ?? "password"; name = controller.target.displayName
        } else {
            endpoint = ""; username = ""; directory = "/"
            authentication = authenticationOptions.contains("password") ? "password" : "none"
            name = (try? registry.installation(provider).name) ?? "WebDAV"
        }
    }
    private func invalidate() {
        generation = UUID(); operation?.cancel(); operation = nil; commit?.cancel(); commit = nil
        review = nil; testedConfiguration = nil; error = nil; busy = false; preservePending = false
        discardDraft()
    }
    private func discardDraft() {
        if let draft, draft.profileID != controller.target.id { registry.discardDraft(draft) }
        draft = nil
    }

    private func configuration() throws -> SSHSyncExtensionConfiguration {
        var url = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines))
        guard url?.scheme == "https", let host = url?.host, !host.isEmpty,
              url?.percentEncodedPath.range(of: "%(2f|5c|25)", options: [.regularExpression, .caseInsensitive]) == nil,
              !username.contains(":"), validPath(url?.path ?? ""), validPath(directory), directory.hasPrefix("/") else {
            throw SSHCatalogError.invalid(L10n.tr("Use a final HTTPS URL and an existing absolute directory. Dot paths, encoded separators and repeated slashes are not supported."))
        }
        url?.host = host.lowercased()
        if url?.port == 443 { url?.port = nil }
        let path = url?.path ?? ""
        if !path.hasSuffix("/") { url?.path = path + "/" }
        guard let endpoint = url?.url?.absoluteString else { throw SSHSyncExtensionError.invalid }
        // A restored checkpoint can reference an older retained destination. Reuse its
        // exact configuration ID so its encrypted base/pending history remains meaningful.
        let profiles = [controller.target, controller.linkedTarget].compactMap { $0 }
        let matching = profiles.filter { profile in
            profile.provider != SSHWebDAVBackend.provider || (try? registry.webDAVRoute(profile)) != nil
        }.compactMap { try? registry.configuration($0) }.first {
            $0.provider == provider && $0.endpoint == endpoint && $0.username == username && $0.directory == directory && $0.authentication == authentication
        }
        let configuration = SSHSyncExtensionConfiguration(profileID: matching?.profileID ?? UUID(), provider: provider,
            endpoint: endpoint, username: username, directory: directory, namespace: registry.namespace, authentication: authentication)
        try configuration.validate()
        if provider == SSHWebDAVBackend.provider {
            guard authentication == "password" else { throw SSHSyncExtensionError.invalid }
        } else {
            let info = try SSHSyncExtensionProtocol.info(registry.installation(provider).capabilities)
            guard info.authentication.contains(authentication) else { throw SSHSyncExtensionError.invalid }
        }
        return configuration
    }

    private func backend(_ profile: SSHSyncTargetProfile, secret: String?) throws -> any SSHVaultSyncBackend {
        if let makeBackend { return try makeBackend(profile, secret) }
        if profile == .icloud { return SSHVaultCloudKit() }
        if profile.provider == SSHWebDAVBackend.provider {
            return try SSHWebDAVBackend(profile: profile, registry: registry,
                                      reviewingDraft: draft?.profileID == profile.id, credential: { secret })
        }
        return try SSHSyncExtensionBackend(profile: profile, registry: registry, password: { secret })
    }
    private func validPath(_ path: String) -> Bool {
        !path.contains("%") && !path.contains("\\") && !path.contains("//") &&
            path.rangeOfCharacter(from: .controlCharacters) == nil && path.split(separator: "/").allSatisfy { $0 != "." && $0 != ".." }
    }

    func test() async {
        guard canTest else { return }
        invalidate()
        let token = generation
        busy = true
        var candidate: (any SSHVaultSyncBackend)?
        defer { if generation == token { busy = false; operation = nil } }
        do {
            let profile: SSHSyncTargetProfile
            var configuration: SSHSyncExtensionConfiguration?
            var secret: String?
            if provider == SSHSyncTargetProfile.icloud.provider { profile = .icloud } else {
                let value = try self.configuration()
                configuration = value
                profile = .init(id: value.profileID, provider: provider, displayName: name.trimmingCharacters(in: .whitespacesAndNewlines))
                guard !profile.displayName.isEmpty, profile.displayName.utf8.count <= 128,
                      profile.displayName.rangeOfCharacter(from: .controlCharacters) == nil else {
                    throw SSHCatalogError.invalid(L10n.tr("Enter a destination name of up to 128 characters."))
                }
                try profile.validate()
                if value.authentication == "password" { secret = password.isEmpty ? try credentials.read(value) : password }
                if value.authentication == "password", secret?.isEmpty != false { throw SSHSyncFailure(kind: .authentication) }
                if value.profileID != controller.target.id && value.profileID != controller.linkedTarget?.id { try registry.stage(value); draft = value }
            }
            let backend = try self.backend(profile, secret: secret)
            candidate = backend
            let task = Task { try await controller.reviewTarget(profile, candidate: backend) }
            operation = task
            let review = try await task.value
            guard generation == token, controller.configuringTarget else { return }
            self.review = review; testedConfiguration = configuration
        } catch is CancellationError {
            if generation == token { error = L10n.tr("Test cancelled. The current destination is unchanged.") }
        } catch {
            guard generation == token else { return }
            let failure = candidate?.failure(error) ?? (error as? SSHSyncExtensionError)?.failure ?? SSHSyncFailure.classify(error)
            self.error = failure.message(service: provider == SSHSyncTargetProfile.icloud.provider ? "iCloud" : name)
        }
    }

    func confirm() async {
        guard !busy, entered, let review else { return }
        let token = generation, configuration = testedConfiguration, input = password
        let oldPassword = configuration.flatMap { try? credentials.read($0) }
        var wrotePassword = false
        busy = true; error = nil
        defer { if generation == token { busy = false; commit = nil } }
        do {
            let task = Task {
                try await controller.applyTarget(review, preservePending: preservePending) {
                    if let configuration, configuration.authentication == "password", !input.isEmpty {
                        try self.credentials.write(input, target: configuration); wrotePassword = true
                    }
                    if review.profile.provider == SSHWebDAVBackend.provider, self.draft?.profileID == review.profile.id {
                        try self.registry.registerBuiltInWebDAV(review.profile)
                    }
                }
            }
            commit = task
            let backup = try await task.value
            guard generation == token else { return }
            self.backup = backup; finished = true; entered = false
            draft = nil; testedConfiguration = nil; self.review = review
            clearingPassword = true; password = ""; clearingPassword = false
        } catch {
            if wrotePassword, let configuration {
                do {
                    if let oldPassword { try credentials.write(oldPassword, target: configuration) } else if configuration.profileID != controller.target.id { try credentials.remove(configuration) }
                } catch {
                    if generation == token { self.error = L10n.tr("Destination was not changed. Review the saved connection password before retrying.") }
                }
            }
            guard generation == token else { return }
            self.error = self.error ?? ((error as? SSHSyncExtensionError)?.failure ?? review.candidateFailure(error)).message(service: review.profile.displayName)
        }
    }

    func cancel() {
        generation = UUID(); operation?.cancel(); commit?.cancel()
        operation = nil; commit = nil; busy = false
        discardDraft(); review = nil; testedConfiguration = nil; password = ""
        if entered { controller.endTargetSetup(); entered = false }
    }
}

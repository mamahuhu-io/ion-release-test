import CloudKit
import CryptoKit
import Foundation
import Security

/// macOS 13 compatible adapter. The sync format and merge rules do not depend on CloudKit.
@MainActor
final class SSHVaultCloudKit: SSHVaultSyncBackend {
    static let containerID = "iCloud.io.mamahuhu.ion"
    let identifier = "icloud-v1"
    var accountChangeNotification: Notification.Name? { .CKAccountChanged }

    func failure(_ error: Error) -> SSHSyncFailure {
        if let error = error as? SSHSyncError, case .unavailable = error {
            return .init(kind: .unsupported, detail: L10n.tr("iCloud is unavailable. Check your Apple Account and this app's CloudKit signing configuration."))
        }
        guard let error = error as? CKError else { return SSHSyncFailure.classify(error) }
        let kind: SSHSyncFailure.Kind
        switch error.code {
        case .networkUnavailable, .networkFailure: kind = .offline
        case .quotaExceeded: kind = .quota
        case .notAuthenticated: kind = .authentication
        case .requestRateLimited: kind = .rateLimited
        case .serviceUnavailable, .zoneBusy: kind = .serviceUnavailable
        case .serverRecordChanged: kind = .remoteChanged
        case .permissionFailure: kind = .permission
        default: kind = .other
        }
        return .init(kind: kind, retryAfter: error.userInfo[CKErrorRetryAfterKey] as? Double)
    }
    private let zone: CKRecordZone.ID
    init(zoneName: String = "IonPersonalSSHVaultV1") {
        zone = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }
    private var recordID: CKRecord.ID { .init(recordName: "personal-vault", zoneID: zone) }
    private var container: CKContainer { CKContainer(identifier: Self.containerID) }

    static func expectedEnvironment(bundleID: String?) -> String? {
        SSHCloudEnvironment.forMacBundleID(bundleID)?.rawValue
    }

    static func validateConfiguration(_ policy: [String: Any], bundleID: String?) throws -> String {
        guard let expected = expectedEnvironment(bundleID: bundleID),
              policy["com.apple.developer.icloud-container-identifiers"] as? [String] == [containerID],
              policy["com.apple.developer.icloud-services"] as? [String] == ["CloudKit"],
              policy["com.apple.developer.icloud-container-environment"] as? String == expected else { throw SSHSyncError.unavailable }
        return expected
    }

    static func configuration() throws -> String {
#if os(iOS)
        // iOS exposes no public SecCode signing-inspection API. CloudKit verifies
        // the signed capabilities; this build policy isolates local sync state.
        let bundleID = Bundle.main.bundleIdentifier
#if ION_CLOUD_VALIDATION
        let allowed = bundleID == "io.mamahuhu.ion.ios" || bundleID == "io.mamahuhu.ion.ios.cloud-validation"
#else
        let allowed = bundleID == "io.mamahuhu.ion.ios"
#endif
        guard allowed,
              let environment = Bundle.main.object(forInfoDictionaryKey: "IonCloudKitEnvironment") as? String,
              SSHCloudEnvironment(rawValue: environment) != nil else { throw SSHSyncError.unavailable }
        return environment
#else
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { throw SSHSyncError.unavailable }
        var information: CFDictionary?
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let values = information as? [String: Any],
              let policy = values[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else { throw SSHSyncError.unavailable }
        return try validateConfiguration(policy, bundleID: Bundle.main.bundleIdentifier)
#endif
    }

    func account() async throws -> String {
        let environment = try Self.configuration()
        guard try await container.accountStatus() == .available else { throw SSHSyncError.unavailable }
        let user = try await container.userRecordID()
        return environment + ":" + SHA256.hash(data: Data((Self.containerID + ":" + user.recordName).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func check(_ expected: String) async throws {
        guard try await account() == expected else { throw SSHSyncError.accountChanged }
        try Task.checkCancellation()
    }

    func fetch(account: String) async throws -> SSHSyncRemote? {
        try await check(account)
        let record: CKRecord
        do { record = try await container.privateCloudDatabase.record(for: recordID) } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound { return nil }
        try await check(account)
        guard record["format"] as? Int64 == 1, let asset = record["ciphertext"] as? CKAsset, let file = asset.fileURL,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1024 * 1024 else { throw SSHSyncError.invalid }
        let encoder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: encoder); encoder.finishEncoding()
        return SSHSyncRemote(bytes: try Data(contentsOf: file), revision: encoder.encodedData)
    }

    func save(_ bytes: Data, replacing revision: Data?, account: String) async throws {
        guard bytes.count <= 32 * 1024 * 1024 else { throw SSHSyncError.invalid }
        try await check(account)
        let database = container.privateCloudDatabase
        let record: CKRecord
        if let revision {
            guard revision.count <= 64 * 1024 else { throw SSHSyncError.invalid }
            let decoder = try NSKeyedUnarchiver(forReadingFrom: revision)
            decoder.requiresSecureCoding = true
            defer { decoder.finishDecoding() }
            guard let decoded = CKRecord(coder: decoder), decoded.recordID == recordID, decoded.recordType == "IonVaultHead" else { throw SSHSyncError.invalid }
            record = decoded
        } else {
            _ = try await database.save(CKRecordZone(zoneID: zone))
            record = CKRecord(recordType: "IonVaultHead", recordID: recordID)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ion-cloud-upload-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("ciphertext")
        try bytes.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        record["format"] = Int64(1) as CKRecordValue
        record["ciphertext"] = CKAsset(fileURL: file)
        try await check(account)
        do {
            let results = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
            guard let result = results.saveResults[recordID] else { throw SSHSyncError.invalid }
            _ = try result.get()
        } catch let error as CKError where error.code == .serverRecordChanged { throw SSHSyncError.remoteChanged }
        try await check(account)
    }
}

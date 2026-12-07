import Foundation
import CloudKit

@main struct IonCloudInteropProbe {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let inputMode = CommandLine.arguments[2]
        let live = inputMode.hasPrefix("live-")
        let mode = live ? String(inputMode.dropFirst(5)) : inputMode
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let catalog = SSHHostCatalog(url: root.appendingPathComponent("mac-catalog.json"))
        let vault = SSHVault(url: root.appendingPathComponent("mac-vault.json"))
        let repository = SSHHostRepository(store: SSHHostStore(homeDirectory: root), catalog: catalog, vault: vault)
        let zone = live ? try String(contentsOf: root.appendingPathComponent("zone.txt"), encoding: .utf8) : ""
        if live { guard zone.hasPrefix("IonMobileInterop-"), zone.count < 100 else { throw SSHSyncError.invalid } }
        let backend: any SSHVaultSyncBackend = live ? SSHVaultCloudKit(zoneName: zone) : MobileCloudFixtureBackend(url: root.appendingPathComponent("remote.json"))
        let controller = SSHVaultSyncController(repository: repository, backend: backend)
        if mode == "cleanup" && live {
            _ = try await CKContainer(identifier: SSHVaultCloudKit.containerID).privateCloudDatabase.deleteRecordZone(withID: CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName))
            print("LIVE_INTEROP_ZONE_REMOVED")
        } else if mode == "seed" {
            var payload = SSHVaultPayload(catalog: .init(), hosts: [])
            let parent = SSHHostGroup(name: "Production")
            let child = SSHHostGroup(name: "Servers", parentID: parent.id)
            payload.catalog.groups = [parent, child]
            for name in ["mac-shared", "mac-local", "mac-private", "mac-agent"] {
                var connection = SSHManagedHost(alias: name, hostname: "192.0.2.10", user: "fixture")
                var host = SSHVaultHost(connection: connection, authentication: .password,
                    password: name == "mac-shared" ? "fixture-shared-password" : "must-stay-on-mac",
                    syncCredentials: name == "mac-shared")
                if name == "mac-private" {
                    connection.identityFile = "/Users/fixture/.ssh/local-only-key"
                    host.connection = connection; host.authentication = .privateKey
                    host.password = nil; host.keyPassphrase = "private-local-passphrase"
                }
                if name == "mac-agent" {
                    host.authentication = .agent; host.password = nil; host.connection.proxyJump = "jump-fixture"
                }
                payload.hosts.append(host)
                var record = SSHHostRecord(alias: name, source: repository.store.managedConfigURL.path, origin: .managed)
                record.groupID = child.id; record.tags = ["linux", "fixture"]
                payload.catalog.hosts.append(record)
            }
            _ = try await vault.create(payload, password: MobileCloudValidation.password)
            try catalog.load()
            await controller.enable()
            guard controller.lastSuccess != nil else { throw SSHCatalogError.invalid(controller.status) }
            print("MAC_CREATED_ENCRYPTED_CLOUD_FIXTURE")
        } else if mode == "verify" {
            try await vault.unlock(password: MobileCloudValidation.password)
            try catalog.load()
            await controller.synchronize()
            guard repository.managedHost(alias: "mobile-created") != nil,
                  vault.payload?.catalog.hosts.first(where: { $0.alias == "mac-shared" })?.displayName == "Edited on iPhone",
                  vault.payload?.hosts.first(where: { $0.connection.alias == "mac-local" })?.password == "must-stay-on-mac",
                  vault.payload?.hosts.first(where: { $0.connection.alias == "mac-private" })?.connection.identityFile == "/Users/fixture/.ssh/local-only-key"
            else { throw SSHCatalogError.invalid("Mac failed to read mobile changes: " + controller.status) }
            try vault.update { value in
                let index = value.catalog.hosts.firstIndex { $0.alias == "mobile-created" }!
                value.catalog.hosts[index].displayName = "Mac received iPhone"
            }
            try await repository.delete(SSHHost(alias: "mac-local", source: repository.store.managedConfigURL, managed: true))
            await controller.synchronize()
            guard controller.conflicts.isEmpty else { throw SSHSyncError.conflicts }
            print("MAC_READ_MOBILE_EDIT_CREATE_AND_KEPT_LOCAL_SECRETS")
            print("MAC_REPLIED_AND_PROPAGATED_DELETE")
        } else {
            let passed = try await MobileCloudValidation.run(root: root, phase: mode)
            print(String(data: try JSONEncoder().encode(passed), encoding: .utf8)!)
        }
    }
}

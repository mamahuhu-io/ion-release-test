import Foundation

struct SSHManagedHost: Equatable, Codable, Sendable {
    var alias: String
    var hostname: String
    var user: String
    var port: Int = 22
    var identityFile: String = ""
    var proxyJump: String = ""
}

enum SSHHostStoreError: LocalizedError {
    case invalidAlias
    case invalidField(String)
    case duplicateAlias
    case unmanagedHost
    case sshFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidAlias:
            return L10n.tr("The SSH host alias contains unsupported characters.")
        case .invalidField(let field):
            return L10n.tr("The SSH \(field) value is invalid.")
        case .duplicateAlias:
            return L10n.tr("A managed SSH host with this alias already exists.")
        case .unmanagedHost:
            return L10n.tr("This host is owned by an external SSH config file and is read-only in Ion.")
        case .sshFailed(let message):
            return message.isEmpty ? L10n.tr("OpenSSH could not resolve this host.") : message
        }
    }
}

/// Versioned organization metadata without passwords or private-key bytes.
struct SSHHostGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var parentID: UUID?
}

struct SSHCredentialReference: Codable, Equatable {
    enum Kind: String, Codable { case openSSH, agent, localKey, password }
    var id = UUID()
    var kind: Kind = .openSSH
}

struct SSHDeviceBinding: Codable, Equatable {
    var id = UUID()
    var credentialID: UUID
    var localIdentityFile: String
}

struct SSHHostRecord: Codable, Identifiable, Equatable {
    enum Origin: String, Codable { case external, managed }
    var id = UUID()
    var alias: String
    var source: String
    var origin: Origin
    var displayName = ""
    var groupID: UUID?
    var tags: [String] = []
    var favorite = false
    var lastConnected: Date?
    var credential: SSHCredentialReference?
}

struct SSHHostCatalogDocument: Codable, Equatable {
    var version = 1
    var id = UUID()
    var groups: [SSHHostGroup] = []
    var hosts: [SSHHostRecord] = []
    var deviceBindings: [SSHDeviceBinding] = []
    var migratedLegacyPreferences = false
}

enum SSHCatalogError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        }
    }
}

enum SSHConnectionValidation {
    static func validate(_ host: SSHManagedHost) throws {
        guard isSafeAlias(host.alias) else { throw SSHHostStoreError.invalidAlias }
        try validateSingleLine(host.hostname, field: "HostName", required: true)
        try validateSingleLine(host.user, field: L10n.tr("User"), required: false)
        try validateSingleLine(host.identityFile, field: "IdentityFile", required: false)
        try validateSingleLine(host.proxyJump, field: "ProxyJump", required: false)
        guard (1...65535).contains(host.port) else { throw SSHHostStoreError.invalidField(L10n.tr("Port")) }
    }

    static func isSafeAlias(_ alias: String) -> Bool {
        !alias.isEmpty && !alias.hasPrefix("-") && alias.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-")).contains($0)
        }
    }

    private static func validateSingleLine(_ value: String, field: String, required: Bool) throws {
        if required && value.isEmpty { throw SSHHostStoreError.invalidField(field) }
        if value.contains("\n") || value.contains("\r") || value.contains("#") ||
            value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw SSHHostStoreError.invalidField(field)
        }
    }

}

enum SSHCatalogValidation {
    static func tags(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func validate(_ value: SSHHostCatalogDocument) throws {
        guard value.version == 1, value.groups.count <= 1000, value.hosts.count <= 20000,
              Set(value.groups.map(\.id)).count == value.groups.count,
              Set(value.hosts.map(\.id)).count == value.hosts.count else { throw SSHCatalogError.invalid(L10n.tr("Unsupported or invalid organization data.")) }
        let groups = Dictionary(uniqueKeysWithValues: value.groups.map { ($0.id, $0) })
        for group in value.groups {
            guard !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, group.name.count <= 100 else { throw SSHCatalogError.invalid(L10n.tr("Group names must contain 1–100 characters.")) }
            var seen: Set<UUID> = [group.id], parent = group.parentID
            while let id = parent {
                guard seen.insert(id).inserted, let ancestor = groups[id] else { throw SSHCatalogError.invalid(L10n.tr("Groups cannot contain cycles or missing parents.")) }
                parent = ancestor.parentID
            }
        }
        var identities = Set<String>()
        for host in value.hosts {
            guard SSHConnectionValidation.isSafeAlias(host.alias), host.groupID.map({ groups[$0] != nil }) ?? true,
                  host.tags.count <= 50, host.tags.allSatisfy({ $0.count <= 100 }), host.displayName.count <= 200,
                  identities.insert(host.source + "\n" + host.alias).inserted else { throw SSHCatalogError.invalid(L10n.tr("Invalid host organization data.")) }
        }
    }
}

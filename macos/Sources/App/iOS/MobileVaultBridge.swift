#if os(iOS) || ION_MOBILE_TESTS
  import Foundation

  /// The portable record stays complete even when this device cannot connect it.
  @MainActor enum MobileVaultBridge {
    static let source = "ion-mobile-managed"
    static func groupPath(_ id: UUID?, in payload: SSHVaultPayload) -> String {
      var names: [String] = []
      var current = id
      var seen = Set<UUID>()
      while let id = current, seen.insert(id).inserted,
        let group = payload.catalog.groups.first(where: { $0.id == id }) {
        names.insert(group.name, at: 0)
        current = group.parentID
      }
      return names.joined(separator: " / ")
    }
    static func hosts(_ payload: SSHVaultPayload) -> [MobileHost] {
      payload.catalog.hosts.filter { $0.origin == .managed }.compactMap { record in
        guard let profile = payload.hosts.first(where: { $0.connection.alias == record.alias })
        else { return nil }
        var host = MobileHost(
          id: record.id, name: record.displayName,
          hostname: profile.connection.hostname, username: profile.connection.user,
          port: profile.connection.port, group: groupPath(record.groupID, in: payload),
          favorite: record.favorite, authentication: profile.authentication.rawValue,
          alias: record.alias, groupID: record.groupID, tags: record.tags,
          proxyJump: profile.connection.proxyJump, syncCredentials: profile.syncCredentials)
        if profile.authentication == .privateKey {
          for type in ["ed25519", "rsa"] {
            var candidate = host
            candidate.authentication = type
            if profile.connection.identityFile == binding(candidate) {
              host = candidate
              break
            }
          }
        }
        return host
      }
    }
    static func binding(_ host: MobileHost) -> String {
      "ion-mobile-keychain:" + host.credentialAccount
    }
    static func authentication(_ host: MobileHost) -> SSHVaultHost.Authentication {
      ["ed25519", "rsa", "privateKey"].contains(host.authentication)
        ? .privateKey : SSHVaultHost.Authentication(rawValue: host.authentication) ?? .password
    }
    static func save(
      _ host: MobileHost, password: String?, passphrase: String? = nil, passwordIsExplicit: Bool = false,
      into payload: inout SSHVaultPayload
    ) throws {
      try host.validate()
      let previous = payload.catalog.hosts.first { $0.id == host.id }
      let alias = host.alias ?? previous?.alias ?? "ion-" + host.id.uuidString.lowercased()
      var groupID = host.groupID
      if groupPath(groupID, in: payload) != host.group {
        if host.group.isEmpty {
          groupID = nil
        } else if let found = payload.catalog.groups.first(where: {
          groupPath($0.id, in: payload) == host.group
        }) {
          groupID = found.id
        } else {
          let group = SSHHostGroup(name: host.group)
          payload.catalog.groups.append(group)
          groupID = group.id
        }
      }
      let connection = SSHManagedHost(
        alias: alias, hostname: host.hostname, user: host.username,
        port: host.port,
        identityFile: ["ed25519", "rsa"].contains(host.authentication) ? binding(host) : "",
        proxyJump: host.proxyJump ?? "")
      let old = previous.flatMap { old in payload.hosts.first { $0.connection.alias == old.alias } }
      let sameContext =
        old.map {
          $0.connection.hostname == connection.hostname && $0.connection.user == connection.user
            && $0.connection.port == connection.port
            && $0.connection.proxyJump == connection.proxyJump
            && $0.authentication == authentication(host)
        } ?? false
      var profile = SSHVaultHost(
        connection: connection, authentication: authentication(host), password: password,
        keyPassphrase: passphrase.map { $0.isEmpty ? nil : $0 }
          ?? (sameContext ? old?.keyPassphrase : nil),
        syncCredentials: host.syncCredentials ?? false,
        requiresKeyBinding: host.authentication == "privateKey")
      if profile.authentication != .password || (previous != nil && !sameContext && !passwordIsExplicit) {
        profile.password = nil
      }
      if let previous { payload.hosts.removeAll { $0.connection.alias == previous.alias } }
      payload.hosts.append(profile)
      payload.catalog.hosts.removeAll { $0.id == host.id }
      var record =
        previous ?? SSHHostRecord(id: host.id, alias: alias, source: source, origin: .managed)
      record.alias = alias
      record.displayName = host.name
      record.groupID = groupID
      record.tags = host.tags ?? []
      record.favorite = host.favorite
      payload.catalog.hosts.append(record)
      try SSHVault.validate(payload)
    }
  }
#endif

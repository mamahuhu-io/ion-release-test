import AppKit
import SwiftUI

enum SSHHostFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case favorites = "Favorites"
    case recent = "Recent"

    var id: Self { self }
}

@MainActor
final class SSHHostEditorDraft: ObservableObject, Identifiable {
    let id = UUID()
    let originalAlias: String?
    let externalHost: SSHHost?
    var organization: SSHHostRecord?
    @Published var displayName: String
    @Published var groupID: UUID?
    @Published var tags: String
    @Published var authentication: SSHVaultHost.Authentication = .automatic
    @Published var password = ""
    @Published var keyPassphrase = ""
    @Published var rememberPassword = false
    @Published var rememberPassphrase = false
    @Published var syncCredentials = false
    @Published var alias: String
    @Published var hostname: String
    @Published var user: String
    @Published var port: Int
    @Published var identityFile: String
    @Published var proxyJump: String
    @Published var errorMessage: String?
    @Published var saving = false

    init(host: SSHManagedHost? = nil, organization: SSHHostRecord? = nil, external: SSHHost? = nil) {
        self.organization = organization
        externalHost = external
        displayName = organization?.displayName ?? ""
        groupID = organization?.groupID
        tags = organization?.tags.joined(separator: ", ") ?? ""
        originalAlias = host?.alias
        alias = host?.alias ?? ""
        hostname = host?.hostname ?? ""
        user = host?.user ?? ""
        port = host?.port ?? 22
        identityFile = host?.identityFile ?? ""
        proxyJump = host?.proxyJump ?? ""
    }

    var value: SSHManagedHost {
        SSHManagedHost(
            alias: alias.trimmingCharacters(in: .whitespaces),
            hostname: hostname.trimmingCharacters(in: .whitespaces),
            user: user.trimmingCharacters(in: .whitespaces),
            port: port,
            identityFile: identityFile.trimmingCharacters(in: .whitespaces),
            proxyJump: proxyJump.trimmingCharacters(in: .whitespaces)
        )
    }
}

enum SSHHostVaultAccess: Equatable {
    case notCreated, lockedWithPassword, lockedWithSystemAuthentication, unlocked
}

@MainActor
final class SSHHostManagerModel: ObservableObject {
    @Published var hosts: [SSHHost] = []
    @Published var selection: SSHHost?
    @Published var query = ""
    @Published var resolved: SSHResolvedHost?
    @Published var errorMessage: String?
    @Published private(set) var organizationRevision = UUID()
    @Published var selectedHosts: Set<SSHHost> = []
    @Published var groupFilter: UUID?
    @Published var onlyUngrouped = false
    @Published var groupEditor: SSHGroupEditorDraft? { didSet { updateSyncEditing() } }
    @Published var importDraft: SSHImportDraft? { didSet { updateSyncEditing() } }
    @Published var bulkTags = ""
    @Published var showingBulkTags = false { didSet { updateSyncEditing() } }
    @Published var pendingGroupDeletion: SSHHostGroup? { didSet { updateSyncEditing() } }
    @Published var groupAssignmentTarget: SSHHostGroup? { didSet { updateSyncEditing() } }
    @Published var showingGroupManager = false
    @Published var managedGroupID: UUID?
    @Published var groupManagementError: String?
    @Published var groupFeedback: SSHGroupFeedback?
    private var groupManagerController: SSHGroupManagerController?
    @Published var operationBusy = false
    @Published var showingVault = false
    var vaultPage: SSHVaultPage = .overview
    var vaultAccess: SSHHostVaultAccess {
        guard repository.vault.exists else { return .notCreated }
        if repository.vault.unlocked { return .unlocked }
        return repository.vault.localUnlockEnabled ? .lockedWithSystemAuthentication : .lockedWithPassword
    }
    func openVault(page: SSHVaultPage = .overview) {
        vaultPage = repository.vault.unlocked ? page : .overview
        showingVault = true
    }
    func openVaultSecurity() { openVault(page: .security) }
    @Published var connecting = false
    var connectionTask: Task<Void, Never>?
    func cancelConnection() { connectionTask?.cancel() }
    func unlockForConnections() {
        guard !connecting else { return }
        connecting = true; errorMessage = nil
        connectionTask = Task {
            defer { connecting = false; connectionTask = nil }
            do { try await SSHVaultUnlockCoordinator.shared.unlock(repository.vault, reason: L10n.tr("Unlock your SSH connections")) } catch { if !SSHVaultLocalAuthentication.isCancellation(error) { errorMessage = error.localizedDescription } }
        }
    }
    private var vaultObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    var favoriteAliases: Set<String> { Set(hosts.filter { repository.catalog.record(for: $0)?.favorite == true }.map(\.alias)) }
    var recentAliases: [String] {
        hosts.filter { repository.catalog.record(for: $0)?.lastConnected != nil }.sorted {
            (repository.catalog.record(for: $0)?.lastConnected ?? .distantPast) > (repository.catalog.record(for: $1)?.lastConnected ?? .distantPast)
        }.prefix(20).map(\.alias)
    }
    var groups: [SSHHostGroup] { repository.catalog.document.groups.sorted { groupPath($0.id).localizedStandardCompare(groupPath($1.id)) == .orderedAscending } }
    var canUndoImport: Bool { repository.canUndoImport }
    var vaultLocked: Bool { repository.vault.exists && !repository.vault.unlocked }
    func organization(_ host: SSHHost) -> SSHHostRecord? { repository.catalog.record(for: host) }
    func groupPath(_ id: UUID?) -> String { repository.catalog.groupPath(id) }
    func displayName(_ host: SSHHost) -> String {
        let name = organization(host)?.displayName ?? ""
        return name.isEmpty ? host.alias : name
    }
    @Published var editor: SSHHostEditorDraft? {
        didSet { updateSyncEditing() }
    }
    private func updateSyncEditing() {
        repository.vault.syncEditing = editor != nil || groupEditor != nil || importDraft != nil || showingBulkTags || pendingGroupDeletion != nil || groupAssignmentTarget != nil
    }
    @Published var pendingDeletion: SSHHost?
    @Published var filter: SSHHostFilter = .all
    @Published var isResolving = false

    let repository: SSHHostRepository
    private var store: SSHHostStore { repository.store }
    private let defaults: UserDefaults
    private var resolutionGeneration = UUID()
    private var connectionHints: [String: String] = [:]
    @Published private var destinationSummaries: [String: String] = [:]

    func destinationSummary(_ host: SSHHost) -> String {
        destinationSummaries[host.id] ?? (host.managed ? host.alias : "OpenSSH · " + host.alias)
    }

    var hasActiveFilters: Bool {
        !query.isEmpty || filter != .all || groupFilter != nil || onlyUngrouped
    }

    func clearFilters() {
        query = ""; filter = .all; groupFilter = nil; onlyUngrouped = false
    }

    func retainVisibleSelection() {
        let visible = selectedHosts.intersection(Set(filteredHosts))
        if visible != selectedHosts { chooseHosts(visible) }
    }

    init(repository: SSHHostRepository? = nil, defaults: UserDefaults = .standard) {
        self.repository = repository ?? SSHHostRepository.shared; self.defaults = defaults
        vaultObserver = NotificationCenter.default.addObserver(forName: SSHVault.changed, object: self.repository.vault, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.vaultDidChange()
            }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.repository.vault.lock() }
        }
    }

    func vaultDidChange() {
        let interruptedEdit = editor != nil && vaultLocked
        editor = nil; selectedHosts = []; select(nil)
        groupFeedback = nil; groupManagementError = nil
        if vaultLocked {
            groupEditor = nil; groupAssignmentTarget = nil; pendingGroupDeletion = nil; managedGroupID = nil
        }
        reload()
        if interruptedEdit {
            errorMessage = L10n.tr("The vault locked and closed the unsaved edit. Saved connections are still encrypted on this Mac. Unlock the vault to continue.")
        }
    }

    func recordEditorInteraction() {
        guard editor != nil, repository.vault.unlocked else { return }
        repository.vault.activity()
    }

    func recordGroupInteraction() {
        guard repository.vault.unlocked, groupEditor != nil || groupAssignmentTarget != nil else { return }
        repository.vault.activity()
    }

    var filteredHosts: [SSHHost] {
        let favorites = favoriteAliases, recent = recentAliases
        let recency = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($0.element, $0.offset) })
        let scoped = hosts.filter { host in
            if onlyUngrouped, organization(host)?.groupID != nil { return false }
            if let groupFilter {
                guard let record = organization(host), repository.catalog.belongs(record, to: groupFilter) else { return false }
            }
            return switch filter {
            case .all: true
            case .favorites: favorites.contains(host.alias)
            case .recent: recency.keys.contains(host.alias)
            }
        }
        let matches = query.isEmpty ? scoped : scoped.filter {
            let record = organization($0)
            let text = [$0.alias, record?.displayName ?? "", connectionHints[$0.id] ?? "", groupPath(record?.groupID)] + (record?.tags ?? [])
            return text.contains { $0.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespaces)) }
        }
        return matches.sorted { lhs, rhs in
            let lhsFavorite = favorites.contains(lhs.alias)
            let rhsFavorite = favorites.contains(rhs.alias)
            if lhsFavorite != rhsFavorite { return lhsFavorite }
            let lhsRecent = recency[lhs.alias] ?? .max
            let rhsRecent = recency[rhs.alias] ?? .max
            if lhsRecent != rhsRecent { return lhsRecent < rhsRecent }
            return lhs.alias.localizedStandardCompare(rhs.alias) == .orderedAscending
        }
    }

    func reload() {
        guard !operationBusy else { return }
        hosts = repository.hosts()
        let externalHints = store.searchHints(hosts.filter { !$0.managed })
        connectionHints = Dictionary(uniqueKeysWithValues: hosts.filter { !$0.managed }.map { ($0.id, externalHints[$0.alias] ?? "") })
        // Only show targets already known locally. Never resolve every host just
        // to populate a row (OpenSSH configuration can contain Match exec).
        destinationSummaries = [:]
        for host in hosts where host.managed {
            guard let configuration = repository.managedHost(alias: host.alias) else { continue }
            connectionHints[host.id] = configuration.hostname + " " + configuration.user
            destinationSummaries[host.id] = configuration.user.isEmpty ? configuration.hostname : configuration.user + "@" + configuration.hostname
        }
        do {
            try repository.catalog.load()
            try repository.catalog.reconcile(hosts, favorites: Set(defaults.stringArray(forKey: "ion.ssh.favoriteAliases") ?? []), recent: defaults.stringArray(forKey: "ion.ssh.recentAliases") ?? [])
            organizationRevision = UUID()
        } catch SSHVaultError.locked where vaultLocked {
            // A locked encrypted catalog is a normal browser state, not a failed operation.
        } catch { errorMessage = error.localizedDescription }
        let remaining = selectedHosts.intersection(Set(hosts))
        if remaining != selectedHosts { chooseHosts(remaining) }
        if let selection, !hosts.contains(selection) { select(nil) }
        if let groupFilter, !groups.contains(where: { $0.id == groupFilter }) { self.groupFilter = nil }
    }

    func select(_ host: SSHHost?) {
        selection = host
        resolved = nil
        errorMessage = nil
        isResolving = host != nil
        resolutionGeneration = UUID()
        let generation = resolutionGeneration
        guard let host else { return }
        Task {
            defer { if generation == resolutionGeneration { isResolving = false } }
            do {
                let value = try await repository.resolve(host)
                guard generation == resolutionGeneration else { return }
                resolved = value
                connectionHints[host.id] = value.hostname + " " + value.user
                destinationSummaries[host.id] = value.user.isEmpty ? value.hostname : value.user + "@" + value.hostname
            } catch {
                guard generation == resolutionGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func recordConnection(_ host: SSHHost) {
        // Recording recency must not unlock the vault for an external connection.
        guard !vaultLocked else { return }
        changeOrganization(host) { $0.lastConnected = Date() }
    }

    func toggleFavorite(_ host: SSHHost) {
        changeOrganization(host) { $0.favorite.toggle() }
    }

    func chooseHosts(_ hosts: Set<SSHHost>) {
        selectedHosts = hosts
        select(hosts.count == 1 ? hosts.first : nil)
    }

    private func changeOrganization(_ host: SSHHost, change: (inout SSHHostRecord) -> Void) {
        if vaultLocked { openVault(); return }
        guard !operationBusy, let record = organization(host) else { return }
        do { try repository.catalog.update(record.id, change); organizationRevision = UUID() } catch { errorMessage = error.localizedDescription }
    }

    var selectedGroupDescription: String {
        let ids = Set(selectedHosts.map { organization($0)?.groupID?.uuidString ?? "ungrouped" })
        guard ids.count == 1, let value = ids.first else { return L10n.tr("Current: Multiple groups") }
        return L10n.tr("Current: ") + (UUID(uuidString: value).map { groupPath($0) } ?? L10n.tr("Ungrouped"))
    }

    func moveGroupTitle(_ id: UUID?) -> String {
        let current = !selectedHosts.isEmpty && selectedHosts.allSatisfy { organization($0)?.groupID == id }
        return (current ? "✓ " : "") + (id.map { groupPath($0) } ?? L10n.tr("Move to Ungrouped"))
    }

    func moveSelection(to group: UUID?) {
        do { try assignHosts(selectedHosts, to: group) } catch { errorMessage = error.localizedDescription }
    }

    func assignHosts(_ chosen: Set<SSHHost>, to group: UUID?) throws {
        guard !vaultLocked else { throw SSHVaultError.locked }
        guard !operationBusy, !chosen.isEmpty else { return }
        let current = Set(hosts)
        guard chosen.isSubset(of: current) else { throw SSHCatalogError.invalid(L10n.tr("The host list changed. Choose the hosts again.")) }
        let ids = Set(chosen.compactMap { organization($0)?.id })
        guard ids.count == chosen.count else { throw SSHCatalogError.invalid("Some host organization data is unavailable. Reload hosts before moving them.") }
        try repository.catalog.assign(ids, group: group)
        errorMessage = nil
        organizationRevision = UUID()
        let destination = group == nil ? L10n.tr("Ungrouped") : "“" + groupPath(group) + "”"
        let message = ids.count == 1
            ? L10n.tr("Moved one host to \(destination).")
            : L10n.tr("Moved \(ids.count) hosts to \(destination).")
        groupFeedback = SSHGroupFeedback(message: message, destination: group, offersNavigation: true)
        retainVisibleSelection()
    }

    func applyBulkTags() {
        guard !operationBusy else { return }
        do {
            try repository.catalog.setTags(Set(selectedHosts.compactMap { organization($0)?.id }), tags: bulkTags)
            organizationRevision = UUID(); showingBulkTags = false
        } catch { errorMessage = error.localizedDescription }
    }

    var groupRows: [SSHGroupSummary] {
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        var counts: [UUID: Int] = [:]
        for host in repository.catalog.document.hosts {
            var id = host.groupID, seen = Set<UUID>()
            while let value = id, seen.insert(value).inserted, let group = byID[value] {
                counts[value, default: 0] += 1
                id = group.parentID
            }
        }
        return groups.map { group in
            var parent = group.parentID, depth = 0, seen: Set<UUID> = [group.id]
            while let value = parent, seen.insert(value).inserted, let ancestor = byID[value] {
                depth += 1; parent = ancestor.parentID
            }
            return SSHGroupSummary(group: group, path: groupPath(group.id), depth: depth, hostCount: counts[group.id, default: 0])
        }
    }

    var emptySelectedGroup: SSHHostGroup? {
        guard query.isEmpty, filter == .all, let groupFilter,
              let row = groupRows.first(where: { $0.id == groupFilter }), row.hostCount == 0 else { return nil }
        return row.group
    }

    func viewGroup(_ id: UUID?) {
        query = ""; filter = .all; groupFilter = id; onlyUngrouped = id == nil
        retainVisibleSelection()
    }

    func showFeedbackGroup() {
        guard let feedback = groupFeedback, feedback.offersNavigation else { return }
        viewGroup(feedback.destination)
        groupFeedback = nil
    }

    func createGroup(parent: UUID? = nil) {
        guard !vaultLocked, !operationBusy else { return }
        groupEditor = SSHGroupEditorDraft(.init(name: "", parentID: parent), isNew: true)
        groupManagementError = nil
    }

    func editGroup() { editGroup(id: groupFilter) }

    func editGroup(id: UUID?) {
        guard !vaultLocked, !operationBusy, let id, let group = groups.first(where: { $0.id == id }) else { return }
        groupEditor = SSHGroupEditorDraft(group)
        groupManagementError = nil
    }

    func saveGroup() {
        guard let draft = groupEditor, !operationBusy else { return }
        do {
            guard !vaultLocked else { throw SSHVaultError.locked }
            guard draft.isNew || groups.contains(where: { $0.id == draft.id }) else { throw SSHCatalogError.invalid(L10n.tr("This group no longer exists. Reload and try again.")) }
            guard !groups.contains(where: { $0.id != draft.id && $0.parentID == draft.parentID && $0.name.localizedCaseInsensitiveCompare(draft.value.name) == .orderedSame }) else {
                throw SSHCatalogError.invalid(L10n.tr("A group with this name already exists at this level. Choose another name."))
            }
            try repository.catalog.saveGroup(draft.value)
            organizationRevision = UUID(); groupEditor = nil; managedGroupID = draft.id; errorMessage = nil
            if !showingGroupManager { viewGroup(draft.id) }
            let message = draft.isNew
                ? L10n.tr("Created group “\(groupPath(draft.id))”.")
                : L10n.tr("Updated group “\(groupPath(draft.id))”.")
            groupFeedback = SSHGroupFeedback(message: message, destination: draft.id, offersNavigation: true)
            groupManagementError = nil
        } catch { draft.errorMessage = error.localizedDescription }
    }

    func requestGroupDeletion(_ id: UUID?) {
        guard !vaultLocked, !operationBusy, let id else { return }
        pendingGroupDeletion = groups.first { $0.id == id }
        groupManagementError = nil
    }

    func groupDeletionMessage(_ group: SSHHostGroup) -> String {
        let path = groupPath(group.id)
        let parent = group.parentID.map { "“" + groupPath($0) + "”" }
        return parent.map { L10n.tr("Connections and child groups in “\(path)” will move to \($0). SSH connections and credentials will not be deleted.") }
            ?? L10n.tr("Connections in “\(path)” will become Ungrouped. Its child groups will become top-level groups. SSH connections and credentials will not be deleted.")
    }

    func deleteGroup(_ confirmed: SSHHostGroup? = nil) {
        guard let group = confirmed ?? pendingGroupDeletion, !operationBusy else { return }
        pendingGroupDeletion = nil
        do {
            guard !vaultLocked else { throw SSHVaultError.locked }
            guard groups.first(where: { $0.id == group.id }) == group else { throw SSHCatalogError.invalid(L10n.tr("The group changed. Review it before deleting again.")) }
            let path = groupPath(group.id)
            try repository.catalog.deleteGroup(group.id)
            if groupFilter == group.id { groupFilter = group.parentID; onlyUngrouped = false }
            managedGroupID = group.parentID
            organizationRevision = UUID()
            groupFeedback = SSHGroupFeedback(message: L10n.tr("Deleted group “\(path)”. Connections were kept."), destination: group.parentID, offersNavigation: false)
            groupManagementError = nil; errorMessage = nil
        } catch {
            if showingGroupManager { groupManagementError = error.localizedDescription } else { errorMessage = error.localizedDescription }
        }
    }

    func showGroupManager() {
        guard groupEditor == nil, groupAssignmentTarget == nil else { return }
        managedGroupID = groupFilter
        showingGroupManager = true
        if groupManagerController == nil { groupManagerController = SSHGroupManagerController(model: self) }
        groupManagerController?.showWindow(nil)
        groupManagerController?.window?.makeKeyAndOrderFront(nil)
    }

    func closeGroupManager() { groupManagerController?.close() }

    func groupManagerDidClose() {
        showingGroupManager = false; groupManagerController = nil
        groupManagementError = nil
    }

    func previewImport() {
        let panel = NSOpenPanel(); WindowAppearanceCoordinator.prepareModal(panel); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
            guard size <= 1024 * 1024 else { throw SSHCatalogError.invalid(L10n.tr("Import is limited to 1 MiB.")) }
            importDraft = SSHImportDraft(try SSHHostImportPreview(text: String(contentsOf: url, encoding: .utf8)))
        } catch { errorMessage = error.localizedDescription }
    }

    func confirmImport() {
        guard let draft = importDraft, !operationBusy else { return }
        operationBusy = true
        Task {
            defer { operationBusy = false }
            do {
                try await repository.importHosts(draft.rows.filter { $0.selected && $0.warning == nil }.map(\.host), groupID: groupFilter)
                importDraft = nil; operationBusy = false; reload()
            } catch { draft.errorMessage = error.localizedDescription }
        }
    }

    func undoImport() {
        guard !operationBusy else { return }
        do { try repository.revertImport(); reload() } catch { errorMessage = error.localizedDescription }
    }

    func exportManagedHosts() {
        let panel = NSSavePanel(); WindowAppearanceCoordinator.prepareModal(panel); panel.nameFieldStringValue = "ion-hosts.conf"
        panel.title = L10n.tr("Export Plaintext OpenSSH Configuration")
        panel.message = L10n.tr("Addresses, usernames and local key paths are exported without encryption. Passwords and private-key contents are excluded.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let selected = selectedHosts.isEmpty ? repository.managedHosts() : repository.managedHosts().filter { host in selectedHosts.contains { $0.managed && $0.alias == host.alias } }
            try SSHHostStore.renderManagedHosts(selected).write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { errorMessage = error.localizedDescription }
    }

    func connectBestMatch() {
        if let selection, filteredHosts.contains(selection) {
            connectInCurrentTerminal(selection)
        } else if let first = filteredHosts.first {
            select(first)
            connectInCurrentTerminal(first)
        }
    }

    func createHost() {
        if vaultLocked { openVault(); return }
        let draft = SSHHostEditorDraft(); draft.groupID = groupFilter; editor = draft
        recordEditorInteraction()
    }

    func editSelectedHost() {
        guard let selection else { return }
        editHost(selection)
    }

    func editHost(_ selectedHost: SSHHost) {
        if vaultLocked { openVault(); return }
        let draft = SSHHostEditorDraft(host: selectedHost.managed ? repository.managedHost(alias: selectedHost.alias) : nil,
                                       organization: organization(selectedHost), external: selectedHost.managed ? nil : selectedHost)
        if let profile = repository.profile(alias: selectedHost.alias) {
            draft.authentication = profile.authentication
            draft.password = profile.password ?? ""; draft.rememberPassword = profile.password != nil
            draft.keyPassphrase = profile.keyPassphrase ?? ""; draft.rememberPassphrase = profile.keyPassphrase != nil
            draft.syncCredentials = profile.syncCredentials == true
        }
        editor = draft
        recordEditorInteraction()
    }

    func openSelectedSource() {
        guard let selection else { return }
        openSource(for: selection)
    }

    func openSource(for host: SSHHost) {
        NSWorkspace.shared.activateFileViewerSelecting([host.source])
    }

    func saveEditor() {
        guard let editor, !editor.saving, !operationBusy else { return }
        operationBusy = true
        editor.saving = true
        editor.errorMessage = nil
        Task {
            defer { operationBusy = false }
            do {
                var organization = editor.organization ?? SSHHostRecord(alias: editor.value.alias, source: store.managedConfigURL.standardizedFileURL.path, origin: .managed)
                organization.displayName = editor.displayName.trimmingCharacters(in: .whitespaces)
                organization.groupID = editor.groupID; organization.tags = SSHHostCatalog.tags(editor.tags)
                if let external = editor.externalHost, let id = self.organization(external)?.id {
                    try repository.catalog.update(id) { $0.displayName = organization.displayName; $0.groupID = organization.groupID; $0.tags = organization.tags }
                } else {
                    var profile = SSHVaultHost(connection: editor.value, authentication: editor.authentication)
                    profile.syncCredentials = editor.syncCredentials
                    if editor.rememberPassword && editor.authentication == .password { profile.password = editor.password }
                    if editor.rememberPassphrase && editor.authentication == .privateKey { profile.keyPassphrase = editor.keyPassphrase }
                    try await repository.save(editor.value, replacing: editor.originalAlias, organization: organization, profile: profile)
                }
                let alias = editor.value.alias
                self.editor = nil
                operationBusy = false
                reload()
                let host = hosts.first { $0.alias == (editor.externalHost?.alias ?? alias) }
                chooseHosts(Set(host.map { [$0] } ?? []))
            } catch {
                editor.errorMessage = error.localizedDescription
                editor.saving = false
            }
        }
    }

    func requestDeleteSelectedHost() {
        guard let selection, selection.managed else { return }
        requestDelete(selection)
    }

    func requestDelete(_ host: SSHHost) {
        guard host.managed else { return }
        pendingDeletion = host
    }

    func confirmDelete() {
        guard let host = pendingDeletion, !operationBusy else { return }
        pendingDeletion = nil; operationBusy = true
        Task {
            defer { operationBusy = false }
            do {
                try await repository.delete(host)
                selection = nil; resolved = nil
                operationBusy = false; reload()
            } catch { errorMessage = error.localizedDescription }
        }
    }

    deinit {
        if let vaultObserver { NotificationCenter.default.removeObserver(vaultObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
    }

}

struct SSHHostManagerView: View {
    @StateObject var model: SSHHostManagerModel
    @Environment(\.controlActiveState) private var controlActiveState
    @FocusState private var searchFocused: Bool
    @State private var collapsedGroups: Set<UUID> = []
    @State private var sortByName = true
    @State private var importExportHovered = false

    var body: some View {
        hostBrowser
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 940, minHeight: 580)
        .onAppear(perform: model.reload)
        .sheet(item: $model.editor) { editor in
            SSHHostEditorView(editor: editor, encrypted: model.repository.vault.unlocked, groups: model.groups, groupPath: model.groupPath, save: model.saveEditor) {
                model.editor = nil
            }
        }
        .sheet(isPresented: $model.showingVault) { SSHVaultView(repository: model.repository, initialPage: model.vaultPage) { model.showingVault = false; model.reload() } }
        .modifier(SSHGroupDialogs(model: model, managing: false))
        .sheet(item: $model.importDraft) { draft in
            SSHImportPreviewView(draft: draft, encrypted: model.repository.vault.unlocked, existing: Set(model.hosts.map(\.alias)), busy: model.operationBusy, confirm: model.confirmImport) { model.importDraft = nil }
        }
        .alert(L10n.tr("Replace tags for \(model.selectedHosts.count) hosts"), isPresented: $model.showingBulkTags) {
            TextField(L10n.tr("Tags, separated by commas"), text: $model.bulkTags)
            Button(L10n.tr("Apply"), action: model.applyBulkTags)
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: { Text(L10n.tr("This replaces the selected hosts' tags. Leave empty to clear them.")) }
        .confirmationDialog(
            L10n.tr("Delete SSH Host?"),
            isPresented: Binding(
                get: { model.pendingDeletion != nil },
                set: { if !$0 { model.pendingDeletion = nil } }
            ),
            presenting: model.pendingDeletion
        ) { host in
            Button(L10n.tr("Delete \(host.alias)"), role: .destructive, action: model.confirmDelete)
            Button(L10n.tr("Cancel"), role: .cancel) { model.pendingDeletion = nil }
        } message: { host in
            Text(model.repository.vault.exists ? L10n.tr("This removes the connection from the encrypted vault. Retained legacy plaintext copies are not changed.") : L10n.tr("This removes \(host.alias) from Ion's managed SSH config. A backup is kept in ~/.ssh/ion-backups/ion.conf.bak."))
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Button { searchFocused = true } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: .command)
            .help(L10n.tr("Search hosts, groups or tags (⌘F)"))
            .accessibilityLabel(L10n.tr("Focus host search"))
            TextField(L10n.tr("Search hosts…"), text: $model.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit(connectVisibleHost)
                .accessibilityLabel(L10n.tr("Search hosts, groups or tags"))
            Button { model.query = ""; searchFocused = true } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(model.query.isEmpty ? 0 : 1)
            .disabled(model.query.isEmpty)
            .accessibilityLabel(L10n.tr("Clear host search"))
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .auxiliarySurface(field: true, cornerRadius: 8)
    }

    private var vaultStatus: String {
        switch model.vaultAccess {
        case .notCreated: return L10n.tr("Not created")
        case .unlocked: return L10n.tr("Unlocked")
        case .lockedWithPassword, .lockedWithSystemAuthentication: return L10n.tr("Locked")
        }
    }

    private var usesLocalAuthentication: Bool { model.repository.vault.localUnlockEnabled }

    private var vaultControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(systemName: model.vaultLocked ? "lock.shield" : (model.repository.vault.unlocked ? "lock.open" : "lock"))
                    .font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 16)
                Text(L10n.tr("Vault")).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Button(action: model.openVaultSecurity) {
                    Image(systemName: "gearshape").frame(width: 18, height: 18)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help(L10n.tr("Vault Settings…"))
                .accessibilityLabel(L10n.tr("Vault Settings…"))
            }
            HStack(spacing: 6) {
                Text(vaultStatus).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).help(vaultStatus)
                Spacer(minLength: 0)
                vaultCompactAction
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: true, vertical: false)
            }.frame(minHeight: 20)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .auxiliarySurface(cornerRadius: 8)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var vaultCompactAction: some View {
        switch model.vaultAccess {
        case .notCreated:
            Button(L10n.tr("Create")) { model.openVault() }
                .help(L10n.tr("Create Vault")).accessibilityLabel(L10n.tr("Create Vault"))
        case .unlocked:
            Button(action: model.openVaultSecurity) {
                HStack(spacing: 4) {
                    if usesLocalAuthentication { Image(systemName: "touchid") }
                    Text(L10n.tr("Manage…"))
                }
            }
            .help(usesLocalAuthentication ? L10n.tr("Touch ID or Mac password enabled") : L10n.tr("Local authentication"))
            .accessibilityLabel(L10n.tr("Local authentication"))
        case .lockedWithPassword, .lockedWithSystemAuthentication:
            Button {
                if usesLocalAuthentication { model.unlockForConnections() } else { model.openVault() }
            } label: {
                Label(L10n.tr("Unlock"), systemImage: usesLocalAuthentication ? "touchid" : "key")
            }
            .disabled(model.connecting)
            .help(usesLocalAuthentication ? L10n.tr("Unlock with Touch ID / Mac Password") : L10n.tr("Unlock with Vault Password"))
            .accessibilityLabel(usesLocalAuthentication ? L10n.tr("Unlock with Touch ID / Mac Password") : L10n.tr("Unlock with Vault Password"))
            .contextMenu { Button(L10n.tr("Unlock with Vault Password")) { model.openVault() } }
        }
    }

    private var scopeTitle: String {
        if let id = model.groupFilter { return model.groups.first { $0.id == id }?.name ?? L10n.tr("SSH Hosts") }
        if model.onlyUngrouped { return L10n.tr("Ungrouped") }
        switch model.filter {
        case .all: return L10n.tr("All Hosts")
        case .favorites: return L10n.tr("Favorites")
        case .recent: return L10n.tr("Recent")
        }
    }

    private var visibleHosts: [SSHHost] {
        let hosts = model.filteredHosts
        guard sortByName, model.filter != .recent else { return hosts }
        return hosts.sorted {
            let comparison = model.displayName($0).localizedStandardCompare(model.displayName($1))
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    private func connectVisibleHost() {
        if let selection = model.selection, visibleHosts.contains(selection) {
            model.connectInCurrentTerminal(selection)
        } else if let first = visibleHosts.first {
            model.chooseHosts([first])
            model.connectInCurrentTerminal(first)
        }
    }

    private func chooseScope(_ filter: SSHHostFilter = .all, group: UUID? = nil, ungrouped: Bool = false) {
        model.filter = filter
        model.groupFilter = group
        model.onlyUngrouped = ungrouped
        model.retainVisibleSelection()
    }

    private func navigationRow(_ title: String, symbol: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        let foreground = selected && controlActiveState == .key ? Color(nsColor: .alternateSelectedControlTextColor) : Color.primary
        return Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.body).frame(width: 22)
                    .foregroundStyle(selected ? foreground : .secondary)
                Text(title).font(.body).foregroundStyle(foreground).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(selected ? foreground : .secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
            .padding(.horizontal, 10).frame(height: 36)
            .background {
                if selected {
                    AuxiliarySidebarMaterial(selection: true, emphasized: controlActiveState == .key)
                        .clipShape(RoundedRectangle(cornerRadius: 7)).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var visibleGroupRows: [SSHGroupSummary] {
        let parents = Dictionary(uniqueKeysWithValues: model.groups.map { ($0.id, $0.parentID) })
        return model.groupRows.filter { row in
            var parent = row.group.parentID
            var visited: Set<UUID> = []
            while let id = parent, visited.insert(id).inserted {
                if collapsedGroups.contains(id) { return false }
                parent = parents[id] ?? nil
            }
            return true
        }
    }

    private func groupRow(_ row: SSHGroupSummary) -> some View {
        let hasChildren = model.groups.contains { $0.parentID == row.id }
        return HStack(spacing: 0) {
            Button {
                if collapsedGroups.contains(row.id) { collapsedGroups.remove(row.id) } else { collapsedGroups.insert(row.id) }
            } label: {
                Image(systemName: collapsedGroups.contains(row.id) ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 16, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).opacity(hasChildren ? 1 : 0).disabled(!hasChildren)
            .accessibilityLabel(L10n.tr(collapsedGroups.contains(row.id) ? "Expand Group" : "Collapse Group"))
            navigationRow(row.group.name, symbol: "folder", count: row.hostCount,
                          selected: model.groupFilter == row.id) { chooseScope(group: row.id) }
        }
        .padding(.leading, CGFloat(min(row.depth, 6)) * 12)
        .help(row.path + L10n.tr(" · Includes subgroups"))
        .contextMenu {
            Button(L10n.tr("New Subgroup…")) { model.createGroup(parent: row.id) }
            Button(L10n.tr("Rename or Change Parent…")) { model.editGroup(id: row.id) }
            Button(L10n.tr("Choose Hosts…")) { model.groupAssignmentTarget = row.group }
            Button(L10n.tr("Delete Group…"), role: .destructive) { model.requestGroupDeletion(row.id) }
        }
        .disabled(model.vaultLocked || model.operationBusy)
    }

    private var navigationSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label {
                Text("Ion").font(.system(size: 20, weight: .semibold))
            } icon: {
                Image(systemName: "terminal.fill").font(.system(size: 21)).foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 18).padding(.top, 40).padding(.bottom, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("Hosts")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.bottom, 6)
                    navigationRow(L10n.tr("All Hosts"), symbol: "server.rack", count: model.hosts.count,
                                  selected: model.filter == .all && model.groupFilter == nil && !model.onlyUngrouped) { chooseScope() }
                    navigationRow(L10n.tr("Favorites"), symbol: "star", count: model.favoriteAliases.count,
                                  selected: model.filter == .favorites) { chooseScope(.favorites) }
                    navigationRow(L10n.tr("Recent"), symbol: "clock", count: model.recentAliases.count,
                                  selected: model.filter == .recent) { chooseScope(.recent) }
                    HStack {
                        Text(L10n.tr("Groups")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            Button(L10n.tr("New Top-Level Group…")) { model.createGroup() }
                            Button(L10n.tr("Manage Groups…"), action: model.showGroupManager)
                        } label: { Image(systemName: "plus") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help(L10n.tr("Manage Groups"))
                        .disabled(model.vaultLocked || model.operationBusy)
                    }.padding(.horizontal, 12).padding(.top, 25).padding(.bottom, 8)
                    ForEach(visibleGroupRows) { row in groupRow(row) }
                    navigationRow(L10n.tr("Ungrouped"), symbol: "folder", count: model.hosts.filter { model.organization($0)?.groupID == nil }.count,
                                  selected: model.onlyUngrouped) { chooseScope(ungrouped: true) }
                }.padding(.horizontal, 8)
            }
            VStack(spacing: 0) {
                Divider()
                Menu {
                    Button(L10n.tr("Import OpenSSH Configuration…"), action: model.previewImport)
                    Button(L10n.tr("Export Managed Connections (Plaintext)…"), action: model.exportManagedHosts)
                    Button(L10n.tr("Undo Last Import"), action: model.undoImport).disabled(!model.canUndoImport)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "arrow.up.arrow.down").font(.system(size: 12, weight: .regular))
                        Text(L10n.tr("Import / Export")).font(.system(size: 11, weight: .regular))
                        Spacer()
                        Image(systemName: "chevron.down").font(.system(size: 9))
                    }
                    .foregroundColor(importExportHovered ? Color(nsColor: .labelColor) : Color(nsColor: .secondaryLabelColor))
                    .frame(height: 38).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .tint(importExportHovered ? Color(nsColor: .labelColor) : Color(nsColor: .secondaryLabelColor))
                .onHover { importExportHovered = $0 }
                .disabled(model.operationBusy || model.vaultLocked)
                vaultControls
            }.font(.system(size: 13)).padding(.horizontal, 12)
        }
        .frame(minWidth: 160, idealWidth: 180, maxWidth: 180, maxHeight: .infinity)
        .background(AuxiliarySidebarMaterial().allowsHitTesting(false))
    }

    private var hostListHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(scopeTitle).font(.system(size: 18, weight: .semibold)).lineLimit(2)
                    Text(L10n.tr("\(visibleHosts.count) hosts")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Menu {
                    Button(L10n.tr("Reload Hosts"), action: model.reload)
                    Button(L10n.tr("Clear Filters"), action: model.clearFilters)
                    Button(L10n.tr("Manage Groups…"), action: model.showGroupManager).disabled(model.vaultLocked)
                } label: { Image(systemName: "ellipsis").frame(width: 20, height: 26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(L10n.tr("Host Actions"))
                Button(action: model.createHost) {
                    Image(systemName: "plus").frame(width: 10)
                }
                    .buttonStyle(AuxiliaryActionButtonStyle(primary: true, height: 32))
                    .help(L10n.tr("New Host"))
                    .accessibilityLabel(L10n.tr("New Host"))
                    .disabled(model.operationBusy || model.connecting)
            }
            searchField
            Menu {
                Picker(L10n.tr("Sort Hosts"), selection: $sortByName) {
                    Text(L10n.tr("Sort by Name")).tag(true)
                    Text(L10n.tr("Favorites and Recent First")).tag(false)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(L10n.tr(model.filter == .recent ? "Recent" : sortByName ? "Sort by Name" : "Favorites and Recent First"))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }.font(.caption).foregroundStyle(.secondary)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(model.filter == .recent)
            if model.vaultLocked {
                Label(L10n.tr("Vault locked"), systemImage: "lock")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 10)
    }

    private var hostBrowser: some View {
        let visibleHosts = visibleHosts
        let favorites = model.favoriteAliases
        return HSplitView {
            navigationSidebar
                .ignoresSafeArea(.container, edges: .top)
            VStack(spacing: 0) {
                hostListHeader
                List(visibleHosts, selection: Binding(
                    get: { model.selectedHosts },
                    set: model.chooseHosts
                )) { host in
                    SSHHostRow(
                        host: host,
                        favorite: favorites.contains(host.alias),
                        name: model.displayName(host), destination: model.destinationSummary(host),
                        sourceLabel: host.managed && model.repository.vault.exists ? L10n.tr("Encrypted vault") : L10n.tr("Config file")
                    )
                    .tag(host)
                    .listRowSeparator(.hidden)
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded { model.connectInCurrentTerminal(host) }
                    )
                    .contextMenu {
                        Button(L10n.tr("Connect in Current Terminal")) { model.connectInCurrentTerminal(host) }
                        Button(L10n.tr("Connect in New Window")) { model.connectInNewWindow(host) }
                        Divider()
                        Button(
                            model.favoriteAliases.contains(host.alias) ? L10n.tr("Remove Favorite") : L10n.tr("Add Favorite")
                        ) { model.toggleFavorite(host) }
                        Button(L10n.tr("Organize…")) { model.editHost(host) }
                        if host.managed {
                            Button(L10n.tr("Edit")) { model.editHost(host) }
                            Button(L10n.tr("Delete"), role: .destructive) { model.requestDelete(host) }
                        } else {
                            Button(L10n.tr("Open Source File")) { model.openSource(for: host) }
                        }
                    }
                }
                .overlay {
                    if visibleHosts.isEmpty && !model.vaultLocked {
                        VStack(spacing: 10) {
                            Image(systemName: model.vaultLocked ? "lock" : "magnifyingglass")
                                .font(.title2)
                            Text(model.vaultLocked && !model.hasActiveFilters ? L10n.tr("Vault Is Locked") : model.emptySelectedGroup != nil ? L10n.tr("Empty Group") : model.hosts.isEmpty && !model.hasActiveFilters ? L10n.tr("No SSH Hosts") : L10n.tr("No Matching Hosts"))
                                .font(.headline)
                            Text(model.vaultLocked ? L10n.tr("Unlock to show encrypted hosts. External hosts remain available.") : model.emptySelectedGroup != nil ? L10n.tr("Add a new host or move an existing one here.") : model.hasActiveFilters ? L10n.tr("Try another search or clear the filters.") : L10n.tr("Create a host or import an OpenSSH configuration."))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            if let group = model.emptySelectedGroup, !model.vaultLocked {
                                Text(L10n.tr("“\(group.name)” has no hosts yet.")).font(.callout).multilineTextAlignment(.center)
                                Button(L10n.tr("Add a New Host…"), action: model.createHost)
                                Button(L10n.tr("Choose Existing Hosts…")) { model.groupAssignmentTarget = group }
                                Button(L10n.tr("View All Hosts"), action: model.clearFilters)
                            } else if model.hasActiveFilters {
                                Button(L10n.tr("Clear Filters"), action: model.clearFilters)
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(AuxiliaryWindowStyle.contentBackground)
                    }

                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                Text(L10n.tr("Double-click a host to connect"))
                    .font(.system(size: 11)).foregroundStyle(.tertiary).padding(12)
            }
            .frame(minWidth: 230, idealWidth: 250, maxWidth: 260, maxHeight: .infinity)
            .background(AuxiliaryWindowStyle.contentBackground)
            .ignoresSafeArea(.container, edges: .top)
            hostDetail
                .frame(minWidth: 430, maxWidth: .infinity, maxHeight: .infinity)
                .background(AuxiliaryWindowStyle.contentBackground)
                .ignoresSafeArea(.container, edges: .top)
                .safeAreaInset(edge: .bottom) {
                    if model.connecting {
                        HStack { ProgressView().controlSize(.small); Text(L10n.tr("Preparing connection / waiting for vault unlock…")); Button(L10n.tr("Cancel"), action: model.cancelConnection) }.padding(8)
                    }
                    if model.errorMessage == nil, let feedback = model.groupFeedback {
                        SSHGroupFeedbackView(feedback: feedback, navigate: model.showFeedbackGroup) { model.groupFeedback = nil }
                    }
                    if let error = model.errorMessage {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
                            Text(error).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            Button { model.errorMessage = nil } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).help(L10n.tr("Dismiss error")).accessibilityLabel(L10n.tr("Dismiss error"))
                        }
                        .padding(12)
                        .background(.background)
                    }
                }
        }
        .onChange(of: visibleHosts.map(\.id)) { _ in model.retainVisibleSelection() }
        .onChange(of: model.groupFilter) { id in
            var parent = model.groups.first { $0.id == id }?.parentID
            var visited: Set<UUID> = []
            while let value = parent, visited.insert(value).inserted {
                collapsedGroups.remove(value)
                parent = model.groups.first { $0.id == value }?.parentID
            }
        }
    }

    private var hostDetail: some View {
        Group {
            if model.selectedHosts.count > 1 {
                multiSelectionDetail
            } else if let host = model.selection {
                SSHHostDetailView(host: host, model: model).id(host)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: model.vaultLocked ? (usesLocalAuthentication ? "touchid" : "lock.shield") : "server.rack")
                        .font(.system(size: 32, weight: .light)).padding(.bottom, 4)
                    Text(model.vaultLocked ? L10n.tr("Unlock Your Connections") : L10n.tr("Select a Host")).font(.title3.weight(.semibold))
                    Text(model.vaultLocked ? L10n.tr("Your encrypted connections are hidden until the vault is unlocked.") : L10n.tr("Choose a host to view details, or double-click to connect."))
                        .font(.callout).multilineTextAlignment(.center)
                    if model.vaultLocked {
                        if usesLocalAuthentication {
                            Button(action: model.unlockForConnections) {
                                Label(L10n.tr("Unlock with Touch ID / Mac Password"), systemImage: "touchid")
                            }.buttonStyle(AuxiliaryActionButtonStyle(primary: true, height: 32)).disabled(model.connecting)
                        }
                        Button(L10n.tr("Unlock with Vault Password")) { model.openVault() }
                            .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                        Button(L10n.tr("Vault Settings…"), action: model.openVaultSecurity)
                            .buttonStyle(.plain).font(.caption)
                    } else if model.hosts.isEmpty {
                        Button(L10n.tr("New Host…"), action: model.createHost).buttonStyle(.borderedProminent)
                        Button(L10n.tr("Import OpenSSH Configuration…"), action: model.previewImport)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var multiSelectionDetail: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label(L10n.tr("\(model.selectedHosts.count) Hosts Selected"), systemImage: "server.rack")
                .font(.title2.weight(.semibold))
            Text(L10n.tr("Move the selected hosts to a group or replace their tags. Connection settings remain unchanged."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Menu(L10n.tr("Move to Group")) {
                    Text(model.selectedGroupDescription)
                    Button(model.moveGroupTitle(nil)) { model.moveSelection(to: nil) }
                    ForEach(model.groups) { group in
                        Button(model.moveGroupTitle(group.id)) { model.moveSelection(to: group.id) }
                    }
                }
                Button(L10n.tr("Edit Tags…")) { model.bulkTags = ""; model.showingBulkTags = true }
            }
            .disabled(model.operationBusy || model.vaultLocked)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.selectedHosts.sorted { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }) { host in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.displayName(host)).font(.body.weight(.medium))
                            Text(model.destinationSummary(host)).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

}

/// Explicit AppKit segments keep adjacent actions inside one bezel; SwiftUI's
/// toolbar groups can expand mixed Menu/Button content into separate controls.
struct SSHHostToolbarSegments: NSViewRepresentable {
    struct Command {
        let title: String
        var enabled = true
        let action: () -> Void
    }

    struct Segment {
        let title: String
        let symbol: String
        var enabled = true
        var menu: [Command]?
        var action: () -> Void = {}
    }

    let title: String
    let segments: [Segment]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        makeControl(coordinator: context.coordinator)
    }

    func makeControl(coordinator: Coordinator) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentStyle = .rounded
        if #available(macOS 26.0, *) {
            control.borderShape = .capsule
        }
        control.trackingMode = .momentary
        control.controlSize = .large
        control.target = coordinator
        control.action = #selector(Coordinator.activate(_:))
        // Momentary controls clear selectedSegment on release. Dispatch once
        // while it is valid; menu segments are presented explicitly below.
        control.sendAction(on: .leftMouseDown)
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        configure(control, coordinator: context.coordinator)
    }

    func configure(_ control: NSSegmentedControl, coordinator: Coordinator) {
        coordinator.segments = segments
        coordinator.menus = []
        control.setAccessibilityLabel(title)
        control.segmentCount = segments.count
        let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular, scale: .medium)
            .applying(.preferringMonochrome())
        for (index, segment) in segments.enumerated() {
            let image = NSImage(systemSymbolName: segment.symbol, accessibilityDescription: segment.title)?
                .withSymbolConfiguration(symbolConfiguration)
            control.setImage(image, forSegment: index)
            control.setImageScaling(.scaleNone, forSegment: index)
            control.setLabel("", forSegment: index)
            control.setToolTip(segment.title, forSegment: index)
            control.setEnabled(segment.enabled, forSegment: index)
            control.setWidth(segment.menu == nil ? 44 : 48, forSegment: index)
            control.setShowsMenuIndicator(segment.menu != nil, forSegment: index)
            let menu = segment.menu.map { commands in
                let menu = NSMenu(title: segment.title)
                menu.autoenablesItems = false
                for command in commands {
                    let item = NSMenuItem(title: command.title, action: #selector(Coordinator.choose(_:)), keyEquivalent: "")
                    item.target = coordinator
                    item.isEnabled = command.enabled
                    item.representedObject = MenuAction(command.action)
                    menu.addItem(item)
                }
                return menu
            }
            coordinator.menus.append(menu)
            // A native segment with both a menu and a control action opens its
            // menu only on click-and-hold. Keep the indicator, but route a plain
            // click through the same action as keyboard/accessibility activation.
            control.setMenu(nil, forSegment: index)
        }
        control.invalidateIntrinsicContentSize()
    }

    final class MenuAction: NSObject {
        let perform: () -> Void
        init(_ perform: @escaping () -> Void) { self.perform = perform }
    }

    @MainActor final class Coordinator: NSObject {
        var segments: [Segment] = []
        var menus: [NSMenu?] = []
        var presentMenu: (NSMenu, NSPoint, NSView) -> Void = { menu, point, view in
            menu.popUp(positioning: nil, at: point, in: view)
        }

        @objc func activate(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            guard segments.indices.contains(index), segments[index].enabled else { return }
            sender.selectedSegment = -1
            if menus.indices.contains(index), let menu = menus[index] {
                let x = (0..<index).reduce(CGFloat.zero) { $0 + sender.width(forSegment: $1) }
                presentMenu(menu, NSPoint(x: x, y: sender.bounds.minY - 4), sender)
            } else {
                segments[index].action()
            }
        }

        @objc func choose(_ sender: NSMenuItem) {
            guard sender.isEnabled else { return }
            (sender.representedObject as? MenuAction)?.perform()
        }
    }
}

/// Allow the native popup to fill the sidebar instead of sizing to its title.
struct SSHHostGroupPicker: NSViewRepresentable {
    let choices: [(title: String, value: String)]
    @Binding var selection: String

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let control = NSPopUpButton(frame: .zero, pullsDown: false)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setAccessibilityLabel(L10n.tr("Filter by group"))
        control.target = context.coordinator
        control.action = #selector(Coordinator.select(_:))
        return control
    }

    func updateNSView(_ control: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.values = choices.map(\.value)
        let titles = choices.map(\.title)
        if control.itemTitles != titles {
            control.removeAllItems()
            // Menu items preserve duplicate display names; selection uses UUIDs.
            let menu = NSMenu()
            for title in titles { menu.addItem(withTitle: title, action: nil, keyEquivalent: "") }
            control.menu = menu
        }
        control.selectItem(at: choices.firstIndex { $0.value == selection } ?? 0)
        control.toolTip = control.titleOfSelectedItem
    }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<String>
        var values: [String] = []
        init(selection: Binding<String>) { self.selection = selection }
        @objc func select(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard values.indices.contains(index) else { return }
            selection.wrappedValue = values[index]
        }
    }
}

/// Tags take their natural width and wrap together without stretching into columns.
private struct SSHHostTagLayout: Layout {
    var spacing: CGFloat

    private func arrangement(_ subviews: Subviews, width: CGFloat) -> (CGSize, [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for view in subviews {
            let natural = view.sizeThatFits(.unspecified)
            let size = view.sizeThatFits(ProposedViewSize(width: min(natural.width, width), height: nil))
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), frames)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(subviews, width: max(1, proposal.width ?? 320)).0
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrangement(subviews, width: max(1, bounds.width)).1
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(frame.size))
        }
    }
}

struct SSHHostRow: View {
    let host: SSHHost
    let favorite: Bool
    let name: String
    let destination: String
    let sourceLabel: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "server.rack")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(name).font(.body.weight(.medium)).lineLimit(1).help(name)
                }
                Text(destination).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(destination)
            }
            Spacer(minLength: 4)
            if !host.managed {
                Image(systemName: "doc.text")
                    .font(.caption).foregroundStyle(.secondary)
                    .help(L10n.tr("External configuration · Read-only"))
                    .accessibilityLabel(L10n.tr("External configuration, read-only"))
            }
            if favorite {
                Image(systemName: "star.fill").font(.caption).foregroundStyle(.orange)
                    .accessibilityLabel(L10n.tr("Favorite"))
            }
        }
        .padding(.vertical, 8)
        .help(sourceLabel)
        .accessibilityElement(children: .combine)
        .accessibilityValue(sourceLabel)
    }
}

struct SSHHostDetailView: View {
    let host: SSHHost
    @ObservedObject var model: SSHHostManagerModel
    @ObservedObject private var sessions = SSHSessionManager.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(model.groupPath(model.organization(host)?.groupID).isEmpty ? L10n.tr("Ungrouped") : model.groupPath(model.organization(host)?.groupID))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                header
                connectionActions
                Divider()
                connectionDetails
                if !activeSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionTitle(L10n.tr("Active Connections"))
                        ForEach(activeSessions) { session in
                            Label(session.state.rawValue, systemImage: session.state == .ready ? "link" : "network")
                            Text(session.destination.map { "\($0.user)@\($0.hostname):\($0.port)" } ?? session.alias)
                                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
                organizationDetails
                Divider()
                DisclosureGroup(L10n.tr("Advanced & Configuration Source")) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let resolved = model.resolved {
                            detailRow("ProxyJump", resolved.proxyJump ?? L10n.tr("None"))
                            ForEach(Array(resolved.identityFiles.enumerated()), id: \.offset) { index, path in
                                detailRow(index == 0 ? L10n.tr("Identity file") : L10n.tr("Additional identity"), path)
                            }
                            if resolved.identityFiles.isEmpty { detailRow(L10n.tr("Identity file"), L10n.tr("OpenSSH default")) }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(host.managed && model.repository.vault.exists ? L10n.tr("Encrypted vault") : L10n.tr("Config file"))
                                .font(.callout).foregroundStyle(.secondary)
                            Text(host.managed && model.repository.vault.exists ? model.repository.vault.url.path : host.source.path)
                                .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        if host.managed {
                            Button(role: .destructive, action: model.requestDeleteSelectedHost) {
                                Label(L10n.tr("Delete Host…"), systemImage: "trash")
                            }.disabled(model.operationBusy || model.connecting)
                        } else {
                            Button(L10n.tr("Show Config File"), action: model.openSelectedSource)
                        }
                    }
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.callout)
            }
            .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "server.rack")
                .font(.system(size: 23, weight: .regular)).foregroundStyle(Color.accentColor)
                .frame(width: 46, height: 46)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 6) {
                Text(model.displayName(host)).font(.system(size: 23, weight: .semibold))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text((model.displayName(host) == host.alias ? "" : host.alias + " · ") + (model.resolved.map { "\($0.user)@\($0.hostname) · \($0.port)" } ?? model.destinationSummary(host)))
                    .font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !host.managed {
                    Label(L10n.tr("External configuration · Read-only"), systemImage: "doc.text")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button { model.toggleFavorite(host) } label: {
                Image(systemName: model.favoriteAliases.contains(host.alias) ? "star.fill" : "star")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 15))
            .foregroundStyle(model.favoriteAliases.contains(host.alias) ? Color.orange : .secondary)
            .help(model.favoriteAliases.contains(host.alias) ? L10n.tr("Remove Favorite") : L10n.tr("Add Favorite"))
            .accessibilityLabel(model.favoriteAliases.contains(host.alias) ? L10n.tr("Remove Favorite") : L10n.tr("Add Favorite"))
        }
    }

    private var connectionActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { connectButtons; Spacer(minLength: 0); editButton }
            VStack(alignment: .leading, spacing: 10) {
                connectButtons
                editButton
            }
        }
    }

    private var connectButtons: some View {
        HStack(spacing: 10) {
            Button(action: model.connectInCurrentTerminal) {
                Label(L10n.tr("Connect Here"), systemImage: "terminal")
            }
            .buttonStyle(AuxiliaryActionButtonStyle(primary: true, height: 32))
            .keyboardShortcut(.return, modifiers: [])
            Button(action: model.connectInNewWindow) {
                Label(L10n.tr("New Window"), systemImage: "macwindow.on.rectangle")
            }
            .buttonStyle(AuxiliaryActionButtonStyle(primary: false, height: 32))
        }
        .controlSize(.large)
        .disabled(model.connecting || model.operationBusy)
    }

    @ViewBuilder private var editButton: some View {
        if host.managed {
            Button(action: model.editSelectedHost) { Label(L10n.tr("Edit"), systemImage: "pencil") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .disabled(model.operationBusy || model.connecting)
        } else {
            Button(L10n.tr("Show Config File"), action: model.openSelectedSource)
        }
    }

    private var connectionDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(L10n.tr("Connection"))
            if model.isResolving {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L10n.tr("Resolving OpenSSH configuration…")).font(.callout) }
                    .foregroundStyle(.secondary)
            } else if let resolved = model.resolved {
                detailRow(L10n.tr("Host"), resolved.hostname, copyable: true)
                detailRow(L10n.tr("User"), resolved.user, copyable: true)
                detailRow(L10n.tr("Port"), String(resolved.port))
                detailRow(L10n.tr("Authentication"), authenticationTitle)
            } else {
                Text(L10n.tr("Connection details are unavailable. Reload hosts or edit the configuration to try again."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var organizationDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle(L10n.tr("Organization"))
                Spacer()
                Button(L10n.tr("Edit Organization…")) { model.editHost(host) }
                    .buttonStyle(.borderless)
            }
            let group = model.groupPath(model.organization(host)?.groupID)
            detailRow(L10n.tr("Group"), group.isEmpty ? L10n.tr("Ungrouped") : group)
            let tags = model.organization(host)?.tags ?? []
            HStack(alignment: .top, spacing: 12) {
                Text(L10n.tr("Tags")).font(.callout).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                if tags.isEmpty {
                    Text(L10n.tr("No tags")).font(.callout).foregroundStyle(.secondary)
                } else {
                    SSHHostTagLayout(spacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag).font(.system(size: 11)).textSelection(.enabled)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                }
            }.padding(.vertical, 6)
        }
    }

    private var authenticationTitle: String {
        switch model.repository.profile(alias: host.alias)?.authentication ?? .automatic {
        case .automatic: return L10n.tr("OpenSSH default")
        case .agent: return L10n.tr("SSH Agent")
        case .privateKey: return L10n.tr("Private key file")
        case .password: return L10n.tr("Password / interactive")
        }
    }

    private var activeSessions: [SSHSession] {
        sessions.sessions.values.filter { $0.alias == host.alias }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.headline)
    }

    private func detailRow(_ title: String, _ value: String, copyable: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title).font(.callout).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            Text(value).font(.callout).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if copyable { SSHHostCopyButton(value: value, title: title) }
        }
        .padding(.vertical, 5)
    }
}

private struct SSHHostCopyButton: View {
    let value: String
    let title: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(value, forType: .string)
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 16, height: 16)
        }
        .buttonStyle(.borderless)
        .help(copied ? L10n.tr("Copied") : L10n.tr("Copy ") + title)
        .accessibilityLabel(copied ? L10n.tr("Copied ") + title : L10n.tr("Copy ") + title)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }
}

struct SSHHostEditorView: View {
    @ObservedObject var editor: SSHHostEditorDraft
    let encrypted: Bool
    let groups: [SSHHostGroup]
    let groupPath: (UUID?) -> String
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editor.originalAlias == nil ? L10n.tr("New SSH Host") : L10n.tr("Edit SSH Host"))
                .font(.title2.bold())
            Form {
                Section(L10n.tr("Organization")) {
                    TextField(L10n.tr("Display name"), text: $editor.displayName, prompt: Text(L10n.tr("Optional")))
                    Picker(L10n.tr("Group"), selection: $editor.groupID) {
                        Text(L10n.tr("Ungrouped")).tag(Optional<UUID>.none)
                        ForEach(groups) { group in Text(groupPath(group.id)).tag(Optional(group.id)) }
                    }
                    TextField(L10n.tr("Tags"), text: $editor.tags, prompt: Text("production, database"))
                }
                if editor.externalHost == nil {
                Section(L10n.tr("Connection")) {
                    TextField(L10n.tr("Alias"), text: $editor.alias, prompt: Text("production"))
                    TextField(L10n.tr("Host name or IP"), text: $editor.hostname, prompt: Text("server.example.com"))
                    TextField(L10n.tr("User"), text: $editor.user, prompt: Text(L10n.tr("Optional")))
                    TextField(L10n.tr("Port"), value: $editor.port, format: .number)
                }
                Section(L10n.tr("Authentication and routing")) {
                    if encrypted {
                        Picker(L10n.tr("Authentication"), selection: $editor.authentication) {
                            Text(L10n.tr("OpenSSH default")).tag(SSHVaultHost.Authentication.automatic)
                            Text(L10n.tr("SSH Agent")).tag(SSHVaultHost.Authentication.agent)
                            Text(L10n.tr("Private key file")).tag(SSHVaultHost.Authentication.privateKey)
                            Text(L10n.tr("Password / interactive")).tag(SSHVaultHost.Authentication.password)
                        }
                        if editor.authentication == .password {
                            Toggle(L10n.tr("Save login password in vault"), isOn: $editor.rememberPassword)
                            if editor.rememberPassword { SecureField(L10n.tr("Login password"), text: $editor.password) }
                        }
                        if editor.authentication == .privateKey {
                            Toggle(L10n.tr("Save private-key passphrase in vault"), isOn: $editor.rememberPassphrase)
                            if editor.rememberPassphrase { SecureField(L10n.tr("Key passphrase"), text: $editor.keyPassphrase) }
                        }
                        if (editor.authentication == .password && editor.rememberPassword) || (editor.authentication == .privateKey && editor.rememberPassphrase) {
                            Toggle(L10n.tr("Allow this saved credential in encrypted cloud sync"), isOn: $editor.syncCredentials)
                                .help(L10n.tr("Off by default. Private-key files and one-time codes are never uploaded."))
                        }
                    }
                    HStack {
                        TextField(L10n.tr("Identity file"), text: $editor.identityFile, prompt: Text(L10n.tr("OpenSSH default")))
                        Button(L10n.tr("Choose…"), action: chooseIdentityFile)
                    }
                    TextField("ProxyJump", text: $editor.proxyJump, prompt: Text(L10n.tr("Optional bastion alias")))
                }
                }
            }
            Text(editor.externalHost == nil ? (encrypted ? L10n.tr("Connection settings and saved credentials are encrypted locally. Private-key files stay on this Mac; OTP codes are never saved.") : L10n.tr("Connection settings and organization are stored locally without encryption. Passwords and private-key contents are not stored.")) : L10n.tr("External SSH connection settings remain read-only. Organization changes are saved locally in Ion."))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let errorMessage = editor.errorMessage {
                Text(errorMessage).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button(L10n.tr("Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(editor.saving ? L10n.tr("Saving…") : L10n.tr("Save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(editor.saving || (editor.externalHost == nil && (editor.alias.isEmpty || editor.hostname.isEmpty)))
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func chooseIdentityFile() {
        let panel = NSOpenPanel(); WindowAppearanceCoordinator.prepareModal(panel)
        panel.title = L10n.tr("Choose SSH Identity File")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        editor.identityFile = url.path.hasPrefix(home + "/")
            ? "~/" + url.path.dropFirst(home.count + 1)
            : url.path
    }
}

@MainActor
enum SSHHostTextEditing {
    /// Resolve sheets through their owner so vault, group and host forms share
    /// native editing shortcuts without sending them to the terminal core.
    static func handleInSSHWindow(_ event: NSEvent, window: NSWindow?) -> Bool {
        guard owns(window) else { return false }
        return handle(event, in: window)
    }

    static func owns(_ window: NSWindow?) -> Bool {
        var owner = window
        while let current = owner {
            if current.windowController is SSHHostManagerController || current.windowController is SSHGroupManagerController {
                return true
            }
            owner = current.sheetParent
        }
        return false
    }

    static func handle(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard event.type == .keyDown, let window, let text = window.firstResponder as? NSTextView, text.isSelectable else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        guard flags == .command || flags == [.command, .shift] else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        // Keep secure field editors' native prohibition on exporting passwords.
        if key == "c" || key == "x", text.delegate is NSSecureTextField { return false }
        if flags.contains(.shift) {
            guard text.isEditable else { return false }
            switch key {
            case "v": text.pasteAsPlainText(nil)
            case "z": if text.undoManager?.canRedo == true { text.undoManager?.redo() }
            default: return false
            }
        } else {
            switch key {
            case "c": text.copy(nil)
            case "a": text.selectAll(nil)
            case "v":
                guard text.isEditable else { return false }
                text.paste(nil)
            case "x":
                guard text.isEditable else { return false }
                text.cut(nil)
            case "z":
                guard text.isEditable else { return false }
                if text.undoManager?.canUndo == true { text.undoManager?.undo() }
            default: return false
            }
        }
        return true
    }

    private static func isSecureEditor(_ text: NSTextView, in window: NSWindow) -> Bool {
        if text.delegate is NSSecureTextField { return true }
        // SwiftUI/AppKit may wrap the field-editor delegate. Match the owning
        // secure control instead of depending on that private delegate type.
        func containsOwner(_ view: NSView) -> Bool {
            if let secure = view as? NSSecureTextField, secure.currentEditor() === text { return true }
            return view.subviews.contains(where: containsOwner)
        }
        return window.contentView.map(containsOwner) ?? false
    }

}

@MainActor
final class SSHHostManagerController: NSWindowController {
    static let shared = SSHHostManagerController()

    private let model: SSHHostManagerModel
    private var editorInputMonitor: Any?

    private init() {
        let model = SSHHostManagerModel()
        self.model = model
        let window = NSWindow(contentViewController: NSHostingController(rootView: SSHHostManagerView(model: model)))
        window.title = L10n.tr("SSH Host Manager")
        WindowAppearanceCoordinator.shared.bind(window)
        AuxiliaryWindowChrome.applyToHostManager(window)
        super.init(window: window)
        window.delegate = self
        editorInputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.model.editor != nil, self.isEditorWindow(event.window ?? NSApp.keyWindow) else { return event }
                self.model.recordEditorInteraction()
                return event
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    private func isEditorWindow(_ candidate: NSWindow?) -> Bool {
        guard let candidate else { return false }
        var current: NSWindow? = candidate
        while let child = current {
            if child === window { return true }
            current = child.sheetParent
        }
        // Choose Identity File uses an application-modal panel.
        return candidate === NSApp.modalWindow
    }

    deinit {
        if let editorInputMonitor { NSEvent.removeMonitor(editorInputMonitor) }
    }

    func show() {
        showWindow(nil)
        window?.toolbar?.sizeMode = .regular
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension SSHHostManagerController: NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model.cancelConnection()
        sender.orderOut(nil)
        return false
    }
}

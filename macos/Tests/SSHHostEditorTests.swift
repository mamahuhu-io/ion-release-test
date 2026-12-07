import AppKit
import Foundation
import Testing
@testable import Ghostty

private final class HostEditorTestKeys: SSHVaultKeyStore {
    var values: [UUID: Data] = [:]
    func read(id: UUID) throws -> Data? { values[id] }
    func write(_ key: Data, id: UUID) throws { values[id] = key }
    func remove(id: UUID) throws { values.removeValue(forKey: id) }
}

@MainActor
private final class HostEditorTextSpy: NSTextView {
    var actions: [String] = []
    override func copy(_ sender: Any?) { actions.append("copy") }
    override func cut(_ sender: Any?) { actions.append("cut") }
    override func paste(_ sender: Any?) { actions.append("paste"); string = "/tmp/fixture/key" }
    override func pasteAsPlainText(_ sender: Any?) { actions.append("plain") }
    override func selectAll(_ sender: Any?) { actions.append("all") }
}

@MainActor
private final class HostEditorSecureField: NSSecureTextField, NSTextViewDelegate {}

@MainActor
private final class HostEditorTestClock {
    var now = ContinuousClock.now
    func sleep(until deadline: ContinuousClock.Instant) async throws {
        while now < deadline { try await Task.sleep(for: .milliseconds(1)) }
    }
    func advance(by duration: Duration) { now = now.advanced(by: duration) }
}

@MainActor
struct SSHHostEditorTests {
    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }

    private func fixture(idle: Double = 1, clock: HostEditorTestClock? = nil) async throws -> (URL, SSHHostManagerModel) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-host-editor-" + UUID().uuidString)
        let catalog = SSHHostCatalog(url: root.appendingPathComponent("catalog.json"))
        try catalog.load()
        let vault: SSHVault
        if let clock {
            vault = SSHVault(url: root.appendingPathComponent("vault.json"), keys: HostEditorTestKeys(), autoLockSeconds: idle,
                now: { clock.now }, sleepUntil: { try await clock.sleep(until: $0) })
        } else {
            vault = SSHVault(url: root.appendingPathComponent("vault.json"), keys: HostEditorTestKeys(), autoLockSeconds: idle)
        }
        let repo = SSHHostRepository(store: SSHHostStore(homeDirectory: root), catalog: catalog, vault: vault)
        try await repo.save(.init(alias: "editor-fixture", hostname: "192.0.2.10", user: "fixture"), replacing: nil, organization: nil)
        _ = try await repo.migrate(password: "host-editor-test-password-42")
        let model = SSHHostManagerModel(repository: repo)
        model.reload()
        return (root, model)
    }

    @Test func typingExtendsEditorIdleButIdleStillLocks() async throws {
        let clock = HostEditorTestClock()
        let (root, model) = try await fixture(clock: clock)
        defer { try? FileManager.default.removeItem(at: root) }
        model.createHost()
        let draft = try #require(model.editor)
        clock.advance(by: .milliseconds(600))
        draft.identityFile = "/tmp/fixture/key"
        model.recordEditorInteraction()
        clock.advance(by: .milliseconds(600))
        #expect(model.repository.vault.unlocked)
        #expect(model.editor === draft)
        clock.advance(by: .milliseconds(600))
        // Expiration and the notification observer run as separate MainActor tasks.
        // An expired deadline alone doesn't mean the observer has cleared the editor yet.
        try await waitFor { model.vaultLocked && model.editor == nil }
        #expect(model.vaultLocked)
        #expect(model.editor == nil)
        #expect(model.errorMessage?.contains(L10n.tr("The vault locked and closed the unsaved edit. Saved connections are still encrypted on this Mac. Unlock the vault to continue.")) == true)
        #expect(model.hosts.isEmpty)
        try await model.repository.vault.unlock(password: "host-editor-test-password-42")
        try await waitFor { model.hosts.map(\.alias) == ["editor-fixture"] }
        #expect(model.hosts.map(\.alias) == ["editor-fixture"])
    }

    @Test func unrelatedActivityDoesNotKeepVaultUnlocked() async throws {
        let (root, model) = try await fixture(idle: 0.25)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(model.editor == nil)
        model.recordEditorInteraction()
        try await Task.sleep(for: .milliseconds(350))
        #expect(model.vaultLocked)
    }

    @Test func explicitLockStillDiscardsSensitiveEditorAndCannotBeRevivedByInput() async throws {
        let (root, model) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        model.createHost()
        model.editor?.password = "never-save-this-editor-secret"
        model.repository.vault.lock()
        model.recordEditorInteraction()
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.vaultLocked && model.editor == nil)
        #expect(model.errorMessage?.contains(L10n.tr("The vault locked and closed the unsaved edit. Saved connections are still encrypted on this Mac. Unlock the vault to continue.")) == true)
        let disk = try Data(contentsOf: model.repository.vault.url)
        let serialized = try #require(String(data: disk, encoding: .utf8))
        #expect(!serialized.contains("never-save-this-editor-secret"))
    }

    @Test func multipleSelectionCancelsSingleHostDetailsAndCanReturnToOneHost() async throws {
        let (root, model) = try await fixture(idle: 60)
        defer { try? FileManager.default.removeItem(at: root) }
        try await model.repository.save(.init(alias: "second", hostname: "192.0.2.20", user: "tester"), replacing: nil, organization: nil)
        model.reload()
        let first = try #require(model.hosts.first { $0.alias == "editor-fixture" })
        let second = try #require(model.hosts.first { $0.alias == "second" })
        model.chooseHosts([first])
        model.chooseHosts([first, second])
        #expect(model.selection == nil)
        #expect(!model.isResolving)
        // A pending single-host resolution must not repopulate the batch page.
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.resolved == nil)
        #expect(model.selectedHosts.count == 2)
        model.chooseHosts([second])
        #expect(model.selection == second)
        model.chooseHosts([])
        #expect(model.selection == nil && model.resolved == nil)
    }

    @Test func filteringPrunesInvisibleSelectionAndClearingRestoresScope() async throws {
        let (root, model) = try await fixture(idle: 60)
        defer { try? FileManager.default.removeItem(at: root) }
        let host = try #require(model.hosts.first)
        model.chooseHosts([host])
        model.query = "not-a-matching-host"
        #expect(model.hasActiveFilters)
        #expect(model.filteredHosts.isEmpty)
        model.retainVisibleSelection()
        #expect(model.selectedHosts.isEmpty && model.selection == nil)
        model.filter = .favorites; model.onlyUngrouped = true; model.groupFilter = UUID()
        model.clearFilters()
        #expect(!model.hasActiveFilters)
        #expect(model.filteredHosts == [host])
        #expect(model.selectedHosts.isEmpty)
    }

    @Test func rowDestinationsUseLocalDataAndAreDiscardedOnLock() async throws {
        let (root, model) = try await fixture(idle: 60)
        defer { try? FileManager.default.removeItem(at: root) }
        let host = try #require(model.hosts.first)
        #expect(model.destinationSummary(host) == "fixture@192.0.2.10")
        #expect(!model.isResolving && model.resolved == nil)
        let external = SSHHost(alias: "external-alias", source: root.appendingPathComponent("external.conf"))
        #expect(model.destinationSummary(external) == "OpenSSH · external-alias")
        model.repository.vault.lock()
        model.vaultDidChange()
        #expect(model.vaultLocked)
        #expect(model.hosts.isEmpty)
        #expect(model.destinationSummary(host) == host.alias)
        #expect(model.selectedHosts.isEmpty && model.resolved == nil)
    }

    @Test func newGroupsAreExplicitlyTopLevelAndDuplicateSiblingNamesAreRejected() async throws {
        let (root, model) = try await fixture(idle: 60)
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = SSHHostGroup(name: "Production")
        try model.repository.catalog.saveGroup(parent)
        model.groupFilter = parent.id
        model.createGroup()
        let draft = try #require(model.groupEditor)
        #expect(draft.isNew && draft.parentID == nil)
        draft.name = " production "
        model.saveGroup()
        #expect(model.groupEditor === draft)
        #expect(draft.errorMessage?.contains(L10n.tr("A group with this name already exists at this level. Choose another name.")) == true)
        #expect(model.groups.count == 1)
        draft.name = "Testing"
        model.saveGroup()
        #expect(model.groupEditor == nil)
        #expect(model.groups.first { $0.name == "Testing" }?.parentID == nil)
        #expect(model.emptySelectedGroup?.name == "Testing")
        model.createGroup(parent: parent.id)
        #expect(model.groupEditor?.parentID == parent.id)
    }

    @Test func groupCountsIncludeDescendantsAndDeletionUsesReviewedGroupNotCurrentFilter() async throws {
        let (root, model) = try await fixture(idle: 60)
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = SSHHostGroup(name: "Work")
        let child = SSHHostGroup(name: "Web", parentID: parent.id)
        let descendant = SSHHostGroup(name: "Assets", parentID: child.id)
        for group in [parent, child, descendant] { try model.repository.catalog.saveGroup(group) }
        let host = try #require(model.hosts.first)
        let record = try #require(model.organization(host))
        try model.repository.catalog.assign([record.id], group: child.id)
        try await model.repository.save(.init(alias: "nested", hostname: "192.0.2.20", user: "fixture"), replacing: nil, organization: nil)
        model.reload()
        let nested = try #require(model.hosts.first { $0.alias == "nested" })
        let nestedRecord = try #require(model.organization(nested))
        try model.repository.catalog.assign([nestedRecord.id], group: descendant.id)
        #expect(model.groupRows.first { $0.id == parent.id }?.hostCount == 2)
        #expect(model.groupRows.first { $0.id == descendant.id }?.depth == 2)
        model.requestGroupDeletion(child.id)
        #expect(model.groupDeletionMessage(child).contains("“Work”"))
        model.groupFilter = parent.id
        model.deleteGroup()
        #expect(!model.groups.contains { $0.id == child.id })
        #expect(model.groups.contains { $0.id == parent.id })
        #expect(model.groups.first { $0.id == descendant.id }?.parentID == parent.id)
        #expect(model.organization(host)?.groupID == parent.id)
        #expect(model.organization(nested)?.groupID == descendant.id)
        #expect(model.groupRows.first { $0.id == parent.id }?.hostCount == 2)
    }

    @Test func movingHostsExplainsDisappearanceAndCanNavigateWithoutChangingSSHSettings() async throws {
        let (root, model) = try await fixture(idle: 60)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = SSHHostGroup(name: "Source"), target = SSHHostGroup(name: "Target")
        try model.repository.catalog.saveGroup(source)
        try model.repository.catalog.saveGroup(target)
        let host = try #require(model.hosts.first)
        let record = try #require(model.organization(host))
        try model.repository.catalog.assign([record.id], group: source.id)
        let before = model.repository.managedHosts()
        model.viewGroup(source.id)
        model.chooseHosts([host])
        #expect(model.selectedGroupDescription == (L10n.tr("Current: ") + "Source"))
        #expect(model.moveGroupTitle(source.id).hasPrefix("✓ "))
        model.moveSelection(to: target.id)
        #expect(model.selectedHosts.isEmpty)
        #expect(model.filteredHosts.isEmpty)
        #expect(model.groupFeedback?.destination == target.id)
        #expect(model.groupFeedback?.message.contains("Target") == true)
        model.showFeedbackGroup()
        #expect(model.filteredHosts == [host])
        #expect(model.groupFilter == target.id && model.query.isEmpty && model.filter == .all)
        #expect(model.repository.managedHosts() == before)
        #expect(model.groupFeedback == nil)
    }

    @Test func parentChoicesExcludeSelfAndEveryDescendant() {
        let parent = SSHHostGroup(name: "Work")
        let child = SSHHostGroup(name: "Web", parentID: parent.id)
        let descendant = SSHHostGroup(name: "Assets", parentID: child.id)
        let sibling = SSHHostGroup(name: "Other")
        let groups = [parent, child, descendant, sibling]
        #expect(SSHGroupEditorDraft(parent).allowedParents(groups).map(\.id) == [sibling.id])
        #expect(SSHGroupEditorDraft(child).allowedParents(groups).map(\.id) == [parent.id, sibling.id])
    }

    @Test func lockClosesGroupDraftsAndPendingActionsAndClearsFeedback() async throws {
        let (root, model) = try await fixture(idle: 60)
        defer { try? FileManager.default.removeItem(at: root) }
        let group = SSHHostGroup(name: "Private group")
        try model.repository.catalog.saveGroup(group)
        model.createGroup(parent: group.id)
        model.groupAssignmentTarget = group
        model.requestGroupDeletion(group.id)
        model.groupFeedback = SSHGroupFeedback(message: "Private group", destination: group.id, offersNavigation: true)
        #expect(model.repository.vault.syncEditing)
        model.repository.vault.lock()
        model.vaultDidChange()
        #expect(model.groupEditor == nil && model.groupAssignmentTarget == nil && model.pendingGroupDeletion == nil)
        #expect(model.groupFeedback == nil && model.managedGroupID == nil)
        #expect(!model.repository.vault.syncEditing)
    }

    private func textFixture() -> (NSWindow, HostEditorTextSpy) {
        _ = NSApplication.shared
        let text = HostEditorTextSpy(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        let window = NSWindow(contentRect: text.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = text
        window.makeFirstResponder(text)
        return (window, text)
    }

    private func key(_ character: String, flags: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                     timestamp: 0, windowNumber: 0, context: nil,
                                     characters: character, charactersIgnoringModifiers: character,
                                     isARepeat: false, keyCode: 0))
    }

    @Test func nativeTextClipboardShortcutsReachTheEditorWithoutUsingTheSystemClipboard() throws {
        let (window, text) = textFixture()
        for character in ["c", "v", "x", "a"] {
            #expect(SSHHostTextEditing.handle(try key(character), in: window))
        }
        #expect(text.actions == ["copy", "paste", "cut", "all"])
        #expect(text.string == "/tmp/fixture/key")
        #expect(SSHHostTextEditing.handle(try key("v", flags: [.command, .shift]), in: window))
        #expect(text.actions.last == "plain")
    }

    @Test func secureFieldsKeepCopyAndCutBlockedButAllowPasteAndSelection() throws {
        let (window, text) = textFixture()
        defer { window.close() }
        let secureField = HostEditorSecureField()
        text.delegate = secureField
        #expect(!SSHHostTextEditing.handle(try key("c"), in: window))
        #expect(!SSHHostTextEditing.handle(try key("x"), in: window))
        #expect(text.actions.isEmpty)
        #expect(SSHHostTextEditing.handle(try key("v"), in: window))
        #expect(SSHHostTextEditing.handle(try key("v", flags: [.command, .shift]), in: window))
        #expect(SSHHostTextEditing.handle(try key("a"), in: window))
        #expect(text.actions == ["paste", "plain", "all"])
    }

    @Test func nativeSecureFieldEditorDoesNotExportPasswordText() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = NSSecureTextField(frame: NSRect(x: 10, y: 10, width: 250, height: 24))
        field.stringValue = "synthetic secure test input"
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        #expect(window.firstResponder === editor)
        #expect(!SSHHostTextEditing.handle(try key("c"), in: window))
        #expect(!SSHHostTextEditing.handle(try key("x"), in: window))
        #expect(SSHHostTextEditing.handle(try key("a"), in: window))
        #expect(field.stringValue == "synthetic secure test input")
    }

    @Test func selectableReadOnlyTextCanBeCopiedWithoutAllowingMutation() throws {
        let (window, text) = textFixture()
        defer { window.close() }
        text.isEditable = false; text.isSelectable = true
        #expect(SSHHostTextEditing.handle(try key("c"), in: window))
        #expect(SSHHostTextEditing.handle(try key("a"), in: window))
        for character in ["v", "x", "z"] {
            #expect(!SSHHostTextEditing.handle(try key(character), in: window))
        }
        #expect(text.actions == ["copy", "all"])
    }

    @Test func groupWindowAndAttachedSheetsRouteEditingWithoutAHostDraft() async throws {
        let (root, model) = try await fixture(idle: 300)
        defer { model.repository.vault.lock(); try? FileManager.default.removeItem(at: root) }
        #expect(model.editor == nil)
        let controller = SSHGroupManagerController(model: model)
        let parent = try #require(controller.window)
        let (sheet, text) = textFixture()
        defer { parent.endSheet(sheet); sheet.close(); parent.close() }
        parent.beginSheet(sheet, completionHandler: nil)
        #expect(SSHHostTextEditing.owns(parent))
        #expect(SSHHostTextEditing.owns(sheet))
        #expect(SSHHostTextEditing.handleInSSHWindow(try key("c"), window: sheet))
        #expect(SSHHostTextEditing.handleInSSHWindow(try key("v"), window: sheet))
        #expect(text.actions == ["copy", "paste"])
        let (unrelated, otherText) = textFixture()
        defer { unrelated.close() }
        #expect(!SSHHostTextEditing.owns(unrelated))
        #expect(!SSHHostTextEditing.handleInSSHWindow(try key("c"), window: unrelated))
        #expect(otherText.actions.isEmpty)
    }

    @Test func undoAndRedoStayWithTheNativeTextEditor() throws {
        let (window, text) = textFixture()
        defer { window.close() }
        text.allowsUndo = true
        let manager = try #require(text.undoManager)
        var value = 1
        manager.registerUndo(withTarget: text) { editor in
            value = 0
            editor.undoManager?.registerUndo(withTarget: editor) { _ in value = 1 }
        }
        #expect(SSHHostTextEditing.handle(try key("z"), in: window))
        #expect(value == 0)
        #expect(SSHHostTextEditing.handle(try key("z", flags: [.command, .shift]), in: window))
        #expect(value == 1)
    }

    @Test func otherKeysAndNonTextRespondersAreNotConsumed() throws {
        let (window, text) = textFixture()
        #expect(!SSHHostTextEditing.handle(try key("q"), in: window))
        #expect(!SSHHostTextEditing.handle(try key("v", flags: [.command, .option]), in: window))
        #expect(!SSHHostTextEditing.handle(try key("v", flags: []), in: window))
        #expect(!SSHHostTextEditing.handle(try key("v"), in: nil))
        text.isEditable = false
        #expect(!SSHHostTextEditing.handle(try key("v"), in: window))
        #expect(text.actions.isEmpty)
    }
}

@MainActor
struct SSHHostToolbarTests {
    @Test func singleActivationOpensMenuAndExecutesOnlyChosenCommand() throws {
        _ = NSApplication.shared
        var actions: [String] = []
        var presented: NSMenu?
        let view = SSHHostToolbarSegments(title: "Test group", segments: [
            .init(title: "New Host", symbol: "plus") { actions.append("host") },
            .init(title: "Groups", symbol: "rectangle.3.group", menu: [
                .init(title: "New Group") { actions.append("group") },
                .init(title: "Disabled", enabled: false) { actions.append("disabled") },
            ]),
        ])
        let coordinator = view.makeCoordinator()
        coordinator.presentMenu = { menu, _, _ in presented = menu }
        let control = view.makeControl(coordinator: coordinator)
        view.configure(control, coordinator: coordinator)
        #expect(control.controlSize == .large)
        #expect(control.width(forSegment: 0) == 44)
        #expect(control.width(forSegment: 1) == 48)
        #expect(control.showsMenuIndicator(forSegment: 1))
        #expect(control.menu(forSegment: 1) == nil)
        #expect(control.sendAction(on: .leftMouseDown) == Int(NSEvent.EventTypeMask.leftMouseDown.rawValue))

        // Outside native mouse tracking, momentary controls immediately clear
        // programmatic selection. Hold an active segment to exercise target/action.
        control.trackingMode = .selectOne
        control.selectedSegment = 1
        #expect(control.selectedSegment == 1)
        #expect(control.sendAction(control.action, to: control.target))
        let menu = try #require(presented)
        #expect(actions.isEmpty)
        #expect(menu.items.map(\.title) == ["New Group", "Disabled"])
        #expect(!menu.items[1].isEnabled)
        menu.performActionForItem(at: 0)
        coordinator.choose(menu.items[1])
        #expect(actions == ["group"])
        #expect(control.selectedSegment == -1)

        presented = nil
        control.selectedSegment = 0
        #expect(control.sendAction(control.action, to: control.target))
        #expect(actions == ["group", "host"])
        #expect(presented == nil)
    }

    @Test func disabledAndReleasedSegmentsCannotRunOrOpenMenus() {
        _ = NSApplication.shared
        var calls = 0
        let view = SSHHostToolbarSegments(title: "Unavailable", segments: [
            .init(title: "Tags", symbol: "tag", enabled: false) { calls += 1 },
            .init(title: "Move", symbol: "folder", enabled: false, menu: [
                .init(title: "Group") { calls += 1 },
            ]),
        ])
        let coordinator = view.makeCoordinator()
        coordinator.presentMenu = { _, _, _ in calls += 1 }
        let control = view.makeControl(coordinator: coordinator)
        view.configure(control, coordinator: coordinator)
        control.trackingMode = .selectOne
        for index in [0, 1, -1] {
            control.selectedSegment = index
            coordinator.activate(control)
        }
        #expect(calls == 0)
        #expect(!control.isEnabled(forSegment: 0))
        #expect(!control.isEnabled(forSegment: 1))
    }
}

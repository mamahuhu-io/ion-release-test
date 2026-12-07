#if os(iOS)
  import SwiftUI
  import UniformTypeIdentifiers
  import CryptoKit

  private struct MobileEncryptedBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
      guard let bytes = configuration.file.regularFileContents, bytes.count <= 32 * 1024 * 1024 else {
        throw SSHVaultError.invalidFormat
      }
      self.bytes = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
      FileWrapper(regularFileWithContents: bytes)
    }
  }

  /// Backups remain encrypted; source bytes and local generation are reviewed before replacement.
  struct MobileBackupView: View {
    @ObservedObject var store: MobileHostStore
    @Environment(\.scenePhase) private var phase
    @State private var exporting = false
    @State private var importing = false
    @State private var document: MobileEncryptedBackupDocument?
    @State private var staged: URL?
    @State private var password = ""
    @State private var preview: SSHVaultBackupPreview?
    @State private var original: Data?
    @State private var originalGeneration: UUID?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
      Form {
        Section(L10n.tr("SSH 保险库")) {
          Button(L10n.tr("导出加密备份"), systemImage: "square.and.arrow.up") {
            do {
              document = try MobileEncryptedBackupDocument(bytes: store.vault.encryptedSnapshot())
              exporting = true
            } catch { message = error.localizedDescription }
          }.disabled(!store.vault.unlocked || busy)
          Button(L10n.tr("从加密备份恢复"), systemImage: "arrow.counterclockwise") {
            importing = true
          }.disabled(busy)
          Text(L10n.tr("备份不包含本机私钥和系统解锁能力。恢复前保留旧库的加密副本，恢复后暂停自动同步。"))
            .font(.footnote).foregroundStyle(.secondary)
        }
        if staged != nil {
          Section(L10n.tr("验证备份")) {
            SecureField(L10n.tr("备份的保险库密码"), text: $password)
              .onChange(of: password) { _, _ in preview = nil }
            if let preview {
              LabeledContent(L10n.tr("主机"), value: String(preview.hosts))
              LabeledContent(L10n.tr("分组"), value: String(preview.groups))
              Button(L10n.tr("确认替换本机保险库"), role: .destructive) { restore(preview) }
                .disabled(busy)
            } else {
              Button(L10n.tr("验证并预览")) { validate() }.disabled(password.isEmpty || busy)
            }
            Button(L10n.tr("取消")) { clear() }.disabled(busy)
          }
        }
        let backups = history
        if !backups.isEmpty {
          Section(L10n.tr("历史加密备份")) {
            ForEach(backups, id: \.path) { url in
              Button(url.lastPathComponent) {
                do {
                  document = try MobileEncryptedBackupDocument(bytes: boundedRead(url))
                  exporting = true
                } catch { message = error.localizedDescription }
              }
            }
          }
        }
        if busy { ProgressView() }
        if let message { Section { Text(message).textSelection(.enabled) } }
      }
      .navigationTitle(L10n.tr("备份与恢复"))
      .fileExporter(isPresented: $exporting, document: document, contentType: .data,
        defaultFilename: "Ion-vault.ionvault") { result in
          document = nil
          if case .failure(let error) = result { message = error.localizedDescription }
        }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
        do {
          clear()
          let source = try result.get()
          let scoped = source.startAccessingSecurityScopedResource()
          defer { if scoped { source.stopAccessingSecurityScopedResource() } }
          let bytes = try boundedRead(source)
          let destination = FileManager.default.temporaryDirectory.appendingPathComponent("Ion-backup-" + UUID().uuidString)
          try bytes.write(to: destination, options: [.atomic, .completeFileProtection])
          staged = destination
        } catch { message = error.localizedDescription }
      }
      .onChange(of: phase) { _, value in if value == .background && !importing && !exporting { clear() } }
      .onDisappear { clear() }
    }

    private var history: [URL] {
      let folder = store.vault.url.deletingLastPathComponent()
      return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.lastPathComponent.hasPrefix(store.vault.url.lastPathComponent + ".before-") }
        .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    private func boundedRead(_ url: URL) throws -> Data {
      guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
        size <= 32 * 1024 * 1024 else { throw SSHVaultError.invalidFormat }
      return try Data(contentsOf: url)
    }
    private func validate() {
      guard let staged else { return }
      busy = true
      Task { @MainActor in
        defer { busy = false }
        do {
          let generation = store.vault.generation
          let snapshot = store.vault.exists ? try boundedRead(store.vault.url) : nil
          let result = try await store.vault.previewBackup(from: staged, password: password)
          guard self.staged == staged, generation == store.vault.generation else { throw SSHVaultError.changed }
          original = snapshot; originalGeneration = generation; preview = result
        } catch { message = error.localizedDescription }
      }
    }
    private func restore(_ preview: SSHVaultBackupPreview) {
      guard let staged else { return }
      busy = true
      Task { @MainActor in
        defer { busy = false }
        do {
          guard store.vault.generation == originalGeneration,
            (store.vault.exists ? try boundedRead(store.vault.url) : nil) == original else { throw SSHVaultError.changed }
          store.cloud.suspend()
          try await store.vault.restore(from: staged, password: password,
            replaceExisting: store.vault.exists, expectedDigest: preview.digest)
          try store.vault.update(recordActivity: false) { $0.sync?.enabled = false }
          store.cloud.suspend()
          store.reloadVault()
          clear()
          message = L10n.tr("备份已恢复，自动同步已暂停。请核对主机和同步目标后再启用。")
        } catch { message = error.localizedDescription }
      }
    }
    private func clear() {
      password = ""; preview = nil; original = nil; originalGeneration = nil
      if let staged { try? FileManager.default.removeItem(at: staged) }
      staged = nil
    }
  }
#endif

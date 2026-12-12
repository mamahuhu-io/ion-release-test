#if os(iOS)
  import SwiftUI
  import UniformTypeIdentifiers
  import GhosttyKit
  import Security
  import UIKit

  struct MobileRootView: View {
    @StateObject private var store = MobileHostStore()
    @StateObject private var history = MobileSessionHistory()
    @Environment(\.scenePhase) private var phase
    @State private var hosts = false
    @State private var settings = false
    @State private var cloudSetup = false
    @State private var unlocking = false
    @State private var unlockHostID: UUID?
    @State private var editor: MobileHost?
    @State private var connecting: MobileHost?
    @State private var showingTerminal = false
    @State private var connectionID = UUID()
    @State private var connectionStatus: MobileConnectionState = .preparing
    @State private var automaticConnection = true
    @State private var pendingHost: MobileHost?
    @State private var selectedHost: MobileHost?

    var body: some View {
      ZStack {
        NavigationStack {
          List {
            if store.vault.exists && !store.vault.unlocked {
              Section {
                ContentUnavailableView(
                  L10n.tr("SSH 配置库已锁定"), systemImage: "lock.fill",
                  description: Text(L10n.tr("解锁后查看主机和最近连接。")))
                Button(L10n.tr("解锁 SSH 配置库"), systemImage: "lock.fill") { unlocking = true }
              }
            } else {
              if let host = connecting {
                Section(L10n.tr("当前会话")) {
                  Button {
                    showingTerminal = true
                  } label: {
                    VStack(alignment: .leading, spacing: 6) {
                      Label(host.title, systemImage: "terminal")
                      Text(connectionStatus.title).font(.caption).foregroundStyle(.secondary)
                      Text(L10n.tr("返回终端")).font(.caption)
                    }
                  }
                }
              } else {
                Section {
                  ContentUnavailableView(
                    L10n.tr("你的远程终端"), systemImage: "terminal",
                    description: Text(
                      store.hosts.isEmpty
                        ? L10n.tr("添加服务器或从 iCloud 同步主机，开始 SSH 会话。")
                        : L10n.tr("选择主机开始连接，终端会话会保留在这里。")))
                  Button(L10n.tr("新建 SSH 会话"), systemImage: "plus") { hosts = true }
                }
              }
              let recent = history.recentHosts(in: store.hosts)
              if !recent.isEmpty {
                Section(L10n.tr("最近连接")) { ForEach(recent) { host in hostButton(host) } }
              }
              let favorites = store.hosts.filter(\.favorite).sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
              }
              if !favorites.isEmpty {
                Section(L10n.tr("收藏主机")) { ForEach(favorites) { host in hostButton(host) } }
              }
              if recent.isEmpty && favorites.isEmpty && !store.hosts.isEmpty {
                Section(L10n.tr("可连接主机")) {
                  ForEach(Array(store.hosts.prefix(5))) { host in hostButton(host) }
                }
              }
              if store.hosts.isEmpty {
                Section {
                  Button(L10n.tr("添加 SSH 主机"), systemImage: "server.rack") { editor = MobileHost() }
                  Button(L10n.tr("从 iCloud 同步"), systemImage: "icloud") { cloudSetup = true }
                }
              }
            }
          }
          .navigationTitle(L10n.tr("终端会话"))
          .toolbar {
            ToolbarItem(placement: .topBarLeading) {
              Button(L10n.tr("设置"), systemImage: "gearshape") { settings = true }
            }
            ToolbarItem(placement: .topBarTrailing) {
              Button(L10n.tr("主机管理"), systemImage: "server.rack") { hosts = true }
            }
          }
        }
        .opacity(showingTerminal ? 0 : 1)
        .allowsHitTesting(!showingTerminal)
        .accessibilityHidden(showingTerminal)
        if let host = connecting {
          // Keep this view mounted while visiting the home screen. Its surface,
          // scrollback and SSH session must not be recreated by navigation.
          MobileConnectView(
            host: host, store: store, visible: showingTerminal, automatic: automaticConnection,
            onHome: { showingTerminal = false }, onClose: { closeSession() },
            onReconnect: { restartSession(host) },
            onEditCredentials: { restartSession(host, automatic: false) },
            onStatus: { status in
              connectionStatus = status
              if status == .connected { history.record(host.id) }
            }
          )
          .id(connectionID)
          .opacity(showingTerminal ? 1 : 0)
          .allowsHitTesting(showingTerminal)
          .accessibilityHidden(!showingTerminal)
        }
      }
      .preferredColorScheme(MobileTerminalSettings.load().palette == "light" ? .light : .dark)
      .sheet(
        isPresented: $hosts,
        onDismiss: {
          if let host = selectedHost {
            selectedHost = nil
            requestConnection(host)
          }
        },
        content: {
          MobileHostListView(store: store) { host in
            selectedHost = host
            hosts = false
          }
        }
      )
      .mobileVaultUnlock(store: store, presented: $unlocking) { success in
        let hostID = unlockHostID
        unlockHostID = nil
        guard success, let hostID else { return }
        guard let host = store.hosts.first(where: { $0.id == hostID }) else {
          store.error = L10n.tr("该主机已不存在，请重新选择。")
          return
        }
        requestConnection(host)
      }
      .sheet(isPresented: $settings) { MobileSettingsView(store: store) }
      .sheet(item: $editor) { host in MobileHostEditor(store: store, host: host) }
      .sheet(isPresented: $cloudSetup) {
        NavigationStack {
          MobileCloudView(store: store, cloud: store.cloud)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("关闭")) { cloudSetup = false } }
            }
        }
      }
      .confirmationDialog(
        L10n.tr("结束当前会话并切换主机？"),
        isPresented: Binding(
          get: { pendingHost != nil }, set: { if !$0 { pendingHost = nil } }),
        titleVisibility: .visible
      ) {
        if let host = pendingHost {
          Button(L10n.tr("结束并切换"), role: .destructive) {
            pendingHost = nil
            restartSession(host)
          }
        }
        Button(L10n.tr("取消"), role: .cancel) { pendingHost = nil }
      }
      .onReceive(NotificationCenter.default.publisher(for: SSHVault.changed)) { note in
        if let vault = note.object as? SSHVault, vault === store.vault, !vault.unlocked {
          closeSession()
          editor = nil
        }
      }
      .onChange(of: store.hosts) { _, values in
        if let host = connecting,
          !values.contains(where: {
            $0.id == host.id && $0.credentialAccount == host.credentialAccount
          }) {
          closeSession()
        }
      }
      .onChange(of: phase) { _, value in
        if value == .background {
          unlockHostID = nil
          unlocking = false
        }
        store.cloud.setForeground(value != .background)
      }
      .task(id: phase) {
        guard phase == .active else { return }
        while !Task.isCancelled {
          if showingTerminal && connectionStatus == .connected { store.vault.activity() }
          await store.cloud.synchronize(automatic: true)
          do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
      }
      .alert(
        L10n.tr("操作失败"),
        isPresented: Binding(
          get: {
            store.error != nil && !hosts && !settings && !cloudSetup && !unlocking && editor == nil
          },
          set: { if !$0 { store.error = nil } })
      ) {
        Button(L10n.tr("好")) { store.error = nil }
      } message: {
        Text(store.error ?? "")
      }
    }
    private func hostButton(_ host: MobileHost) -> some View {
      Button {
        requestConnection(host)
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text(host.title).foregroundStyle(.primary)
          Text(verbatim: "\(host.username)@\(host.hostname):\(host.port)").font(.caption)
            .foregroundStyle(.secondary)
          if let issue = host.connectionIssue {
            Text(issue).font(.caption2).foregroundStyle(.orange)
          }
        }
      }
    }
    private func requestConnection(_ host: MobileHost) {
      guard !store.vault.exists || store.vault.unlocked else {
        unlockHostID = host.id
        unlocking = true
        return
      }
      if let issue = host.connectionIssue {
        store.error = issue
        return
      }
      if let current = connecting {
        if current.id == host.id && current.credentialAccount == host.credentialAccount {
          showingTerminal = true
        } else {
          pendingHost = host
        }
      } else {
        restartSession(host)
      }
    }
    private func restartSession(_ host: MobileHost, automatic: Bool = true) {
      automaticConnection = automatic
      connectionID = UUID()
      connectionStatus = .preparing
      connecting = host
      showingTerminal = true
    }
    private func closeSession() {
      connecting = nil
      pendingHost = nil
      showingTerminal = false
      connectionStatus = .preparing
    }
  }

  private struct MobileHostListView: View {
    @ObservedObject var store: MobileHostStore
    let onConnect: (MobileHost) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var unlocking = false
    @State private var query = ""
    @State private var editor: MobileHost?
    @State private var settings = false
    var filtered: [MobileHost] {
      store.hosts.filter {
        query.isEmpty
          || "\($0.title) \($0.hostname) \($0.username) \($0.group)"
            .localizedCaseInsensitiveContains(query)
      }
      .sorted {
        $0.favorite != $1.favorite
          ? $0.favorite : $0.title.localizedStandardCompare($1.title) == .orderedAscending
      }
    }
    var body: some View {
      NavigationStack {
        List {
          if store.vault.exists && !store.vault.unlocked {
            Section {
              Label(L10n.tr("SSH 库已锁定"), systemImage: "lock.fill")
              Button(L10n.tr("解锁 SSH 配置库"), systemImage: "lock.fill") { unlocking = true }
            }
          } else if store.hosts.isEmpty {
            ContentUnavailableView(
              L10n.tr("添加 SSH 主机"), systemImage: "terminal",
              description: Text(L10n.tr("连接你的服务器。可在设置中启用 SSH 保险库同步，终端设置保留在本机。")))
          }
          ForEach(Array(Set(filtered.map(\.group))).sorted(), id: \.self) { group in
            Section(group.isEmpty ? L10n.tr("主机") : group) {
              ForEach(filtered.filter { $0.group == group }) { host in
                Button {
                  if let issue = host.connectionIssue {
                    store.error = issue
                  } else {
                    onConnect(host)
                  }
                } label: {
                  HStack {
                    Image(systemName: host.favorite ? "star.fill" : "server.rack")
                    VStack(alignment: .leading) {
                      Text(host.title).foregroundStyle(.primary)
                      Text(verbatim: "\(host.username)@\(host.hostname):\(host.port)")
                        .font(.caption).foregroundStyle(.secondary)
                      if let issue = host.connectionIssue {
                        Text(issue).font(.caption2).foregroundStyle(.orange)
                      }
                      Text(
                        host.authentication == "password"
                          ? L10n.tr("密码认证") : L10n.tr("本机私钥 · \(host.authentication.uppercased())")
                      )
                      .font(.caption2).foregroundStyle(.secondary)
                    }
                  }
                }
                .swipeActions {
                  Button(L10n.tr("删除"), role: .destructive) {
                    do { try store.delete(host) } catch { store.error = error.localizedDescription }
                  }
                  Button(L10n.tr("编辑")) { editor = host }.tint(.blue)
                }
                .contextMenu { Button(L10n.tr("编辑主机")) { editor = host } }
              }
            }
          }
          Section {
            Text(L10n.tr("向左滑动主机可编辑或删除。当前版本支持直连，暂不支持跳板机。")).font(.footnote).foregroundStyle(.secondary)
          }
        }
        .navigationTitle(L10n.tr("SSH 主机"))
        .searchable(text: $query, prompt: L10n.tr("搜索主机或分组"))
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button(L10n.tr("返回终端"), systemImage: "chevron.left") { dismiss() }
          }
          ToolbarItem(placement: .topBarTrailing) {
            Button(L10n.tr("添加主机"), systemImage: "plus") { editor = MobileHost() }.disabled(
              store.vault.exists && !store.vault.unlocked)
          }
        }
      }
      .sheet(item: $editor) { host in MobileHostEditor(store: store, host: host) }
      .mobileVaultUnlock(store: store, presented: $unlocking)
      .sheet(isPresented: $settings) { MobileSettingsView(store: store) }
      .onChange(of: phase) { _, value in
        if value == .background {
          editor = nil
        }
        store.cloud.setForeground(value != .background)
      }
      .onReceive(NotificationCenter.default.publisher(for: SSHVault.changed)) { note in
        if let vault = note.object as? SSHVault, vault === store.vault, !vault.unlocked {
          editor = nil
        }
      }
      .alert(
        L10n.tr("操作失败"),
        isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })
      ) {
        Button(L10n.tr("好")) { store.error = nil }
      } message: {
        Text(store.error ?? "")
      }
    }
  }

  private struct MobileHostEditor: View {
    @ObservedObject var store: MobileHostStore
    @State var host: MobileHost
    @Environment(\.dismiss) private var dismiss
    @State private var tags = ""
    @State private var passphrase = ""
    @State private var port = ""
    @State private var password = ""
    @State private var passwordIsExplicit = false
    @State private var remember = false
    @State private var key: String?
    @State private var keyName = ""
    @State private var importedKey = false
    @State private var importing = false
    @State private var error: String?
    @State private var loaded = false
    var body: some View {
      NavigationStack {
        Form {
          Section(L10n.tr("连接")) {
            TextField(L10n.tr("显示名称（可选）"), text: $host.name)
            TextField(
              L10n.tr("连接别名（留空自动生成）"),
              text: Binding(get: { host.alias ?? "" }, set: { host.alias = $0.isEmpty ? nil : $0 })
            ).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField(L10n.tr("服务器地址"), text: $host.hostname).textInputAutocapitalization(.never)
              .autocorrectionDisabled()
            TextField(L10n.tr("用户名"), text: $host.username).textInputAutocapitalization(.never)
              .autocorrectionDisabled()
            TextField(L10n.tr("端口"), text: $port).keyboardType(.numberPad)
          }
          Section(L10n.tr("认证")) {
            Picker(L10n.tr("方式"), selection: $host.authentication) {
              Text(L10n.tr("密码")).tag("password")
              Text(L10n.tr("Ed25519 私钥")).tag("ed25519")
              Text(L10n.tr("RSA 私钥")).tag("rsa")
              if ["automatic", "agent", "privateKey"].contains(host.authentication) {
                Text(L10n.tr("来自 Mac：") + host.authentication).tag(host.authentication)
              }
            }
            if host.authentication == "password" {
              Toggle(L10n.tr("在本机安全保存密码"), isOn: $remember)
              if remember {
                SecureField(L10n.tr("密码"), text: Binding(
                  get: { password }, set: { password = $0; passwordIsExplicit = true }
                )).textContentType(.password)
              }
            } else if ["ed25519", "rsa"].contains(host.authentication) {
              Button(L10n.tr("导入 OpenSSH 私钥")) { importing = true }
              Text(keyName.isEmpty ? L10n.tr("未绑定私钥，连接前需导入。") : keyName).font(.footnote)
              Text(L10n.tr("支持 OpenSSH 格式；私钥仅保存在本机 Keychain。加密私钥的口令在连接时输入。")).font(.footnote)
                .foregroundStyle(.secondary)
            }
          }
          if store.vault.exists {
            Section(L10n.tr("凭据共享")) {
              Toggle(
                L10n.tr("允许此连接同步凭据"),
                isOn: Binding(
                  get: { host.syncCredentials == true }, set: { host.syncCredentials = $0 }))
              if ["ed25519", "rsa", "privateKey"].contains(host.authentication) {
                SecureField(L10n.tr("保存私钥口令（可选）"), text: $passphrase)
              }
              Text(L10n.tr("默认关闭。仅同步明确保存的登录密码或私钥口令，私钥始终保留本机；关闭共享不会擦除历史备份。")).font(.footnote)
            }
          }
          if !(host.proxyJump ?? "").isEmpty {
            Section(L10n.tr("来自 Mac 的跳板机")) {
              Text(host.proxyJump ?? "")
              Text(L10n.tr("此设置将保留，当前 iOS 暂不支持连接。")).font(.footnote)
            }
          }
          Section(L10n.tr("组织")) {
            TextField(L10n.tr("分组（可选）"), text: $host.group)
            TextField(L10n.tr("标签（逗号分隔）"), text: $tags)
            Toggle(L10n.tr("收藏"), isOn: $host.favorite)
          }
          if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(L10n.tr("主机资料"))
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("取消")) { dismiss() } }
          ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("保存")) { save() } }
        }
        .onAppear {
          guard !loaded else { return }
          loaded = true
          store.vault.syncEditing = true
          port = String(host.port)
          tags = (host.tags ?? []).joined(separator: ", ")
          do {
            password = try store.password(for: host) ?? ""
            passphrase = try store.passphrase(for: host) ?? ""
            remember = !password.isEmpty
            key = try MobileSecrets.read(host.credentialAccount + ".key")
            if key != nil { keyName = L10n.tr("已绑定本机私钥") }
          } catch { self.error = error.localizedDescription }
        }
        .onDisappear {
          password = ""
          passwordIsExplicit = false
          passphrase = ""
          key = nil
          store.vault.syncEditing = false
          store.cloud.schedule()
        }
        .onChange(of: port) { _, value in
          if let number = Int(value), host.port != number { host.port = number }
        }
        .onChange(of: host.credentialAccount) { _, _ in
          guard loaded else { return }
          password = ""
          passwordIsExplicit = false
          passphrase = ""
          remember = false
          key = nil
          keyName = ""
          importedKey = false
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
          do {
            let url = try result.get()
            let imported = try MobileSSHAuthentication.importedFile(
              url, authentication: host.authentication)
            key = imported.text
            keyName = url.lastPathComponent
            importedKey = true
            error = nil
          } catch CocoaError.userCancelled {} catch { self.error = error.localizedDescription }
        }
      }
    }
    private func save() {
      do {
        guard let number = Int(port) else { throw MobileError.message(L10n.tr("端口必须为数字。")) }
        host.port = number
        host.tags = SSHCatalogValidation.tags(tags)
        host.hostname = host.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        host.username = host.username.trimmingCharacters(in: .whitespacesAndNewlines)
        try host.validate()
        try store.saveConnection(
          host, password: remember ? password : nil, key: key, importedKey: importedKey,
          passphrase: store.vault.exists ? passphrase : nil, passwordIsExplicit: passwordIsExplicit)
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }

  private struct MobileConnectView: View {
    let host: MobileHost
    let visible: Bool
    let automatic: Bool
    let onHome: () -> Void
    let onClose: () -> Void
    let onReconnect: () -> Void
    let onEditCredentials: () -> Void
    let onStatus: (MobileConnectionState) -> Void
    @ObservedObject var store: MobileHostStore
    @EnvironmentObject private var app: Ghostty.App
    @Environment(\.scenePhase) private var phase
    @StateObject private var session: MobileSSHSession
    @State private var password = ""
    @State private var passphrase = ""
    @State private var started = false
    @State private var prepared = false
    @State private var finding = false
    @State private var query = ""
    @State private var copiedTranscript: String?
    @FocusState private var searchFocused: Bool
    @State private var encryptedKey = false
    init(
      host: MobileHost, store: MobileHostStore, visible: Bool, automatic: Bool,
      onHome: @escaping () -> Void, onClose: @escaping () -> Void,
      onReconnect: @escaping () -> Void, onEditCredentials: @escaping () -> Void,
      onStatus: @escaping (MobileConnectionState) -> Void
    ) {
      self.host = host
      self.store = store
      self.visible = visible
      self.automatic = automatic
      self.onHome = onHome
      self.onClose = onClose
      self.onReconnect = onReconnect
      self.onEditCredentials = onEditCredentials
      self.onStatus = onStatus
      _session = StateObject(wrappedValue: MobileSSHSession(host: host))
    }
    var body: some View {
      NavigationStack {
        VStack(spacing: 0) {
          if started {
            if finding {
              HStack {
                TextField(L10n.tr("查找终端文本"), text: Binding(get: { query }, set: {
                  if $0.utf8.count <= 1024 { query = $0; session.search($0) }
                })).textInputAutocapitalization(.never).autocorrectionDisabled().focused($searchFocused)
                Text(session.searchMatches).font(.caption).monospacedDigit()
                Button { session.navigateSearch(previous: true) } label: { Image(systemName: "chevron.up") }
                  .accessibilityLabel(L10n.tr("上一个匹配"))
                Button { session.navigateSearch(previous: false) } label: { Image(systemName: "chevron.down") }
                  .accessibilityLabel(L10n.tr("下一个匹配"))
                Button { finding = false; query = ""; searchFocused = false; session.search(""); session.focusKeyboard() } label: { Image(systemName: "xmark") }
                  .accessibilityLabel(L10n.tr("关闭查找"))
              }.padding(10)
            }
            if let pointer = app.app {
              MobileTerminalView(
                app: pointer, session: session, password: password, passphrase: passphrase)
            } else {
              Text(L10n.tr("终端核心尚未准备好，请关闭后重试。"))
            }
            if session.state == .disconnected || session.state == .ended || session.error != nil {
              HStack {
                Button(L10n.tr("重新连接")) { onReconnect() }
                Button(L10n.tr("修改本次认证信息")) { onEditCredentials() }
              }.padding(6)
            }
            Text(session.status).font(.caption).frame(maxWidth: .infinity).padding(6).background(
              .bar)
          } else {
            Form {
              Section(host.title) {
                Text(verbatim: "\(host.username)@\(host.hostname):\(host.port)")
                if host.authentication == "password" {
                  SecureField(L10n.tr("登录密码"), text: $password).textContentType(.password)
                    .onSubmit { if session.error == nil { started = true } }
                } else if encryptedKey {
                  SecureField(L10n.tr("私钥口令"), text: $passphrase)
                    .onSubmit { if session.error == nil { started = true } }
                } else {
                  Text(L10n.tr("使用本机私钥连接，无需私钥口令。"))
                }
                Button(L10n.tr("连接")) { started = true }.disabled(session.error != nil)
              }
              Section { Text(L10n.tr("首次连接需核对服务器指纹；离开应用进入后台会断开连接。")).font(.footnote) }
            }
          }
          if let error = session.error {
            Text(error).font(.footnote).foregroundStyle(.red).padding()
          }
        }
        .navigationTitle(host.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button(L10n.tr("会话首页"), systemImage: "chevron.left") {
              session.hideKeyboard()
              if started && session.state != .connected { session.disconnect() }
              password = ""
              passphrase = ""
              onHome()
            }
          }
          if session.state == .connected {
            ToolbarItemGroup(placement: .topBarTrailing) {
              Button { session.changeFontSize(by: -1) } label: { Text(verbatim: "A−") }
                .accessibilityLabel(L10n.tr("Decrease Font Size"))
                .disabled(!MobileTerminalSettings.fontSizeRange.contains(session.fontSize - 1))
              Button { session.changeFontSize(by: 1) } label: { Text(verbatim: "A+") }
                .accessibilityLabel(L10n.tr("Increase Font Size"))
                .disabled(!MobileTerminalSettings.fontSizeRange.contains(session.fontSize + 1))
            }
          }
          ToolbarItem(placement: .topBarTrailing) {
            Menu(L10n.tr("会话操作"), systemImage: "ellipsis") {
              if session.state == .connected {
                Button(L10n.tr("查找终端文本"), systemImage: "magnifyingglass") { finding = true; session.hideKeyboard(); searchFocused = true }
                Button(L10n.tr("选择与复制终端文本"), systemImage: "doc.on.doc") { copiedTranscript = session.textSnapshot() }
              }
              Button(L10n.tr("重新连接")) { onReconnect() }
              Button(L10n.tr("修改本次认证信息")) { onEditCredentials() }
              Button(L10n.tr("结束会话"), role: .destructive) {
                session.disconnect()
                onClose()
              }
            }
          }
        }
        .sheet(isPresented: Binding(get: { copiedTranscript != nil }, set: { if !$0 { copiedTranscript = nil } })) {
          NavigationStack {
            ScrollView { Text(copiedTranscript ?? "").font(.system(.footnote, design: .monospaced)).textSelection(.enabled).padding() }
              .navigationTitle(L10n.tr("终端文本"))
              .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("关闭")) { copiedTranscript = nil } }
                ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("复制全部")) { UIPasteboard.general.string = copiedTranscript; copiedTranscript = nil } }
              }
          }
        }
        .onChange(of: visible) { _, value in
          if value {
            if !started { prepareConnection() }
            if finding { searchFocused = true } else { session.focusKeyboard() }
          } else {
            session.hideKeyboard()
          }
        }
        .onChange(of: session.state) { _, status in
          onStatus(status)
          if status == .connected {
            password = ""
            passphrase = ""
          }
        }
        .onAppear {
          if !prepared {
            prepared = true
            prepareConnection()
          }
        }
        .onDisappear {
          session.disconnect()
          password = ""
          passphrase = ""
        }
        .onChange(of: phase) { _, value in
          if value == .background {
            copiedTranscript = nil; finding = false; query = ""; session.search("")
            session.disconnect()
            password = ""
            passphrase = ""
          }
        }
        .alert(
          L10n.tr("确认服务器身份"),
          isPresented: Binding(
            get: { session.trust != nil }, set: { if !$0 { session.resolveTrust(false) } })
        ) {
          Button(L10n.tr("取消"), role: .cancel) { session.resolveTrust(false) }
          Button(L10n.tr("信任并连接")) { session.resolveTrust(true) }
        } message: {
          Text(L10n.tr("\(host.endpoint)\n\(session.trust?.fingerprint ?? "")\n请通过可信渠道核对指纹。"))
        }
      }
    }
    private func prepareConnection() {
      do {
        try host.validate()
        if let issue = host.connectionIssue { throw MobileError.message(issue) }
        let plan: MobileConnectionPlan
        if host.authentication == "password" {
          plan = try .resolve(
            authentication: host.authentication, password: store.password(for: host))
        } else {
          guard let key = try MobileSecrets.read(host.credentialAccount + ".key") else {
            throw MobileError.message(L10n.tr("请先编辑主机并导入本机私钥。"))
          }
          encryptedKey = try MobilePrivateKey.inspect(
            Data(key.utf8), authentication: host.authentication
          ).encrypted
          plan = try .resolve(
            authentication: host.authentication, privateKeyEncrypted: encryptedKey,
            passphrase: encryptedKey ? store.passphrase(for: host) : nil)
        }
        password = plan.password
        passphrase = plan.passphrase
        session.error = nil
        if automatic && plan.prompt == nil { started = true }
      } catch { session.error = error.localizedDescription }
    }
  }

  private struct MobileTerminalView: UIViewRepresentable {
    let app: ghostty_app_t
    let session: MobileSSHSession
    let password: String
    let passphrase: String
    func makeUIView(context: Context) -> Ghostty.SurfaceView {
      let view = Ghostty.SurfaceView(app, externalIO: true)
      DispatchQueue.main.async {
        session.attach(view, password: password, passphrase: passphrase)
        _ = view.becomeFirstResponder()
      }
      return view
    }
    func updateUIView(_ view: Ghostty.SurfaceView, context: Context) {}
    static func dismantleUIView(_ view: Ghostty.SurfaceView, coordinator: ()) {
      view.externalWrite = nil
      view.externalResize = nil
    }
  }

  struct MobileTerminalPreview: UIViewRepresentable {
    let app: ghostty_app_t
    let settings: MobileTerminalSettings

    final class PreviewSurface: Ghostty.SurfaceView {
      override var canBecomeFirstResponder: Bool { false }
      private var applied: MobileTerminalSettings?

      func apply(_ settings: MobileTerminalSettings) {
        guard applied != settings, let surface,
          let config = try? settings.previewConfig(), let pointer = config.config
        else { return }
        withExtendedLifetime(config) { ghostty_surface_update_config(surface, pointer) }
        if applied == nil {
          let sample = "Aa 中文 0123456789\r\n0O 1lI ─┬─\r\n\u{001B}[32m✓ SSH\u{001B}[0m"
          sample.withCString {
            ghostty_surface_feed(surface, UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self), sample.utf8.count)
          }
        }
        applied = settings
      }
    }

    func makeUIView(context: Context) -> PreviewSurface {
      let view = PreviewSurface(app, externalIO: true)
      view.isUserInteractionEnabled = false
      return view
    }

    func updateUIView(_ view: PreviewSurface, context: Context) {
      view.apply(settings)
    }
  }

  private struct MobileSettingsView: View {
    @ObservedObject var store: MobileHostStore
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: Ghostty.App
    @ObservedObject private var languagePreferences = AppLanguagePreferences.shared
    @State private var settings = MobileTerminalSettings.load()
    @State private var message: String?
    var body: some View {
      NavigationStack {
        Form {
          Section {
            NavigationLink {
              AppLanguageSettingsView()
            } label: {
              VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Language"))
                Text(L10n.tr("Selected: \(languagePreferences.selection.displayName)"))
                  .font(.callout).foregroundStyle(.secondary)
                if languagePreferences.requiresRestart {
                  Label(L10n.tr("Pending Reopen"), systemImage: "arrow.clockwise.circle")
                    .font(.caption).foregroundStyle(.orange)
                }
              }
            }
          } footer: {
            Text(L10n.tr("Language is saved automatically, separately from terminal appearance."))
          }
          Section(L10n.tr("跨设备")) {
            NavigationLink(L10n.tr("SSH 保险库同步")) {
              MobileCloudView(store: store, cloud: store.cloud)
            }
            NavigationLink(L10n.tr("备份与恢复")) { MobileBackupView(store: store) }
          }
          Section(L10n.tr("本机终端外观")) {
            Stepper(
              L10n.tr("字号：\(Int(settings.fontSize))"), value: $settings.fontSize,
              in: MobileTerminalSettings.fontSizeRange)
            Picker(L10n.tr("配色"), selection: $settings.palette) {
              Text(L10n.tr("深色")).tag("dark")
              Text(L10n.tr("浅色")).tag("light")
              Text(L10n.tr("午夜蓝")).tag("navy")
            }
            Picker(L10n.tr("光标"), selection: $settings.cursor) {
              Text(L10n.tr("方块")).tag("block")
              Text(L10n.tr("竖线")).tag("bar")
              Text(L10n.tr("下划线")).tag("underline")
            }
            Toggle(L10n.tr("光标闪烁"), isOn: $settings.blink)
            Text(L10n.tr("只保存在当前设备。保存后用于新的 SSH 终端会话。")).font(.footnote).foregroundStyle(.secondary)
            if let pointer = app.app {
              MobileTerminalPreview(app: pointer, settings: settings)
                .frame(height: max(88, settings.fontSize * 5))
                .accessibilityLabel(L10n.tr("预览 Aa 中文 0123456789"))
            }
            Button(L10n.tr("恢复默认值")) { settings = .init() }
          }
          Section(L10n.tr("SSH 安全")) {
            Text(L10n.tr("私钥保存在本机 Keychain；启用加密库后密码保存在库中。进入后台断开连接并锁库，服务器主机密钥变化时阻止连接。")).font(.footnote)
            NavigationLink(L10n.tr("服务器信任记录")) { MobileTrustView() }
          }
          Section(L10n.tr("关于")) {
            LabeledContent(L10n.tr("应用"), value: "Ion")
            LabeledContent(L10n.tr("Version"), value: MobileAppInformation.version())
            Text(L10n.tr("提供远程 SSH 终端、主机管理与 SSH 保险库同步；终端外观和服务器信任记录保留在本机。")).font(.footnote)
            NavigationLink(L10n.tr("Privacy Policy")) { MobilePrivacyView() }
            Link(L10n.tr("Contact Support"), destination: MobileAppInformation.supportURL)
            NavigationLink(L10n.tr("开源许可")) {
              ScrollView {
                Text(
                  ["MobileSSH-Licenses"].compactMap { name in
                    Bundle.main.url(forResource: name, withExtension: "txt").flatMap {
                      try? String(contentsOf: $0, encoding: .utf8)
                    }
                  }.joined(separator: "\n\n")
                )
                .font(.caption.monospaced()).textSelection(.enabled).padding()
              }.navigationTitle(L10n.tr("开源许可"))
            }
          }
          if let message { Section { Text(message) } }
        }
        .onAppear { languagePreferences.reload() }
        .navigationTitle(L10n.tr("设置"))
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("取消")) { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button(L10n.tr("Save Terminal Appearance")) {
              do {
                try settings.save()
                guard app.reloadConfig() else { throw MobileError.message(L10n.tr("设置已保存，但重载失败。请重新启动应用。")) }
                dismiss()
              } catch { message = error.localizedDescription }
            }
          }
        }
      }
    }
  }

  private struct MobileTrustView: View {
    @State private var accounts: [String] = []
    @State private var error: String?
    @State private var removing: String?
    var body: some View {
      List {
        if accounts.isEmpty { Text(L10n.tr("暂无已信任服务器")) }
        ForEach(accounts, id: \.self) { account in
          Text(String(account.dropFirst("known-host.".count)))
            .swipeActions { Button(L10n.tr("移除信任"), role: .destructive) { removing = account } }
        }
        if let error { Text(error).foregroundStyle(.red) }
      }
      .navigationTitle(L10n.tr("服务器信任"))
      .onAppear { load() }
      .confirmationDialog(
        L10n.tr("移除信任后，下次连接需要重新核对服务器指纹。"),
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
      ) {
        Button(L10n.tr("移除信任"), role: .destructive) {
          do {
            if let removing { try MobileSecrets.remove(removing) }
            removing = nil
            load()
          } catch { self.error = error.localizedDescription }
        }
      }
    }
    private func load() {
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: MobileSecrets.service, kSecReturnAttributes as String: true,
        kSecMatchLimit as String: kSecMatchLimitAll, kSecAttrSynchronizable as String: false,
      ]
      query[kSecReturnData as String] = false
      var result: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound {
        accounts = []
        return
      }
      guard status == errSecSuccess else {
        error = L10n.tr("读取失败（\(status)）。")
        return
      }
      accounts = ((result as? [[String: Any]]) ?? []).compactMap {
        $0[kSecAttrAccount as String] as? String
      }
      .filter { $0.hasPrefix("known-host.") }.sorted()
    }
  }
#endif

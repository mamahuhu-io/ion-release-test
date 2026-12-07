#if os(iOS)
  import SwiftUI

  struct MobileCloudView: View {
    @ObservedObject var store: MobileHostStore
    @ObservedObject var cloud: MobileCloudSync
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingWebDAV = false
    @State private var address = ""
    @State private var directory = "/"
    @State private var username = ""
    @State private var servicePassword = ""
    @State private var unlocking = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var recovery = false
    @State private var savedRecovery = false
    @State private var showingPasswordChange = false
    @State private var newPassword = ""
    @State private var newPasswordConfirmation = ""
    var body: some View {
      Form {
        Section(L10n.tr("SSH 保险库同步")) {
          Text(L10n.tr("同步主机、分组、标签及收藏。私钥、信任记录和终端设置保留在当前设备。"))
            .font(.footnote)
          Text(cloud.status).font(.footnote).textSelection(.enabled)
          if let date = cloud.lastSuccess { LabeledContent(L10n.tr("最近成功"), value: date.formatted()) }
          LabeledContent(L10n.tr("当前目标"), value: cloud.provider.label)
          if cloud.provider == .icloud {
            Text(
              L10n.tr("环境：")
                + L10n.string((Bundle.main.object(forInfoDictionaryKey: "IonCloudKitEnvironment") as? String)
                  ?? L10n.tr("未配置"))
            )
            .font(.caption).foregroundStyle(.secondary)
          }
          if !store.vault.exists || store.vault.unlocked {
            Button(L10n.tr("检查连接")) { Task { await cloud.checkAvailability() } }
          }
          if cloud.busy { ProgressView(L10n.tr("正在处理…")) }
        }
        if let key = cloud.recoveryKey {
          Section(L10n.tr("保存恢复密钥")) {
            Text(L10n.tr("库密码和恢复密钥都遗失后，无法恢复云端加密资料。请将此密钥保存到安全位置。"))
            Text(key).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            Toggle(L10n.tr("我已安全保存恢复密钥"), isOn: $savedRecovery)
            Button(L10n.tr("确认并开启同步")) {
              cloud.acknowledgeRecovery()
              savedRecovery = false
              Task { await cloud.enable() }
            }.disabled(!savedRecovery)
          }
        } else if store.vault.exists && !store.vault.unlocked {
          Section(L10n.tr("本机 SSH 配置库已锁定")) {
            Button(L10n.tr("解锁 SSH 配置库"), systemImage: "lock.fill") { unlocking = true }
            Text(L10n.tr("解锁后继续管理同步设置。日常连接可直接在首页或主机列表解锁。"))
              .font(.footnote)
          }
        } else {
          if cloud.preview == nil && !cloud.enabled { targetSettings }
          if let preview = cloud.preview {
            Section(L10n.tr("确认加入已有库")) {
              LabeledContent(L10n.tr("合并后主机"), value: String(preview.payload.hosts.count))
              LabeledContent(L10n.tr("分组"), value: String(preview.payload.catalog.groups.count))
              LabeledContent(
                L10n.tr("需绑定本机私钥"),
                value: String(preview.payload.hosts.filter { $0.requiresKeyBinding == true }.count))
              Text(L10n.tr("保留已有本机连接并合并云端连接。已有加密库会保留加密备份；不会上传私钥。"))
                .font(.footnote)
              Button(L10n.tr("确认合并并开启同步")) { Task { await cloud.confirmJoin() } }
              Button(L10n.tr("取消预览"), role: .cancel) { cloud.cancelPreview() }
            }
          } else if !cloud.enabled {
            Section(L10n.tr("加入目标上的已有保险库")) {
              Toggle(L10n.tr("使用恢复密钥"), isOn: $recovery)
              SecureField(recovery ? L10n.tr("恢复密钥") : L10n.tr("已有保险库的密码"), text: $password)
              Button(L10n.tr("读取并预览合并")) {
                let secret = password
                password = ""
                Task { await cloud.previewJoin(secret: secret, recovery: recovery) }
              }
              Text(cloud.provider == .icloud
                ? L10n.tr("需使用同一 Apple Account 和同一云端环境。密码为 Ion SSH 库密码。")
                : L10n.tr("请输入 Ion SSH 保险库密码或恢复密钥。WebDAV 服务密码只用于连接服务器。"))
                .font(.footnote)
            }
            if !store.vault.exists {
              Section(L10n.tr("云端没有库时创建")) {
                if !recovery {
                  SecureField(L10n.tr("再次输入库密码"), text: $confirmation)
                  Button(L10n.tr("创建加密库")) {
                    let secret = password
                    clearSecrets()
                    Task { await cloud.create(password: secret) }
                  }.disabled(password.count < 12 || password != confirmation)
                }
                Text(L10n.tr("先确认云端不存在库，再迁移本机连接。库密码至少 12 个字符。"))
                  .font(.footnote)
              }
            } else {
              Section {
                if cloud.recoveryUnconfirmed {
                  Text(L10n.tr("上次创建尚未确认恢复密钥。请重新生成并保存，再开启同步。"))
                  Button(L10n.tr("重新生成恢复密钥")) { Task { await cloud.renewRecovery() } }
                } else {
                  Button(L10n.tr("启用当前库的同步")) { Task { await cloud.enable() } }
                }
              }
            }
          }
          if cloud.enabled {
            Section(L10n.tr("同步操作")) {
              Button(L10n.tr("立即同步")) { Task { await cloud.synchronize() } }
                .accessibilityIdentifier("vault.sync.now")
              Button(L10n.tr("关闭同步")) { cloud.disable() }
              Text(L10n.tr("关闭同步会保留本机和云端的数据。")).font(.footnote)
            }
          }
          if !cloud.conflicts.isEmpty || cloud.passwordConflict {
            Section(L10n.tr("并发修改需要确认")) {
              ForEach(cloud.conflicts) { conflict in
                VStack(alignment: .leading, spacing: 8) {
                  Text(conflict.title)
                  Text(L10n.tr("本机：") + conflict.localSummary).font(.caption)
                  Text(L10n.tr("云端：") + conflict.remoteSummary).font(.caption)
                  choice(conflict.id)
                }
              }
              if cloud.passwordConflict {
                Text(L10n.tr("两端均修改了库密码，请选择保留哪端的密码。"))
                choice("$password")
              }
              Button(L10n.tr("按选择重新同步")) { Task { await cloud.synchronize() } }
                .accessibilityIdentifier("vault.sync.resolve")
            }
          }
          if store.vault.exists {
            Section(L10n.tr("本机加密库")) {
              DisclosureGroup(L10n.tr("Change vault password"), isExpanded: $showingPasswordChange) {
                SecureField(L10n.tr("New password · at least 12 characters"), text: $newPassword)
                  .textContentType(.newPassword)
                  .accessibilityIdentifier("vault.password.new")
                SecureField(L10n.tr("Confirm new password"), text: $newPasswordConfirmation)
                  .textContentType(.newPassword)
                  .accessibilityIdentifier("vault.password.confirm")
                Button(L10n.tr("Change Password")) {
                  let secret = newPassword
                  clearNewPassword()
                  showingPasswordChange = false
                  Task { await cloud.changePassword(secret) }
                }.disabled(newPassword.count < 12 || newPassword != newPasswordConfirmation)
                  .accessibilityIdentifier("vault.password.apply")
                Text(L10n.tr("Older backups keep their original password. This does not revoke already saved unlock keys."))
                  .font(.footnote)
              }.onChange(of: showingPasswordChange) { _, expanded in
                if !expanded { clearNewPassword() }
              }
              Button(store.vault.localUnlockEnabled ? L10n.tr("关闭系统认证解锁") : L10n.tr("启用 Face ID 或设备认证解锁")) {
                Task { await cloud.setLocalUnlock(!store.vault.localUnlockEnabled) }
              }
              Button(L10n.tr("立即锁定")) {
                clearSecrets()
                cloud.lock()
              }
              Text(L10n.tr("进入后台或闲置五分钟后锁定。解锁能力仅保存于本机。"))
                .font(.footnote)
            }
          }
        }
      }
      .navigationTitle(L10n.tr("SSH 保险库同步"))
      .mobileVaultUnlock(store: store, presented: $unlocking)
      .disabled(cloud.busy)
      .onChange(of: recovery) { _, _ in clearSecrets() }
      .onChange(of: scenePhase) { _, phase in
        if phase == .background { clearSecrets() }
      }
      .onChange(of: store.vault.unlocked) { _, unlocked in
        if !unlocked { clearSecrets() }
      }
      .onDisappear {
        clearSecrets()
        cloud.cancelPreview()
      }
    }
    private var targetSettings: some View {
      Section(L10n.tr("同步目标")) {
        if cloud.provider != .icloud {
          Button(L10n.tr("选择 iCloud")) { Task { await cloud.selectProvider(.icloud) } }
        }
        if cloud.provider == .icloud && cloud.savedWebDAV != nil {
          Button(L10n.tr("使用已保存的 WebDAV")) { Task { await cloud.selectProvider(.webdav) } }
        }
        if cloud.provider == .webdav, let target = cloud.savedWebDAV {
          LabeledContent(L10n.tr("服务器"), value: target.endpoint)
          LabeledContent(L10n.tr("目录"), value: target.directory)
          LabeledContent(L10n.tr("同步空间"), value: target.namespace)
        }
        DisclosureGroup(L10n.tr("设置 WebDAV"), isExpanded: $showingWebDAV) {
          TextField(L10n.tr("HTTPS 服务器地址"), text: $address)
            .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          TextField(L10n.tr("目录"), text: $directory)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
          TextField(L10n.tr("WebDAV 用户名"), text: $username)
            .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
          SecureField(L10n.tr("WebDAV 服务密码"), text: $servicePassword)
          Button(L10n.tr("验证并选择 WebDAV")) {
            let credential = servicePassword
            servicePassword = ""
            Task {
              await cloud.configureWebDAV(
                endpoint: address, directory: directory, username: username, password: credential)
            }
          }
          .disabled(address.isEmpty || directory.isEmpty || username.isEmpty || servicePassword.isEmpty)
        }
        .onChange(of: showingWebDAV) { _, expanded in
          if expanded {
            address = cloud.savedWebDAV?.endpoint ?? ""
            directory = cloud.savedWebDAV?.directory ?? "/"
            username = cloud.savedWebDAV?.username ?? ""
          } else { servicePassword = "" }
        }
        Text(L10n.tr("一次只能使用一个目标。切换目标不会删除旧云端保险库。"))
          .font(.footnote)
      }
    }

    private func clearSecrets() {
      password = ""
      confirmation = ""
      servicePassword = ""
      clearNewPassword()
    }
    private func clearNewPassword() {
      newPassword = ""
      newPasswordConfirmation = ""
    }
    private func choice(_ id: String) -> some View {
      Picker(
        L10n.tr("保留版本"),
        selection: Binding<String>(
          get: {
            cloud.choices[id].map { $0 ? "local" : "remote" } ?? "none"
          }, set: { cloud.choices[id] = $0 == "none" ? nil : $0 == "local" })
      ) {
        Text(L10n.tr("请选择")).tag("none")
        Text(L10n.tr("本机")).tag("local")
        Text(L10n.tr("云端")).tag("remote")
      }
      .accessibilityIdentifier("vault.sync.choice")
    }
  }
#endif

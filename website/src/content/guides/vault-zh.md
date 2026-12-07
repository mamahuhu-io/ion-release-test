---
title: "SSH 与本地保险库"
description: "保存主机、保护凭据，并保留恢复所需的材料。"
locale: "zh"
route: "docs/ssh-vault"
section: "docs"
order: 2
---

## 创建保险库

在 macOS 的 SSH 主机管理、Windows 的侧栏「保险库 / 管理连接」或 iPhone/iPad 的 SSH 保险库设置中创建保险库，设置至少 12 字符的保险库密码，按提示完成创建与迁移。将恢复密钥放在可靠的位置，再确认已保存。

**恢复密钥不是配置备份。** 请另行导出加密备份。如果密码与恢复密钥均丢失，Ion 无法代为解密。

## 分清三种密码

| 名称         | 用途                              |
| ------------ | --------------------------------- |
| 保险库密码   | 解锁配置库、恢复备份              |
| SSH 登录密码 | 登录某台远程服务器                |
| Mac 登录密码 | 仅在 macOS 系统窗口中验证本机身份 |

保存远程密码需要显式勾选 Save login password in vault。私钥口令与服务器登录密码是不同的秘密。外部 OpenSSH 条目只读，需要预览并导入为 Ion 托管条目后才能编辑对应托管设置。

## macOS 设备认证

解锁保险库后，在 Vault 中启用 Enable Local Authentication。由系统决定使用 Touch ID 或允许的 Mac 登录密码方式。Ion 不读取指纹数据或系统密码；本机解锁密钥保存在设备专属受保护 Keychain 条目中，不进入云同步或导出备份。

锁库不会断开已经建立的 SSH/SFTP 会话。持续传输不会一直延长解锁时间。

## 从 macOS 终端连接

启用 Ion shell 集成，在新开的本地终端输入：

```sh
ssh studio
```

其中 `studio` 替换为你的托管别名。受支持的单别名调用可请求解锁并继续连接；复杂参数、`command ssh`、显式 `/usr/bin/ssh` 和远程嵌套 SSH 不保证同样行为。取消或超时不会回退到旧明文配置。

## 备份与恢复

使用 Export Encrypted Backup… 导出备份。恢复时选择 Restore Encrypted Backup…，先 Validate Backup，再确认替换。旧备份仍使用导出时的密码；修改当前密码不会改变旧备份。

换机或恢复其他库后，需要重新启用本机认证，并可能需要重新绑定私钥文件路径。

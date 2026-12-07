---
title: "开发自定义插件"
description: "用公开协议替换高亮引擎或实现自己的保险库同步提供方。"
locale: "zh"
route: "docs/custom-extensions"
section: "docs"
order: 6
---

## 开始之前

此指南适用于 macOS 扩展开发者。你可以修改项目提供的实现，也可以独立实现相同协议。自定义的是两个现有扩展点，不是向 Ion 注入任意菜单、视图或代码。

程序必须是独立 Mach-O 可执行文件（可包含双架构），自行打包所需运行时。Ion 不会代为安装解释器。使用自己的稳定扩展标识，不要冒用保留的官方标识；自报名称或 ID 不能证明发布者身份。

## 两套协议的入口

| 扩展点     | 查询能力                 | 处理请求                    |
| ---------- | ------------------------ | --------------------------- |
| 文本高亮   | `--ion-highlighter-info` | `--ion-highlighter-request` |
| 保险库同步 | `--ion-sync-info`        | `--ion-sync-request`        |

每次请求启动独立进程。能力命令输出一个 JSON 对象后退出；请求命令从标准输入读取一个 JSON 文档直到 EOF，向标准输出返回一个 JSON 对象。标准输出不能混入日志、进度或额外对象。不要在诊断输出中写入文本、密码、密钥或同步载荷。

## 实现高亮引擎

请求包含协议版本、请求 ID、语言、基本文件名、文本快照与执行预算。响应返回相同 ID、状态、语言以及按顺序排列且不重叠的 UTF-8 字节范围。

使用 `keyword`、`string`、`number`、`comment`、`property`、`function`、`type`、`tag` 等角色，颜色由 Ion 决定。插件不返回 RGB、HTML 或执行指令。必须处理 Unicode 边界，不能将字符索引直接当作 UTF-8 字节偏移。

v1 限额包括 512 KiB 文本、4 MiB 请求、8 MiB 响应和 40,000 个着色范围；以能力协商和宿主限制中更严格的一项为准。错误或预算耗尽应返回对应状态，不能返回部分着色伪装成功。

仓库参考位置：

- `extensions/text-highlighter/`：当前维护的 SwiftHighlight 包装实现。
- `extensions/highlighter-protocol/`：协议样本与最小第三方 Swift 示例。
- `extensions/highlighter-protocol/README.md`：v1 字段、UTF-8 语义、协议样本与最小自定义实现。

## 实现保险库同步提供方

macOS、Windows 和 iOS 的保险库均内置 WebDAV。设置步骤见[同步指南](/zh/docs/sync)。以下步骤适用于自定义同步提供方。

能力文档声明 `ion-vault-sync`、协议版本 1、自有 provider ID，并支持 `probe`、`fetch`、`save`。当前配置形状为 `webdav-v1`，不是插件动态生成配置界面的机制；其他传输方式若需要不同配置，可能需要新协议版本。

只传输不透明的加密保险库。`probe` 检查服务的条件写入能力，`fetch` 返回密文与同一对象的版本，`save` 必须区分仅创建与按指定版本替换。服务端版本冲突应失败并交由 Ion 合并，不能无条件覆盖，也不能用客户端先比较哈希再写入来模拟原子更新。

原始密文上限 32 MiB，请求／响应 JSON 各最多 64 MiB，操作进程时间上限 120 秒。能力声明本身不能证明远端服务的并发保护正确。

仓库参考位置：

- `extensions/sync-protocol/README.md`：完整 v1 契约。
- `extensions/sync-protocol/vault-sync-v1.schema.json`：机器可读字段约束。
- `extensions/sync-protocol/fixtures/` 与 `examples/LocalFixture.swift`：协议样本与本地演示；该演示不是 WebDAV 客户端或生产同步服务。

## 验证与接入

1. 先用协议样本和自有边界测试验证版本、字段、UTF-8、范围、响应关联和错误行为。Schema 检查不能替代完整兼容测试。
2. 对同步扩展使用独立测试目录与测试保险库，验证首次创建、条件替换、并发冲突和取消；不要直接在已有正式保险库上测试。
3. 编译本地程序，在 Ion 中手动选择、核对来源、确认信任并测试能力。
4. 高亮需要显式启用；同步还需要单独配置、测试和选择目标，再启用或确认加入。
5. 分发时核验架构、签名、公证及许可证。可构建 Intel 产物不等于 Intel 运行验收已完成。

同步扩展还可使用协议规定的签名 app 包装格式，内部 helper 仍为独立 Mach-O；不能任意选择一个 macOS app 当作同步插件。高亮设置选择的是独立可执行文件。

[返回安装与使用指南](/zh/docs/extensions)

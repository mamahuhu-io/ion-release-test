package io.mamahuhu.ion.android

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Same Settings → vault sync → target configuration path as the Apple client. */
@Composable
internal fun SyncSettingsPage(model: AppModel, onDismiss: () -> Unit, onVault: (String) -> Unit) {
    var configuring by remember { mutableStateOf(false) }
    var joining by remember { mutableStateOf(false) }
    var recoveryJoin by remember { mutableStateOf(false) }
    var initializing by remember { mutableStateOf(false) }
    val target = model.sync.target()
    IonSubpage(
        tr("SSH 保险库同步"),
        onDismiss,
        actions = {
            if (model.canCancel) TextButton(onClick = model::cancelWork) { Text(tr("取消操作")) }
        },
    ) { insets ->
        LazyColumn(
            Modifier.fillMaxSize().padding(insets),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 28.dp),
        ) {
            item {
                SupportingText(tr("同步主机、分组、标签及收藏。私钥、信任记录和终端设置保留在当前设备。"))
                GroupedCard {
                    SettingsRow(tr("同步状态"), tr(model.syncStatus), Icons.Outlined.CloudSync)
                    GroupDivider()
                    SettingsRow(
                        tr("当前目标"),
                        target?.optString("endpoint") ?: tr("尚未配置"),
                        onClick = { configuring = true },
                        trailing = {
                            Text(
                                "WebDAV",
                                color = MaterialTheme.colorScheme.primary,
                                style = MaterialTheme.typography.bodyMedium,
                            )
                        },
                    )
                }
            }
            item { SectionTitle(tr("本机 SSH 保险库")) }
            item {
                GroupedCard {
                    if (!model.vaultExists)
                        SettingsRow(
                            tr("创建保险库"),
                            tr("使用库密码加密本机主机资料。"),
                            Icons.Outlined.Lock,
                            onClick = { onVault("create") },
                        )
                    else if (!model.unlocked)
                        SettingsRow(
                            tr("解锁保险库"),
                            icon = Icons.Outlined.LockOpen,
                            onClick = { onVault("unlock") },
                        )
                    else {
                        if (model.repository.recoveryUnconfirmed) {
                            SettingsRow(
                                tr("恢复密钥尚未确认"),
                                tr("请重新生成并保存恢复密钥后开启同步"),
                                onClick = { onVault("rotateRecovery") },
                            )
                            GroupDivider()
                        }
                        SettingsRow(
                            tr("更改密码"),
                            icon = Icons.Outlined.Password,
                            onClick = { onVault("change") },
                        )
                        GroupDivider()
                        SettingsRow(
                            tr("重新生成恢复密钥"),
                            icon = Icons.Outlined.Key,
                            onClick = { onVault("rotateRecovery") },
                        )
                        GroupDivider()
                        SettingsRow(
                            tr("锁定保险库"),
                            icon = Icons.Outlined.Lock,
                            onClick = { model.lock() },
                        )
                    }
                }
            }
            if (!model.vaultExists) item { SupportingText(tr("尚未创建 · 主机元数据保存在本机，凭据由 Keystore 加密")) }
            item { SectionTitle(tr("同步目标")) }
            item {
                GroupedCard {
                    SettingsRow(
                        tr("配置 WebDAV"),
                        icon = Icons.Outlined.Storage,
                        onClick = { configuring = true },
                        enabled = !model.busy,
                    )
                    if (model.vaultExists && model.unlocked && target != null) {
                        GroupDivider()
                        SettingsRow(
                            tr("立即同步并启用自动同步"),
                            icon = Icons.Outlined.Sync,
                            onClick = { model.synchronize() },
                            enabled = !model.busy,
                        )
                        if (model.syncEnabled) {
                            GroupDivider()
                            SettingsRow(
                                tr("暂停自动同步"),
                                onClick = { model.pauseSync() },
                                enabled = !model.busy,
                            )
                        }
                        GroupDivider()
                        SettingsRow(
                            tr("将本机保险库发布到空目标"),
                            onClick = { initializing = true },
                            enabled = !model.busy,
                        )
                    }
                    if (model.unlocked && target != null) {
                        GroupDivider()
                        SettingsRow(
                            tr("加入远端已有保险库"),
                            icon = Icons.Outlined.CloudDownload,
                            onClick = { joining = true },
                            enabled = !model.busy,
                        )
                    }
                }
            }
            item { SupportingText(tr("仅支持 HTTPS。WebDAV 服务密码用于连接服务器，保险库密码用于解密资料。")) }
            if (model.busy)
                item { LinearProgressIndicator(Modifier.fillMaxWidth().padding(top = 16.dp)) }
        }
    }
    if (configuring) WebDavDialog(model) { configuring = false }
    if (joining)
        SecretDialog(
            if (recoveryJoin) tr("使用恢复密钥加入远端库") else tr("预览远端保险库"),
            tr("输入远端保险库密码或 64 位恢复密钥，先预览再确认合并。"),
            { joining = false },
            extra = {
                Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                    Checkbox(recoveryJoin, { recoveryJoin = it })
                    Text(tr("使用恢复密钥"))
                }
            },
        ) { password ->
            joining = false
            model.work {
                val preview = model.sync.previewJoin(password, recoveryJoin)
                withContext(Dispatchers.Main) { model.join = preview }
            }
        }
    if (initializing)
        AlertDialog(
            onDismissRequest = { initializing = false },
            title = { Text(tr("初始化空的同步目标？")) },
            text = { Text(tr("仅在远端没有保险库时发布本机加密资料。现有远端保险库不会被覆盖。")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        initializing = false
                        model.initializeSyncTarget()
                    }
                ) {
                    Text(tr("检查并发布"))
                }
            },
            dismissButton = { TextButton(onClick = { initializing = false }) { Text(tr("取消")) } },
        )
}

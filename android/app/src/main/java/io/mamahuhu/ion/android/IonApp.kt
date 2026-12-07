@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package io.mamahuhu.ion.android

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.SecureFlagPolicy
import androidx.fragment.app.FragmentActivity
import io.mamahuhu.ion.data.Host

internal val secureDialog = DialogProperties(securePolicy = SecureFlagPolicy.SecureOn)

@Composable
fun IonApp(model: AppModel, activity: FragmentActivity) {
    val dark =
        when (model.theme) {
            "dark" -> true
            "light" -> false
            "terminal" -> model.palette != "light"
            else -> isSystemInDarkTheme()
        }
    DisposableEffect(dark) {
        val barStyle =
            if (dark) androidx.activity.SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
            else
                androidx.activity.SystemBarStyle.light(
                    android.graphics.Color.TRANSPARENT,
                    android.graphics.Color.TRANSPARENT,
                )
        activity.enableEdgeToEdge(statusBarStyle = barStyle, navigationBarStyle = barStyle)
        onDispose {}
    }
    IonTheme(dark) {
        androidx.compose.runtime.CompositionLocalProvider(
            LocalIonActivity provides model::userActivity
        ) {
            var page by rememberSaveable { mutableStateOf("sessions") }
            var editor by remember { mutableStateOf<Host?>(null) }
            var connecting by remember { mutableStateOf<Host?>(null) }
            var vaultAction by remember { mutableStateOf<String?>(null) }
            var deleting by remember { mutableStateOf<Host?>(null) }
            var webdav by remember { mutableStateOf(false) }
            var exportKind by remember { mutableStateOf("hosts") }
            var importKind by remember { mutableStateOf("hosts") }
            var restoreBytes by remember { mutableStateOf<ByteArray?>(null) }
            var copyText by remember { mutableStateOf<String?>(null) }
            val context = LocalContext.current
            val export =
                rememberLauncherForActivityResult(
                    ActivityResultContracts.CreateDocument("application/json")
                ) { uri: Uri? ->
                    model.endExternalInteraction()
                    if (uri != null)
                        model.work {
                            val bytes =
                                when {
                                    exportKind == "vault" -> model.repository.exportBackup()
                                    exportKind.startsWith("archive:") ->
                                        model.repository.exportArchive(
                                            exportKind.removePrefix("archive:")
                                        )
                                    else -> model.exportHosts()
                                }
                            checkNotNull(context.contentResolver.openOutputStream(uri, "wt")).use {
                                it.write(bytes)
                            }
                        }
                }
            val importer =
                rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) {
                    uri: Uri? ->
                    model.endExternalInteraction()
                    if (uri != null) {
                        var loaded: ByteArray? = null
                        model.work(
                            success = {
                                loaded?.let { bytes ->
                                    if (importKind == "vault") restoreBytes = bytes
                                    else model.importHosts(bytes)
                                }
                            }
                        ) {
                            loaded =
                                checkNotNull(context.contentResolver.openInputStream(uri)).use {
                                    readLimited(it, 32 * 1024 * 1024)
                                }
                        }
                    }
                }
            LaunchedEffect(model.unlocked) {
                if (!model.unlocked) {
                    editor = null
                    connecting = null
                    copyText = null
                    webdav = false
                    restoreBytes = null
                    vaultAction = null
                }
            }
            val current = model.sessions.firstOrNull { it.id == model.currentSession }
            val requestHost: (Host) -> Unit = { host ->
                page = "sessions"
                model.requestConnection(host) { connecting = it }
            }
            val terminalVisible = current != null && model.unlocked
            BackHandler(terminalVisible) { model.currentSession = null }
            BackHandler(!terminalVisible && page != "sessions") { page = "sessions" }
            val scrollBehavior = key(page) { TopAppBarDefaults.exitUntilCollapsedScrollBehavior() }
            Scaffold(
                modifier =
                    Modifier.trackIonActivity(model::userActivity)
                        .nestedScroll(scrollBehavior.nestedScrollConnection),
                containerColor = MaterialTheme.colorScheme.background,
                topBar = {
                    if (!terminalVisible)
                        LargeTopAppBar(
                            title = {
                                Text(
                                    when (page) {
                                        "hosts" -> tr("SSH 主机")
                                        "settings" -> tr("设置")
                                        else -> tr("终端会话")
                                    },
                                    fontWeight = androidx.compose.ui.text.font.FontWeight.Bold,
                                )
                            },
                            navigationIcon = {
                                if (page == "sessions")
                                    IconButton(onClick = { page = "settings" }) {
                                        Icon(
                                            Icons.Outlined.Settings,
                                            tr("设置"),
                                            tint = MaterialTheme.colorScheme.primary,
                                        )
                                    }
                                else
                                    IconButton(onClick = { page = "sessions" }) {
                                        Icon(
                                            Icons.AutoMirrored.Outlined.ArrowBack,
                                            tr("返回终端"),
                                            tint = MaterialTheme.colorScheme.primary,
                                        )
                                    }
                            },
                            actions = {
                                if (model.canCancel)
                                    TextButton(onClick = model::cancelWork) { Text(tr("取消操作")) }
                                if (page == "sessions")
                                    IconButton(onClick = { page = "hosts" }) {
                                        Icon(
                                            Icons.Outlined.Dns,
                                            tr("主机管理"),
                                            tint = MaterialTheme.colorScheme.primary,
                                        )
                                    }
                                if (page == "hosts")
                                    IconButton(
                                        onClick = { editor = Host() },
                                        enabled = model.unlocked,
                                    ) {
                                        Icon(
                                            Icons.Outlined.Add,
                                            tr("添加主机"),
                                            tint = MaterialTheme.colorScheme.primary,
                                        )
                                    }
                            },
                            scrollBehavior = scrollBehavior,
                            colors =
                                TopAppBarDefaults.largeTopAppBarColors(
                                    containerColor = MaterialTheme.colorScheme.background,
                                    scrolledContainerColor = MaterialTheme.colorScheme.background,
                                ),
                        )
                },
            ) { insets ->
                Box(Modifier.fillMaxSize().padding(insets)) {
                    if (terminalVisible)
                        key(current!!.id) {
                            TerminalPage(
                                model,
                                current,
                                onReconnect = { edit ->
                                    model.reconnect(current, edit) { connecting = it }
                                },
                            ) {
                                copyText = it
                            }
                        }
                    else if (!model.unlocked && page != "settings")
                        Column(
                            Modifier.fillMaxSize().padding(32.dp),
                            verticalArrangement = Arrangement.Center,
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            Icon(
                                Icons.Outlined.Lock,
                                null,
                                Modifier.size(52.dp),
                                tint = MaterialTheme.colorScheme.primary,
                            )
                            Spacer(Modifier.height(16.dp))
                            Text(
                                if (model.vaultExists) tr("SSH 保险库已锁定") else tr("本机资料暂不可用"),
                                style = MaterialTheme.typography.headlineSmall,
                            )
                            Text(
                                if (model.vaultExists) tr("解锁后查看主机和最近连接")
                                else tr("资料损坏或版本不受支持，原文件已保留。可从加密备份恢复。"),
                                Modifier.padding(12.dp),
                            )
                            Button(
                                onClick = { vaultAction = "unlock" },
                                enabled = model.vaultExists,
                            ) {
                                Text(tr("解锁保险库"))
                            }
                            if (model.biometrics.enrolled)
                                OutlinedButton(
                                    onClick = {
                                        model.repository.vaultID?.let { id ->
                                            model.beginExternalInteraction()
                                            model.biometrics.unlock(activity, id) {
                                                model.endExternalInteraction()
                                                it.onSuccess(model::unlockWithKey).onFailure {
                                                    model.message = it.message
                                                }
                                            }
                                        }
                                    }
                                ) {
                                    Text(tr("使用系统解锁"))
                                }
                            TextButton(onClick = { vaultAction = "recover" }) { Text(tr("使用恢复密钥")) }
                            TextButton(
                                onClick = {
                                    importKind = "vault"
                                    model.beginExternalInteraction()
                                    importer.launch(arrayOf("*/*"))
                                }
                            ) {
                                Text(tr("从加密备份恢复"))
                            }
                        }
                    else
                        when (page) {
                            "hosts" ->
                                HostPage(
                                    model,
                                    onEdit = { editor = it },
                                    onConnect = requestHost,
                                    onDelete = { deleting = it },
                                )
                            "settings" ->
                                SettingsPage(
                                    model,
                                    onWebdav = { webdav = true },
                                    onExport = { kind ->
                                        exportKind = kind
                                        model.beginExternalInteraction()
                                        export.launch(
                                            if (kind == "vault" || kind.startsWith("archive:"))
                                                "Ion-vault.ionvault"
                                            else "Ion-hosts.json"
                                        )
                                    },
                                    onImport = { kind ->
                                        importKind = kind
                                        model.beginExternalInteraction()
                                        importer.launch(
                                            arrayOf(
                                                "application/json",
                                                "application/octet-stream",
                                                "*/*",
                                            )
                                        )
                                    },
                                    activity = activity,
                                )
                            else ->
                                HomePage(
                                    model,
                                    onNew = { page = "hosts" },
                                    onAdd = { editor = Host() },
                                    onSync = { webdav = true },
                                    onConnect = requestHost,
                                )
                        }
                    if (model.busy)
                        LinearProgressIndicator(Modifier.fillMaxWidth().align(Alignment.TopCenter))
                }
            }
            editor?.let { host ->
                HostEditor(host, model, onDismiss = { editor = null }) {
                    updated,
                    password,
                    key,
                    passphrase,
                    remember ->
                    model.save(updated, password, key, passphrase, remember) { editor = null }
                }
            }
            connecting?.let { host ->
                ConnectDialog(host, onDismiss = { connecting = null }) { password, passphrase ->
                    page = "sessions"
                    model.connect(host, password, passphrase)
                    connecting = null
                }
            }
            deleting?.let { host ->
                AlertDialog(
                    onDismissRequest = { deleting = null },
                    title = { Text(trf("删除 %1\$s？", host.title)) },
                    text = { Text(tr("主机资料和本机保存的凭据将移除。已连接的会话可继续使用。")) },
                    confirmButton = {
                        TextButton(
                            onClick = {
                                model.delete(host)
                                deleting = null
                            }
                        ) {
                            Text(tr("删除"))
                        }
                    },
                    dismissButton = { TextButton(onClick = { deleting = null }) { Text(tr("取消")) } },
                )
            }
            vaultAction?.let { action ->
                VaultDialog(action, model, onDismiss = { vaultAction = null }) { password, recovery
                    ->
                    when (action) {
                        "create" -> model.createVault(password)
                        "recover" -> model.recover(recovery, password)
                        "change" -> model.changePassword(password)
                        "rotateRecovery" -> model.rotateRecovery(password)
                        else -> model.unlock(password)
                    }
                    vaultAction = null
                }
            }
            if (webdav)
                SyncSettingsPage(
                    model,
                    onDismiss = { webdav = false },
                    onVault = { vaultAction = it },
                )
            restoreBytes?.let { bytes ->
                SecretDialog(
                    tr("恢复保险库"),
                    tr("输入备份的保险库密码。验证成功后替换本机保险库，并保留旧密文备份。"),
                    onDismiss = { restoreBytes = null },
                ) { password ->
                    model.work {
                        model.repository.restoreBackup(bytes, password)
                        model.biometrics.disable()
                    }
                    restoreBytes = null
                }
            }
            model.recoveryKey?.let { material ->
                AlertDialog(
                    onDismissRequest = {},
                    properties = secureDialog,
                    title = { Text(tr("保存恢复密钥")) },
                    text = {
                        Column {
                            Text(tr("请离线保管。忘记保险库密码且没有本机解锁时，需要此密钥恢复。"))
                            SelectionContainerText(material)
                        }
                    },
                    confirmButton = {
                        TextButton(onClick = { model.acknowledgeRecovery() }) { Text(tr("我已安全保存")) }
                    },
                )
            }
            LaunchedEffect(model.join) {
                val preview = model.join ?: return@LaunchedEffect
                kotlinx.coroutines.delay(
                    (preview.expiresAt - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(0)
                )
                if (model.join === preview) {
                    preview.key.fill(0)
                    model.join = null
                    model.message = tr("合并预览已过期，请重新读取")
                }
            }
            model.join?.let { preview ->
                AlertDialog(
                    onDismissRequest = {
                        preview.key.fill(0)
                        model.join = null
                    },
                    properties = secureDialog,
                    title = { Text(tr("加入远端保险库")) },
                    text = {
                        Text(trf("合并后将有 %1\$s 台主机。现有本机保险库会保留加密备份；远端主机的私钥需要在本机重新导入。", preview.count))
                    },
                    confirmButton = {
                        TextButton(onClick = { model.confirmJoin(preview) }) { Text(tr("确认加入")) }
                    },
                    dismissButton = {
                        TextButton(
                            onClick = {
                                preview.key.fill(0)
                                model.join = null
                            }
                        ) {
                            Text(tr("取消"))
                        }
                    },
                )
            }
            if (model.passwordConflict)
                AlertDialog(
                    onDismissRequest = { model.passwordConflict = false },
                    title = { Text(tr("保险库密码冲突")) },
                    text = { Text(tr("两端都更改了库密码。请选择保留的密码包装；主机资料仍按记录合并。旧备份的密码不受此选择影响。")) },
                    confirmButton = {
                        TextButton(onClick = { model.synchronize(keepLocalHeader = true) }) {
                            Text(tr("保留本机密码"))
                        }
                    },
                    dismissButton = {
                        TextButton(onClick = { model.synchronize(keepLocalHeader = false) }) {
                            Text(tr("使用远端密码"))
                        }
                    },
                )
            if (model.conflicts.isNotEmpty()) {
                var choices by
                    remember(model.conflicts) { mutableStateOf<Map<String, Boolean>>(emptyMap()) }
                IonSubpage(
                    tr("同步冲突"),
                    { model.conflicts = emptyList() },
                    actions = {
                        TextButton(
                            onClick = { model.synchronize(choices) },
                            enabled = choices.size == model.conflicts.size && !model.busy,
                        ) {
                            Text(tr("按选择重新同步"))
                        }
                    },
                ) { insets ->
                    androidx.compose.foundation.lazy.LazyColumn(
                        Modifier.padding(insets),
                        contentPadding = PaddingValues(16.dp),
                    ) {
                        item {
                            Row {
                                TextButton(
                                    onClick = {
                                        choices = model.conflicts.associate { it.id to true }
                                    }
                                ) {
                                    Text(tr("全部保留本机"))
                                }
                                TextButton(
                                    onClick = {
                                        choices = model.conflicts.associate { it.id to false }
                                    }
                                ) {
                                    Text(tr("全部保留远端"))
                                }
                            }
                        }
                        items(model.conflicts.size) { index ->
                            val conflict = model.conflicts[index]
                            SectionTitle(conflict.title)
                            GroupedCard {
                                SettingsRow(
                                    tr("本机") + " · " + tr(conflict.localSummary),
                                    onClick = { choices = choices + (conflict.id to true) },
                                    trailing = {
                                        RadioButton(
                                            choices[conflict.id] == true,
                                            { choices = choices + (conflict.id to true) },
                                        )
                                    },
                                )
                                GroupDivider()
                                SettingsRow(
                                    tr("远端") + " · " + tr(conflict.remoteSummary),
                                    onClick = { choices = choices + (conflict.id to false) },
                                    trailing = {
                                        RadioButton(
                                            choices[conflict.id] == false,
                                            { choices = choices + (conflict.id to false) },
                                        )
                                    },
                                )
                            }
                        }
                    }
                }
            }
            copyText?.let { text ->
                AlertDialog(
                    onDismissRequest = { copyText = null },
                    title = { Text(tr("终端文本")) },
                    text = {
                        Box(Modifier.heightIn(max = 350.dp).verticalScroll(rememberScrollState())) {
                            SelectionContainerText(text)
                        }
                    },
                    confirmButton = {
                        TextButton(
                            onClick = {
                                val manager =
                                    context.getSystemService(Context.CLIPBOARD_SERVICE)
                                        as ClipboardManager
                                manager.setPrimaryClip(ClipData.newPlainText(tr("Ion 终端"), text))
                                copyText = null
                            }
                        ) {
                            Text(tr("复制全部"))
                        }
                    },
                    dismissButton = { TextButton(onClick = { copyText = null }) { Text(tr("关闭")) } },
                )
            }
            model.message?.let { message ->
                AlertDialog(
                    onDismissRequest = { model.message = null },
                    title = { Text("Ion") },
                    text = { Text(tr(message)) },
                    confirmButton = {
                        TextButton(onClick = { model.message = null }) { Text(tr("好")) }
                    },
                )
            }
        }
    }
}

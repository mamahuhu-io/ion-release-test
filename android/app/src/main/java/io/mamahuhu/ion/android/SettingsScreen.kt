@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package io.mamahuhu.ion.android

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.fragment.app.FragmentActivity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
internal fun SettingsPage(
    model: AppModel,
    onWebdav: () -> Unit,
    onExport: (String) -> Unit,
    onImport: (String) -> Unit,
    activity: FragmentActivity,
) {
    val trustStore = remember { io.mamahuhu.ion.platform.HostTrust(activity) }
    var showLanguage by remember { mutableStateOf(false) }
    var showBackups by remember { mutableStateOf(false) }
    var showTrust by remember { mutableStateOf(false) }
    var trustVersion by remember { mutableIntStateOf(0) }
    var forgetting by remember { mutableStateOf<io.mamahuhu.ion.platform.HostTrust.Record?>(null) }
    var history by remember { mutableStateOf(false) }
    var information by remember { mutableStateOf<String?>(null) }
    var removingBackup by remember {
        mutableStateOf<io.mamahuhu.ion.data.HostRepository.Backup?>(null)
    }
    var historyVersion by remember { mutableIntStateOf(0) }
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            if (granted) model.setBackground(true) else model.message = tr("未获得通知权限，后台保持未启用")
        }
    val savedAppearance =
        TerminalAppearance(model.theme, model.fontSize, model.palette, model.cursor, model.blink)
    var draft by remember { mutableStateOf(savedAppearance) }
    fun applyAppearance(theme: String, size: Float) {
        draft = draft.copy(theme = theme, fontSize = size)
    }
    fun terminalAppearance(
        nextPalette: String = draft.palette,
        nextCursor: String = draft.cursor,
        nextBlink: Boolean = draft.blink,
    ) {
        draft = draft.copy(palette = nextPalette, cursor = nextCursor, blink = nextBlink)
    }
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 28.dp),
    ) {
        item {
            GroupedCard {
                SettingsRow(
                    tr("语言"),
                    when (model.language) {
                        "en" -> "English"
                        "zh-Hans" -> "简体中文"
                        else -> tr("跟随系统")
                    },
                    Icons.Outlined.Language,
                    onClick = { showLanguage = true },
                )
            }
        }
        item { SectionTitle(tr("跨设备")) }
        item {
            GroupedCard {
                SettingsRow(
                    tr("SSH 保险库同步"),
                    tr(model.syncStatus),
                    Icons.Outlined.CloudSync,
                    onClick = onWebdav,
                )
                GroupDivider()
                SettingsRow(
                    tr("备份与导入导出"),
                    icon = Icons.Outlined.ImportExport,
                    onClick = { showBackups = true },
                )
            }
        }
        item { SectionTitle(tr("本机终端外观")) }
        item {
            GroupedCard {
                SettingsRow(
                    tr("应用外观"),
                    trailing = {
                        ChoiceMenu(
                            draft.theme,
                            listOf(
                                "terminal" to tr("跟随终端配色"),
                                "system" to tr("跟随系统"),
                                "light" to tr("浅色"),
                                "dark" to tr("深色"),
                            ),
                        ) {
                            applyAppearance(it, draft.fontSize)
                        }
                    },
                )
                GroupDivider()
                SettingsRow(
                    trf("终端字号 %1\$s", draft.fontSize.toInt()),
                    trailing = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            IconButton(
                                onClick = {
                                    applyAppearance(
                                        draft.theme,
                                        (draft.fontSize - 1).coerceAtLeast(9f),
                                    )
                                },
                                enabled = draft.fontSize > 9,
                            ) {
                                Icon(Icons.Outlined.Remove, tr("减小字号"))
                            }
                            IconButton(
                                onClick = {
                                    applyAppearance(
                                        draft.theme,
                                        (draft.fontSize + 1).coerceAtMost(32f),
                                    )
                                },
                                enabled = draft.fontSize < 32,
                            ) {
                                Icon(Icons.Outlined.Add, tr("增大字号"))
                            }
                        }
                    },
                )
                GroupDivider()
                SettingsRow(
                    tr("终端配色"),
                    trailing = {
                        ChoiceMenu(
                            draft.palette,
                            listOf("dark" to tr("深色"), "light" to tr("浅色"), "navy" to tr("午夜蓝")),
                        ) {
                            terminalAppearance(nextPalette = it)
                        }
                    },
                )
                GroupDivider()
                SettingsRow(
                    tr("光标"),
                    trailing = {
                        ChoiceMenu(
                            draft.cursor,
                            listOf("block" to tr("方块"), "bar" to tr("竖线"), "underline" to tr("下划线")),
                        ) {
                            terminalAppearance(nextCursor = it)
                        }
                    },
                )
                GroupDivider()
                SettingsRow(
                    tr("光标闪烁"),
                    trailing = { Switch(draft.blink, { terminalAppearance(nextBlink = it) }) },
                )
                Box(
                    Modifier.padding(horizontal = 16.dp, vertical = 8.dp)
                        .clip(MaterialTheme.shapes.small)
                ) {
                    TerminalAppearancePreview(
                        draft.fontSize,
                        draft.palette,
                        draft.cursor,
                        draft.blink,
                    )
                }
                SettingsRow(
                    tr("恢复默认值"),
                    onClick = {
                        applyAppearance("terminal", 15f)
                        terminalAppearance("dark", "block", true)
                    },
                    trailing = {
                        Icon(
                            Icons.Outlined.RestartAlt,
                            null,
                            tint = MaterialTheme.colorScheme.primary,
                        )
                    },
                )
            }
        }
        item {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton(
                    onClick = { draft = savedAppearance },
                    enabled = draft != savedAppearance,
                ) {
                    Text(tr("取消修改"))
                }
                Button(
                    onClick = { model.saveAppearance(draft) },
                    enabled = draft != savedAppearance,
                ) {
                    Text(tr("保存终端外观"))
                }
            }
            SupportingText(tr("仅保存在当前设备，点击保存后生效；返回会放弃未保存的外观修改。"))
        }
        item { SectionTitle(tr("SSH 安全")) }
        item {
            GroupedCard {
                SettingsRow(
                    tr("服务器信任记录"),
                    icon = Icons.Outlined.VerifiedUser,
                    onClick = { showTrust = true },
                )
                GroupDivider()
                SettingsRow(
                    tr("SSH 保险库"),
                    if (!model.vaultExists) tr("尚未创建")
                    else if (model.unlocked) tr("已解锁") else tr("已锁定"),
                    Icons.Outlined.Lock,
                    onClick = onWebdav,
                )
                if (model.vaultExists && model.unlocked) {
                    GroupDivider()
                    SettingsRow(
                        if (model.biometrics.enrolled) tr("关闭系统解锁") else tr("启用指纹／系统解锁"),
                        icon = Icons.Outlined.Fingerprint,
                        onClick = {
                            if (model.biometrics.enrolled) {
                                model.biometrics.disable()
                                model.message = tr("已关闭本机系统解锁")
                            } else if (!model.biometrics.available)
                                model.message = tr("设备未配置可用的强生物识别或锁屏认证，仍可使用库密码")
                            else {
                                val raw = model.repository.keyCopy()
                                model.beginExternalInteraction()
                                model.biometrics.enroll(
                                    activity,
                                    checkNotNull(model.repository.vaultID),
                                    raw,
                                ) { result ->
                                    model.endExternalInteraction()
                                    result
                                        .onSuccess { model.message = tr("已启用系统解锁") }
                                        .onFailure { model.message = it.message }
                                }
                                raw.fill(0)
                            }
                        },
                    )
                }
                GroupDivider()
                SettingsRow(
                    tr("后台保持连接"),
                    trailing = {
                        Switch(
                            model.backgroundEnabled,
                            { enabled ->
                                if (enabled && android.os.Build.VERSION.SDK_INT >= 33)
                                    permission.launch(
                                        android.Manifest.permission.POST_NOTIFICATIONS
                                    )
                                else model.setBackground(enabled)
                            },
                        )
                    },
                )
            }
        }
        item { SupportingText(tr("主机密钥变化时阻止连接。默认离开应用会断开会话并锁库；可主动启用后台连接。")) }
        item { SectionTitle(tr("关于")) }
        item {
            GroupedCard {
                SettingsRow("Ion", "Android ${BuildConfig.VERSION_NAME}", Icons.Outlined.Terminal)
                GroupDivider()
                SettingsRow(tr("隐私说明"), onClick = { information = "privacy" })
                GroupDivider()
                SettingsRow(
                    tr("联系支持"),
                    onClick = {
                        runCatching {
                                activity.startActivity(
                                    android.content.Intent(
                                        android.content.Intent.ACTION_SENDTO,
                                        Uri.parse("mailto:support@mamahuhu.io"),
                                    )
                                )
                            }
                            .onFailure { model.message = tr("没有可用的邮件应用") }
                    },
                )
                GroupDivider()
                SettingsRow(tr("开源许可"), onClick = { information = "licenses" })
            }
        }
    }
    if (showLanguage)
        IonSubpage(tr("语言"), { showLanguage = false }) { insets ->
            Column(Modifier.padding(insets).padding(16.dp)) {
                GroupedCard {
                    listOf("system" to tr("跟随系统"), "en" to "English", "zh-Hans" to "简体中文")
                        .forEachIndexed { index, (id, label) ->
                            if (index > 0) GroupDivider()
                            SettingsRow(
                                label,
                                onClick = {
                                    model.chooseLanguage(id)
                                    activity.recreate()
                                },
                                trailing = {
                                    RadioButton(
                                        model.language == id,
                                        onClick = {
                                            model.chooseLanguage(id)
                                            activity.recreate()
                                        },
                                    )
                                },
                            )
                        }
                }
            }
        }
    if (showBackups)
        IonSubpage(tr("备份与导入导出"), { showBackups = false }) { insets ->
            Column(Modifier.padding(insets).verticalScroll(rememberScrollState()).padding(16.dp)) {
                SectionTitle(tr("SSH 保险库"))
                GroupedCard {
                    if (model.vaultExists) {
                        SettingsRow(
                            tr("导出加密备份"),
                            icon = Icons.Outlined.FileDownload,
                            onClick = { onExport("vault") },
                        )
                        GroupDivider()
                    }
                    SettingsRow(
                        tr("从加密备份恢复"),
                        icon = Icons.Outlined.Restore,
                        onClick = { onImport("vault") },
                    )
                    GroupDivider()
                    SettingsRow(
                        tr("历史加密备份"),
                        icon = Icons.Outlined.History,
                        onClick = { history = true },
                    )
                }
                SectionTitle(tr("主机资料"))
                GroupedCard {
                    SettingsRow(
                        tr("导出主机资料"),
                        onClick = { onExport("hosts") },
                        enabled = model.unlocked,
                    )
                    GroupDivider()
                    SettingsRow(
                        tr("导入主机资料"),
                        onClick = { onImport("hosts") },
                        enabled = model.unlocked,
                    )
                }
                SupportingText(tr("主机资料导出不包含密码、私钥和本机信任记录。"))
            }
        }
    information?.let { kind ->
        val text =
            remember(kind) {
                if (kind == "privacy") tr("privacy_policy")
                else {
                    fun readAssets(path: String): String {
                        val children = activity.assets.list(path).orEmpty()
                        return if (children.isEmpty())
                            runCatching {
                                    activity.assets.open(path).bufferedReader().use {
                                        it.readText()
                                    }
                                }
                                .getOrDefault("")
                        else
                            children.sorted().joinToString("\n\n") {
                                val child = "$path/$it"
                                "── $child ──\n" + readAssets(child)
                            }
                    }
                    readAssets("licenses")
                }
            }
        IonSubpage(if (kind == "privacy") tr("隐私说明") else tr("开源许可"), { information = null }) {
            insets ->
            Box(
                Modifier.fillMaxSize()
                    .padding(insets)
                    .verticalScroll(rememberScrollState())
                    .padding(20.dp)
            ) {
                SelectionContainerText(text)
            }
        }
    }
    if (history)
        IonSubpage(tr("历史加密备份"), { history = false }) { insets ->
            val backups = remember(historyVersion, model.busy) { model.repository.backups() }
            LazyColumn(
                Modifier.fillMaxSize().padding(insets),
                contentPadding = PaddingValues(16.dp),
            ) {
                if (backups.isEmpty())
                    item {
                        GroupedCard {
                            EmptyContent(
                                Icons.Outlined.History,
                                tr("暂无历史备份"),
                                tr("恢复或合并前保留的加密副本会显示在这里。"),
                            )
                        }
                    }
                items(backups.size) { index ->
                    val item = backups[index]
                    Spacer(Modifier.height(12.dp))
                    GroupedCard {
                        Column(Modifier.padding(16.dp)) {
                            Text(
                                java.text.DateFormat.getDateTimeInstance()
                                    .format(java.util.Date(item.created)),
                                style = MaterialTheme.typography.titleSmall,
                            )
                            SupportingText("${item.size / 1024} KB")
                            Row {
                                TextButton(onClick = { onExport("archive:" + item.id) }) {
                                    Text(tr("导出"))
                                }
                                TextButton(onClick = { removingBackup = item }) {
                                    Text(tr("删除"), color = MaterialTheme.colorScheme.error)
                                }
                            }
                        }
                    }
                }
            }
        }
    removingBackup?.let { item ->
        AlertDialog(
            onDismissRequest = { removingBackup = null },
            title = { Text(tr("永久删除此历史备份？")) },
            text = { Text(tr("不会更改当前保险库。此备份删除后无法恢复，请先导出需要保留的副本。")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        model.work(success = { historyVersion++ }) {
                            model.repository.removeArchive(item.id)
                        }
                        removingBackup = null
                    }
                ) {
                    Text(tr("删除备份"))
                }
            },
            dismissButton = { TextButton(onClick = { removingBackup = null }) { Text(tr("取消")) } },
        )
    }

    if (showTrust)
        IonSubpage(tr("服务器信任记录"), { showTrust = false }) { insets ->
            val records = remember(trustVersion) { trustStore.records() }
            LazyColumn(
                Modifier.fillMaxSize().padding(insets),
                contentPadding = PaddingValues(16.dp),
            ) {
                item { SupportingText(tr("主机密钥变化时阻止连接。请先核对服务器指纹，再移除旧记录。")) }
                if (records.isEmpty())
                    item {
                        GroupedCard {
                            EmptyContent(
                                Icons.Outlined.VerifiedUser,
                                tr("暂无信任记录"),
                                tr("首次连接确认的服务器指纹会保存在这里。"),
                            )
                        }
                    }
                items(records.size) { index ->
                    val record = records[index]
                    Spacer(Modifier.height(12.dp))
                    GroupedCard {
                        Column(
                            Modifier.padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(record.endpoint, style = MaterialTheme.typography.titleSmall)
                            SelectionContainerText(record.fingerprint)
                            TextButton(onClick = { forgetting = record }) { Text(tr("忘记此服务器")) }
                        }
                    }
                }
            }
        }
    forgetting?.let { record ->
        AlertDialog(
            onDismissRequest = { forgetting = null },
            title = { Text(tr("忘记服务器信任？")) },
            text = { Text(trf("下次连接时需要重新确认 %1\$s 的主机指纹。", record.endpoint)) },
            confirmButton = {
                TextButton(
                    onClick = {
                        runCatching { trustStore.forget(record) }
                            .onSuccess { trustVersion++ }
                            .onFailure { model.message = it.message }
                        forgetting = null
                    }
                ) {
                    Text(tr("忘记"))
                }
            },
            dismissButton = { TextButton(onClick = { forgetting = null }) { Text(tr("取消")) } },
        )
    }
}

@Composable
internal fun WebDavDialog(model: AppModel, onDismiss: () -> Unit) {
    val target = remember { model.sync.target() }
    var validated by remember { mutableStateOf(target != null) }
    var endpoint by remember { mutableStateOf(target?.optString("endpoint") ?: "https://") }
    var directory by remember { mutableStateOf(target?.optString("directory") ?: "/") }
    var username by remember { mutableStateOf(target?.optString("username") ?: "") }
    var password by remember { mutableStateOf("") }
    IonSubpage(
        tr("配置 WebDAV"),
        { if (!model.busy) onDismiss() },
        actions = {
            TextButton(
                onClick = {
                    model.work(cancellable = true) {
                        model.sync.configureAndProbe(endpoint, directory, username, password)
                        withContext(Dispatchers.Main) {
                            validated = true
                            model.syncStatus = tr("连接测试通过")
                            model.message = tr("WebDAV 条件写入与锁能力验证通过")
                        }
                    }
                },
                enabled = !model.busy,
            ) {
                Text(tr("保存并测试"))
            }
        },
    ) { insets ->
        Column(
            Modifier.fillMaxSize()
                .padding(insets)
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            SectionTitle(tr("服务器"))
            GroupedCard {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Field(
                        tr("服务器地址"),
                        endpoint,
                        {
                            endpoint = it
                            validated = false
                        },
                        KeyboardType.Uri,
                    )
                    Field(
                        tr("目录"),
                        directory,
                        {
                            directory = it
                            validated = false
                        },
                    )
                }
            }
            SupportingText(tr("使用现有服务器目录。仅支持 HTTPS，不接受重定向。"))
            SectionTitle(tr("认证"))
            GroupedCard {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Field(
                        tr("用户名"),
                        username,
                        {
                            username = it
                            validated = false
                        },
                    )
                    PasswordField(tr("WebDAV 密码（留空保留）"), password) {
                        password = it
                        validated = false
                    }
                }
            }
            SupportingText(tr("服务密码由 Android Keystore 加密保存在本机，不参与保险库同步。"))
            if (validated) SupportingText(tr("连接测试通过"))
            if (model.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        }
    }
}

@Composable
internal fun TerminalAppearancePreview(
    fontSize: Float,
    palette: String,
    cursor: String,
    blink: Boolean,
) {
    val buffer = remember {
        io.mamahuhu.ion.terminal.TerminalBuffer().apply {
            feed("Aa 中文 0123456789\r\n$ ion ssh\r\n".toByteArray())
        }
    }
    DisposableEffect(buffer) { onDispose { buffer.close() } }
    AndroidView(
        factory = {
            io.mamahuhu.ion.terminal.TerminalView(it).apply {
                this.buffer = buffer
                isFocusable = false
            }
        },
        update = {
            buffer.appearance(palette, cursor, blink)
            it.fontSize = fontSize
        },
        modifier = Modifier.fillMaxWidth().height((fontSize * 6).coerceAtLeast(100f).dp),
    )
}

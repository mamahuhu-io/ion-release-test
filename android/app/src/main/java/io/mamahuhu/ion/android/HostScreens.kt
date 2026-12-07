@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package io.mamahuhu.ion.android

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import io.mamahuhu.ion.data.Host
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
internal fun HostEditor(
    host: Host,
    model: AppModel,
    onDismiss: () -> Unit,
    onSave: (Host, String?, String?, String?, Boolean) -> Unit,
) {
    var alias by remember { mutableStateOf(host.alias) }
    var name by remember { mutableStateOf(host.name) }
    var address by remember { mutableStateOf(host.hostname) }
    var username by remember { mutableStateOf(host.username) }
    var port by remember { mutableStateOf(host.port.toString()) }
    var group by remember { mutableStateOf(host.group) }
    var tags by remember { mutableStateOf(host.tags) }
    var auth by remember { mutableStateOf(host.authentication) }
    var password by remember { mutableStateOf("") }
    var passphrase by remember { mutableStateOf("") }
    var rememberPassword by remember { mutableStateOf(model.hosts.any { it.id == host.id }) }
    var share by remember { mutableStateOf(host.shareCredentials) }
    var key by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val context = LocalContext.current
    val importKey =
        rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            model.endExternalInteraction()
            if (uri != null)
                model.work {
                    val bytes =
                        checkNotNull(context.contentResolver.openInputStream(uri)).use {
                            readLimited(
                                it,
                                io.mamahuhu.ion.platform.PrivateKeyInspector.MAXIMUM_BYTES,
                            )
                        }
                    val text = bytes.toString(Charsets.UTF_8)
                    io.mamahuhu.ion.platform.PrivateKeyInspector.inspect(text, passphrase)
                    withContext(Dispatchers.Main) { key = text }
                }
        }
    var favorite by remember { mutableStateOf(host.favorite) }
    fun save() {
        val next =
            host.copy(
                name = name,
                alias = alias.trim().ifBlank { "ion-" + host.id.lowercase() },
                favorite = favorite,
                hostname = address.trim(),
                username = username.trim(),
                port = port.toIntOrNull() ?: 0,
                group = group.trim(),
                tags = tags,
                authentication = auth,
                shareCredentials = share,
            )
        runCatching { next.validate() }
            .onSuccess {
                onSave(
                    next,
                    password.takeIf { it.isNotEmpty() },
                    key,
                    passphrase.takeIf { it.isNotEmpty() },
                    rememberPassword,
                )
            }
            .onFailure { error = it.message }
    }
    IonSubpage(
        if (model.hosts.any { it.id == host.id }) tr("主机资料") else tr("添加 SSH 主机"),
        { if (!model.busy) onDismiss() },
        actions = { TextButton(onClick = { save() }, enabled = !model.busy) { Text(tr("保存")) } },
    ) { insets ->
        Column(
            Modifier.fillMaxSize()
                .padding(insets)
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            SectionTitle(tr("连接"))
            GroupedCard {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Field(tr("名称"), name, { name = it })
                    Field(tr("连接别名"), alias, { alias = it })
                    Field(tr("主机地址"), address, { address = it }, KeyboardType.Uri)
                    Field(tr("用户名"), username, { username = it })
                    Field(tr("端口"), port, { port = it }, KeyboardType.Number)
                }
            }
            SectionTitle(tr("认证"))
            GroupedCard {
                SettingsRow(
                    tr("方式"),
                    trailing = {
                        ChoiceMenu(auth, listOf("password" to tr("密码"), "privateKey" to tr("私钥"))) {
                            auth = it
                        }
                    },
                )
                GroupDivider()
                if (auth == "password") {
                    SettingsRow(
                        tr("保存密码到本机安全存储"),
                        trailing = { Switch(rememberPassword, { rememberPassword = it }) },
                    )
                    if (rememberPassword)
                        Box(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                            PasswordField(tr("密码（留空保留原值）"), password) { password = it }
                        }
                } else {
                    SettingsRow(
                        if (key == null) tr("导入本机私钥") else tr("已选择私钥"),
                        icon = androidx.compose.material.icons.Icons.Outlined.Key,
                        onClick = {
                            model.beginExternalInteraction()
                            importKey.launch(arrayOf("*/*"))
                        },
                    )
                    Box(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                        PasswordField(tr("私钥口令（可选）"), passphrase) { passphrase = it }
                    }
                }
            }
            if (auth == "privateKey") SupportingText(tr("私钥仅保存在本机，不参与同步。口令保存在安全存储，同步需单独允许。"))
            SectionTitle(tr("凭据共享"))
            GroupedCard {
                SettingsRow(tr("允许同步此连接的密码或口令"), trailing = { Switch(share, { share = it }) })
            }
            SupportingText(tr("默认关闭。私钥始终保留在当前设备。"))
            if (host.proxyJump.isNotEmpty()) SupportingText(tr("此主机含跳板配置，当前移动版暂不支持连接；保存时保留原配置。"))
            SectionTitle(tr("组织"))
            GroupedCard {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Field(tr("分组"), group, { group = it })
                    Field(tr("标签（逗号分隔）"), tags, { tags = it })
                }
                GroupDivider()
                SettingsRow(tr("收藏"), trailing = { Switch(favorite, { favorite = it }) })
            }
            error?.let {
                Text(
                    tr(it),
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(16.dp),
                )
            }
            Spacer(Modifier.height(24.dp))
        }
    }
}

@Composable
internal fun Field(
    label: String,
    value: String,
    onChange: (String) -> Unit,
    type: KeyboardType = KeyboardType.Text,
) {
    val activity = LocalIonActivity.current
    OutlinedTextField(
        value,
        {
            activity()
            onChange(it)
        },
        label = { Text(label) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = type, autoCorrectEnabled = false),
        modifier = Modifier.fillMaxWidth(),
    )
}

@Composable
internal fun PasswordField(label: String, value: String, onChange: (String) -> Unit) {
    val activity = LocalIonActivity.current
    OutlinedTextField(
        value,
        {
            activity()
            onChange(it)
        },
        label = { Text(label) },
        singleLine = true,
        visualTransformation = PasswordVisualTransformation(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
        modifier = Modifier.fillMaxWidth(),
    )
}

@Composable
internal fun ConnectDialog(host: Host, onDismiss: () -> Unit, onConnect: (String, String) -> Unit) {
    var secret by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onDismiss,
        properties = secureDialog,
        title = { Text(trf("连接 %1\$s", host.title)) },
        text = {
            Column {
                Text("${host.username}@${host.hostname}:${host.port}")
                PasswordField(
                    if (host.authentication == "privateKey") tr("私钥口令（已保存可留空）")
                    else tr("密码（已保存可留空）"),
                    secret,
                ) {
                    secret = it
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    onConnect(
                        if (host.authentication == "password") secret else "",
                        if (host.authentication == "privateKey") secret else "",
                    )
                }
            ) {
                Text(tr("连接"))
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(tr("取消")) } },
    )
}

@Composable
internal fun SecretDialog(
    title: String,
    description: String,
    onDismiss: () -> Unit,
    extra: @Composable () -> Unit = {},
    onConfirm: (String) -> Unit,
) {
    var password by remember(title) { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onDismiss,
        properties = secureDialog,
        title = { Text(title) },
        text = {
            Column {
                extra()
                Text(description)
                PasswordField(tr("保险库密码"), password) { password = it }
            }
        },
        confirmButton = {
            TextButton(onClick = { onConfirm(password) }, enabled = password.isNotEmpty()) {
                Text(tr("继续"))
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(tr("取消")) } },
    )
}

@Composable
internal fun VaultDialog(
    action: String,
    model: AppModel,
    onDismiss: () -> Unit,
    onConfirm: (String, String) -> Unit,
) {
    var password by remember { mutableStateOf("") }
    var confirmation by remember { mutableStateOf("") }
    var material by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    val creating = action in listOf("create", "change", "recover")
    AlertDialog(
        onDismissRequest = onDismiss,
        properties = secureDialog,
        title = {
            Text(
                when (action) {
                    "create" -> tr("创建保险库")
                    "change" -> tr("更改库密码")
                    "recover" -> tr("恢复保险库")
                    "rotateRecovery" -> tr("重新生成恢复密钥")
                    else -> tr("解锁保险库")
                }
            )
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (action == "recover") Field(tr("64 位恢复密钥"), material, { material = it })
                PasswordField(if (creating) tr("新密码，至少 12 个字符") else tr("保险库密码"), password) {
                    password = it
                }
                if (creating) PasswordField(tr("确认密码"), confirmation) { confirmation = it }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    if (creating && password != confirmation) error = tr("两次输入的密码不一致")
                    else onConfirm(password, material)
                },
                enabled = password.isNotEmpty() && !model.busy,
            ) {
                Text(tr("继续"))
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(tr("取消")) } },
    )
}

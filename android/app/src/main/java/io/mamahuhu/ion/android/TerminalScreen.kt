@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package io.mamahuhu.ion.android

import android.content.ClipboardManager
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import io.mamahuhu.ion.platform.SshSession
import io.mamahuhu.ion.terminal.TerminalView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
internal fun TerminalPage(
    model: AppModel,
    session: SshSession,
    onReconnect: (Boolean) -> Unit,
    onCopy: (String) -> Unit,
) {
    val alive by session.alive.collectAsState()
    var menu by remember { mutableStateOf(false) }
    var fontSize by remember { mutableFloatStateOf(session.fontSizeOverride ?: model.fontSize) }
    val status by session.status.collectAsState()
    val trust by session.trust.collectAsState()
    var ctrl by remember { mutableStateOf(false) }
    var alt by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    var finding by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var matches by remember { mutableStateOf("0 / 0") }
    fun find(direction: Int) {
        scope.launch {
            val result = withContext(Dispatchers.IO) { session.terminal.find(query, direction) }
            matches = "${result[0]} / ${result[1]}"
        }
    }
    var pendingPaste by remember { mutableStateOf<String?>(null) }
    Column(Modifier.fillMaxSize().imePadding()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = { model.currentSession = null }) {
                Icon(Icons.Outlined.ArrowBack, tr("返回会话"))
            }
            Column(Modifier.weight(1f)) {
                Text(session.host.title, style = MaterialTheme.typography.titleMedium)
                Text(tr(status), style = MaterialTheme.typography.labelSmall)
            }
            IconButton(onClick = { finding = !finding }) {
                Icon(Icons.Outlined.Search, tr("查找终端文本"))
            }
            IconButton(onClick = { onCopy(session.terminal.text()) }) {
                Icon(Icons.Outlined.ContentCopy, tr("选择与复制终端文本"))
            }
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, tr("会话操作")) }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem(
                        text = { Text(tr("重新连接")) },
                        onClick = {
                            menu = false
                            onReconnect(false)
                        },
                    )
                    DropdownMenuItem(
                        text = { Text(tr("修改本次认证信息")) },
                        onClick = {
                            menu = false
                            onReconnect(true)
                        },
                    )
                    DropdownMenuItem(
                        text = { Text(tr("增大字号")) },
                        enabled = fontSize < 32,
                        onClick = {
                            fontSize = (fontSize + 1).coerceAtMost(32f)
                            session.fontSizeOverride = fontSize
                            menu = false
                        },
                    )
                    DropdownMenuItem(
                        text = { Text(tr("减小字号")) },
                        enabled = fontSize > 9,
                        onClick = {
                            fontSize = (fontSize - 1).coerceAtLeast(9f)
                            session.fontSizeOverride = fontSize
                            menu = false
                        },
                    )
                    DropdownMenuItem(
                        text = { Text(tr("回到最新输出")) },
                        onClick = {
                            session.terminal.scroll(Int.MAX_VALUE)
                            menu = false
                        },
                    )
                    DropdownMenuItem(
                        text = { Text(tr("断开连接")) },
                        onClick = {
                            menu = false
                            model.closeSession(session.id)
                        },
                    )
                }
            }
        }
        if (!alive)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
                TextButton(onClick = { onReconnect(false) }) { Text(tr("重新连接")) }
                TextButton(onClick = { onReconnect(true) }) { Text(tr("修改本次认证信息")) }
            }
        if (finding)
            Row(
                Modifier.padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                OutlinedTextField(
                    query,
                    { if (it.toByteArray().size <= 1024) query = it },
                    label = { Text(tr("查找终端文本")) },
                    singleLine = true,
                    modifier = Modifier.weight(1f),
                    keyboardActions =
                        androidx.compose.foundation.text.KeyboardActions(onSearch = { find(1) }),
                    keyboardOptions =
                        androidx.compose.foundation.text.KeyboardOptions(
                            imeAction = androidx.compose.ui.text.input.ImeAction.Search
                        ),
                )
                Text(
                    matches,
                    style = MaterialTheme.typography.labelSmall,
                    modifier = Modifier.padding(8.dp),
                )
                IconButton(onClick = { find(-1) }) {
                    Icon(Icons.Outlined.KeyboardArrowUp, tr("上一个匹配"))
                }
                IconButton(onClick = { find(1) }) {
                    Icon(Icons.Outlined.KeyboardArrowDown, tr("下一个匹配"))
                }
                IconButton(
                    onClick = {
                        finding = false
                        query = ""
                        scope.launch(Dispatchers.IO) { session.terminal.find("") }
                    }
                ) {
                    Icon(Icons.Outlined.Close, tr("关闭查找"))
                }
            }
        AndroidView(
            factory = { context ->
                TerminalView(context).apply {
                    buffer = session.terminal
                    send = { bytes ->
                        model.userActivity()
                        session.send(bytes)
                    }
                    resized = session::resize
                    copyRequested = onCopy
                }
            },
            update = {
                it.buffer = session.terminal
                it.send = { bytes ->
                    model.userActivity()
                    session.send(bytes)
                }
                it.resized = session::resize
                session.terminal.appearance(model.palette, model.cursor, model.blink)
                it.fontSize = fontSize
                it.copyRequested = onCopy
                it.controlModifier = ctrl
                it.altModifier = alt
                it.modifierUsed = {
                    ctrl = false
                    alt = false
                }
            },
            modifier = Modifier.fillMaxWidth().weight(1f),
        )
        Row(
            Modifier.fillMaxWidth()
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            FilterChip(selected = ctrl, onClick = { ctrl = !ctrl }, label = { Text("Ctrl") })
            FilterChip(selected = alt, onClick = { alt = !alt }, label = { Text("Alt") })
            listOf("Esc" to 4, "Tab" to 3, "↑" to 5, "↓" to 6, "←" to 7, "→" to 8).forEach {
                (title, code) ->
                TextButton(
                    onClick = {
                        session.send(
                            session.terminal.key(code, (if (ctrl) 2 else 0) or (if (alt) 4 else 0))
                        )
                        ctrl = false
                        alt = false
                    },
                    contentPadding = PaddingValues(horizontal = 12.dp),
                ) {
                    Text(title)
                }
            }
            if (ctrl)
                TextButton(
                    onClick = {
                        session.send(byteArrayOf(3))
                        ctrl = false
                        alt = false
                    }
                ) {
                    Text("Ctrl+C")
                }
            TextButton(
                onClick = {
                    val clipboard =
                        androidx.core.content.ContextCompat.getSystemService(
                            model.getApplication(),
                            ClipboardManager::class.java,
                        )
                    clipboard
                        ?.primaryClip
                        ?.getItemAt(0)
                        ?.coerceToText(model.getApplication())
                        ?.toString()
                        ?.let { text ->
                            if (
                                text.contains('\n') ||
                                    text.contains('\r') ||
                                    text.contains('\u001b')
                            )
                                pendingPaste = text
                            else
                                runCatching { session.send(session.terminal.paste(text)) }
                                    .onFailure { model.message = it.message }
                        }
                }
            ) {
                Text(tr("粘贴"))
            }
        }
    }
    pendingPaste?.let { text ->
        AlertDialog(
            onDismissRequest = { pendingPaste = null },
            title = { Text(tr("确认粘贴到终端")) },
            text = { Text(tr("内容包含换行或控制字符，可能执行远端命令。确认后按终端当前粘贴模式发送。")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        runCatching { session.send(session.terminal.paste(text, true)) }
                            .onFailure { model.message = it.message }
                        pendingPaste = null
                    }
                ) {
                    Text(tr("粘贴"))
                }
            },
            dismissButton = { TextButton(onClick = { pendingPaste = null }) { Text(tr("取消")) } },
        )
    }
    trust?.let { request ->
        AlertDialog(
            onDismissRequest = { request.decision.complete(false) },
            title = { Text(if (request.previous == null) tr("确认服务器身份") else tr("服务器主机密钥已变化")) },
            text = {
                Column {
                    Text(request.endpoint)
                    SelectionContainerText(request.fingerprint)
                    if (request.previous != null) Text(tr("当前连接已阻止。请先通过可信渠道核实密钥变化，再到设置中管理旧的信任记录。"))
                    else Text(tr("首次连接需要确认主机指纹，信任记录只保存在本机。"))
                }
            },
            confirmButton = {
                TextButton(onClick = { request.decision.complete(request.previous == null) }) {
                    Text(if (request.previous == null) tr("信任并连接") else tr("停止连接"))
                }
            },
            dismissButton = {
                TextButton(onClick = { request.decision.complete(false) }) { Text(tr("取消")) }
            },
        )
    }
}

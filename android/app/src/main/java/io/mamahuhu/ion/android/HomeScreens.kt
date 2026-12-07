@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package io.mamahuhu.ion.android

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import io.mamahuhu.ion.data.Host

@Composable
internal fun HomePage(
    model: AppModel,
    onNew: () -> Unit,
    onAdd: () -> Unit,
    onConnect: (Host) -> Unit,
    onSync: () -> Unit,
) {
    val recent =
        model.hosts.filter { it.lastConnected > 0 }.sortedByDescending { it.lastConnected }.take(5)
    val favorites = model.hosts.filter { it.favorite }.sortedBy { it.title.lowercase() }
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 28.dp),
    ) {
        if (model.sessions.isEmpty())
            item {
                GroupedCard {
                    EmptyContent(
                        Icons.Outlined.Terminal,
                        tr("你的远程终端"),
                        if (model.hosts.isEmpty()) tr("添加服务器或同步主机，开始 SSH 会话。")
                        else tr("选择主机开始连接，终端会话会保留在这里。"),
                    )
                    GroupDivider()
                    SettingsRow(tr("新建 SSH 会话"), icon = Icons.Outlined.Add, onClick = onNew)
                }
            }
        else {
            item { SectionTitle(tr("当前会话")) }
            itemsIndexed(model.sessions, key = { _, session -> session.id }) { index, session ->
                val status by session.status.collectAsState()
                ListCell(index, model.sessions.size) {
                    SettingsRow(
                        session.host.title,
                        tr(status),
                        Icons.Outlined.Terminal,
                        onClick = { model.currentSession = session.id },
                        trailing = {
                            IconButton(onClick = { model.closeSession(session.id) }) {
                                Icon(
                                    Icons.Outlined.Close,
                                    tr("断开会话"),
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        },
                    )
                }
            }
            item {
                Spacer(Modifier.height(12.dp))
                GroupedCard {
                    SettingsRow(tr("新建 SSH 会话"), icon = Icons.Outlined.Add, onClick = onNew)
                }
            }
        }
        fun hostSection(title: String, hosts: List<Host>) {
            if (hosts.isEmpty()) return
            item { SectionTitle(title) }
            itemsIndexed(hosts, key = { _, host -> title + host.id }) { index, host ->
                ListCell(index, hosts.size) { HostCard(host, onClick = { onConnect(host) }) }
            }
        }
        hostSection(tr("最近连接"), recent)
        hostSection(tr("收藏主机"), favorites)
        if (recent.isEmpty() && favorites.isEmpty()) hostSection(tr("可连接主机"), model.hosts.take(5))
        if (model.hosts.isEmpty())
            item {
                Spacer(Modifier.height(24.dp))
                GroupedCard {
                    SettingsRow(tr("添加 SSH 主机"), icon = Icons.Outlined.Dns, onClick = onAdd)
                    GroupDivider()
                    SettingsRow(tr("同步主机"), icon = Icons.Outlined.CloudSync, onClick = onSync)
                }
                SupportingText(tr("终端外观和服务器信任记录保留在当前设备。"))
            }
    }
}

@Composable
internal fun SectionTitle(title: String) {
    Text(
        title,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(start = 16.dp, top = 24.dp, bottom = 8.dp),
    )
}

@Composable
internal fun EmptyContent(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    description: String,
) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(icon, null, Modifier.size(46.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(
            title,
            style = MaterialTheme.typography.titleLarge,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
        Text(
            description,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
    }
}

@Composable
internal fun ListCell(index: Int, count: Int, content: @Composable () -> Unit) {
    Surface(
        Modifier.fillMaxWidth(),
        color = MaterialTheme.colorScheme.surface,
        shape =
            RoundedCornerShape(
                topStart = if (index == 0) 14.dp else 0.dp,
                topEnd = if (index == 0) 14.dp else 0.dp,
                bottomStart = if (index == count - 1) 14.dp else 0.dp,
                bottomEnd = if (index == count - 1) 14.dp else 0.dp,
            ),
    ) {
        Column {
            content()
            if (index < count - 1) GroupDivider()
        }
    }
}

@Composable
internal fun HostCard(
    host: Host,
    onClick: () -> Unit,
    showAuthentication: Boolean = false,
    actions: @Composable RowScope.() -> Unit = {},
) {
    Row(
        Modifier.fillMaxWidth()
            .clickable(onClick = onClick)
            .heightIn(min = 72.dp)
            .padding(start = 16.dp, end = 8.dp, top = 12.dp, bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            if (host.favorite) Icons.Outlined.Star else Icons.Outlined.Dns,
            null,
            Modifier.size(23.dp),
            tint =
                if (host.favorite) androidx.compose.ui.graphics.Color(0xFFFFB340)
                else MaterialTheme.colorScheme.primary,
        )
        Column(
            Modifier.weight(1f).padding(horizontal = 12.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            Text(
                host.title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Medium,
            )
            Text(
                "${host.username}@${host.hostname}:${host.port}",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (showAuthentication)
                Text(
                    if (host.authentication == "password") tr("密码认证") else tr("本机私钥"),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
        }
        actions()
    }
}

@Composable
internal fun HostPage(
    model: AppModel,
    onEdit: (Host) -> Unit,
    onConnect: (Host) -> Unit,
    onDelete: (Host) -> Unit,
) {
    var search by rememberSaveable { mutableStateOf("") }
    var favorites by rememberSaveable { mutableStateOf(false) }
    var group by rememberSaveable { mutableStateOf("") }
    var filters by remember { mutableStateOf(false) }
    val visible =
        model.hosts
            .filter {
                (!favorites || it.favorite) &&
                    (group.isEmpty() || it.group == group) &&
                    (search.isBlank() ||
                        listOf(it.title, it.hostname, it.username, it.group, it.tags).any { field ->
                            field.contains(search, true)
                        })
            }
            .sortedWith(compareByDescending<Host> { it.favorite }.thenBy { it.title.lowercase() })
            .groupBy { it.group }
            .toSortedMap()
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 28.dp),
    ) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextField(
                    search,
                    { search = it },
                    modifier = Modifier.weight(1f),
                    placeholder = {
                        Text(tr("搜索主机、分组或标签"), style = MaterialTheme.typography.bodyMedium)
                    },
                    leadingIcon = { Icon(Icons.Outlined.Search, null, Modifier.size(20.dp)) },
                    trailingIcon = {
                        if (search.isNotEmpty())
                            IconButton(onClick = { search = "" }) {
                                Icon(Icons.Outlined.Close, tr("清除搜索"))
                            }
                    },
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp),
                    colors =
                        TextFieldDefaults.colors(
                            unfocusedContainerColor = MaterialTheme.colorScheme.surfaceVariant,
                            focusedContainerColor = MaterialTheme.colorScheme.surfaceVariant,
                            focusedIndicatorColor = androidx.compose.ui.graphics.Color.Transparent,
                            unfocusedIndicatorColor = androidx.compose.ui.graphics.Color.Transparent,
                        ),
                )
                Box {
                    IconButton(onClick = { filters = true }) {
                        Icon(
                            Icons.Outlined.FilterList,
                            tr("筛选主机"),
                            tint =
                                if (favorites || group.isNotEmpty())
                                    MaterialTheme.colorScheme.primary
                                else MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    DropdownMenu(filters, { filters = false }) {
                        DropdownMenuItem(
                            text = { Text(tr("全部")) },
                            onClick = {
                                favorites = false
                                group = ""
                                filters = false
                            },
                        )
                        DropdownMenuItem(
                            text = { Text(tr("收藏")) },
                            onClick = {
                                favorites = !favorites
                                filters = false
                            },
                        )
                        model.hosts
                            .map { it.group }
                            .filter { it.isNotBlank() }
                            .distinct()
                            .sorted()
                            .forEach { name ->
                                DropdownMenuItem(
                                    text = { Text(name) },
                                    onClick = {
                                        group = name
                                        filters = false
                                    },
                                )
                            }
                    }
                }
            }
        }
        if (visible.isEmpty())
            item {
                Spacer(Modifier.height(24.dp))
                EmptyContent(
                    Icons.Outlined.Dns,
                    if (model.hosts.isEmpty()) tr("添加 SSH 主机") else tr("没有匹配的主机"),
                    if (model.hosts.isEmpty()) tr("连接你的服务器。可在设置中启用 SSH 保险库同步。")
                    else tr("尝试其他关键词或清除筛选。"),
                )
            }
        visible.forEach { (name, hosts) ->
            item { SectionTitle(name.ifEmpty { tr("主机") }) }
            itemsIndexed(hosts, key = { _, host -> host.id }) { index, host ->
                var menu by remember { mutableStateOf(false) }
                ListCell(index, hosts.size) {
                    HostCard(host, onClick = { onConnect(host) }, showAuthentication = true) {
                        Box {
                            IconButton(onClick = { menu = true }) {
                                Icon(
                                    Icons.Outlined.MoreHoriz,
                                    tr("主机操作"),
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            DropdownMenu(menu, { menu = false }) {
                                DropdownMenuItem(
                                    text = { Text(tr("编辑主机")) },
                                    onClick = {
                                        menu = false
                                        onEdit(host)
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text(if (host.favorite) tr("取消收藏") else tr("收藏")) },
                                    onClick = {
                                        menu = false
                                        model.favorite(host)
                                    },
                                )
                                DropdownMenuItem(
                                    text = {
                                        Text(tr("删除"), color = MaterialTheme.colorScheme.error)
                                    },
                                    onClick = {
                                        menu = false
                                        onDelete(host)
                                    },
                                )
                            }
                        }
                    }
                }
            }
        }
        if (model.hosts.isNotEmpty()) item { SupportingText(tr("点按主机开始连接；右侧菜单可编辑、收藏或删除。")) }
    }
}

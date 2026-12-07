@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package io.mamahuhu.ion.android

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp

@Composable
internal fun SelectionContainerText(text: String) {
    androidx.compose.foundation.text.selection.SelectionContainer {
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }
}

internal fun readLimited(input: java.io.InputStream, maximum: Int): ByteArray {
    val output = java.io.ByteArrayOutputStream()
    val chunk = ByteArray(16384)
    while (true) {
        val count = input.read(chunk)
        if (count < 0) break
        require(output.size().toLong() + count <= maximum) { tr("文件超出大小限制") }
        output.write(chunk, 0, count)
    }
    return output.toByteArray()
}

@Composable
internal fun GroupedCard(content: @Composable ColumnScope.() -> Unit) {
    Surface(
        Modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surface,
    ) {
        Column(content = content)
    }
}

@Composable
internal fun GroupDivider() {
    HorizontalDivider(
        Modifier.padding(start = 16.dp),
        thickness = 0.5.dp,
        color = MaterialTheme.colorScheme.outlineVariant,
    )
}

@Composable
internal fun SupportingText(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        modifier.padding(horizontal = 16.dp, vertical = 8.dp),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
internal fun SettingsRow(
    title: String,
    subtitle: String? = null,
    icon: androidx.compose.ui.graphics.vector.ImageVector? = null,
    onClick: (() -> Unit)? = null,
    enabled: Boolean = true,
    trailing: (@Composable () -> Unit)? = null,
) {
    val color =
        if (enabled) MaterialTheme.colorScheme.onSurface
        else MaterialTheme.colorScheme.onSurfaceVariant
    Row(
        Modifier.fillMaxWidth()
            .then(
                if (onClick != null) Modifier.clickable(enabled = enabled, onClick = onClick)
                else Modifier
            )
            .heightIn(min = 54.dp)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (icon != null)
            Icon(icon, null, Modifier.size(22.dp), tint = MaterialTheme.colorScheme.primary)
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = color)
            if (!subtitle.isNullOrBlank())
                Text(
                    subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(top = 3.dp),
                )
        }
        if (trailing != null) trailing()
        else if (onClick != null)
            Icon(
                androidx.compose.material.icons.Icons.Outlined.ChevronRight,
                null,
                Modifier.size(18.dp),
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun IonSubpage(
    title: String,
    onDismiss: () -> Unit,
    actions: @Composable RowScope.() -> Unit = {},
    content: @Composable (PaddingValues) -> Unit,
) {
    androidx.compose.ui.window.Dialog(
        onDismissRequest = onDismiss,
        properties =
            androidx.compose.ui.window.DialogProperties(
                usePlatformDefaultWidth = false,
                decorFitsSystemWindows = false,
                securePolicy = androidx.compose.ui.window.SecureFlagPolicy.SecureOn,
            ),
    ) {
        val activity = LocalIonActivity.current
        Scaffold(
            modifier = Modifier.trackIonActivity(activity),
            containerColor = MaterialTheme.colorScheme.background,
            topBar = {
                TopAppBar(
                    title = { Text(title) },
                    navigationIcon = {
                        IconButton(onClick = onDismiss) {
                            Icon(
                                androidx.compose.material.icons.Icons.AutoMirrored.Outlined
                                    .ArrowBack,
                                tr("返回"),
                            )
                        }
                    },
                    actions = actions,
                    colors =
                        TopAppBarDefaults.topAppBarColors(
                            containerColor = MaterialTheme.colorScheme.background
                        ),
                )
            },
            content = content,
        )
    }
}

@Composable
internal fun ChoiceMenu(
    value: String,
    choices: List<Pair<String, String>>,
    onChange: (String) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { expanded = true }) {
            Text(choices.firstOrNull { it.first == value }?.second ?: value)
            Icon(
                androidx.compose.material.icons.Icons.Outlined.UnfoldMore,
                null,
                Modifier.size(18.dp),
            )
        }
        DropdownMenu(expanded, { expanded = false }) {
            choices.forEach { (id, title) ->
                DropdownMenuItem(
                    text = { Text(title) },
                    onClick = {
                        expanded = false
                        onChange(id)
                    },
                )
            }
        }
    }
}

internal val LocalIonActivity = androidx.compose.runtime.staticCompositionLocalOf<() -> Unit> { {} }

internal fun Modifier.trackIonActivity(activity: () -> Unit): Modifier =
    this.onPreviewKeyEvent {
            activity()
            false
        }
        .pointerInput(activity) {
            awaitPointerEventScope {
                while (true) {
                    val event =
                        awaitPointerEvent(
                            androidx.compose.ui.input.pointer.PointerEventPass.Initial
                        )
                    if (event.changes.any { it.pressed }) activity()
                }
            }
        }

package io.mamahuhu.ion.android

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Shared Ion visual hierarchy, with Android typography, touch targets and controls. */
@Composable
internal fun IonTheme(dark: Boolean, content: @Composable () -> Unit) {
    val colors =
        if (dark)
            darkColorScheme(
                primary = Color(0xFF0A84FF),
                onPrimary = Color.White,
                primaryContainer = Color(0xFF102A43),
                onPrimaryContainer = Color(0xFF83BEFF),
                background = Color(0xFF000000),
                onBackground = Color(0xFFF2F2F7),
                surface = Color(0xFF1C1C1E),
                onSurface = Color(0xFFF2F2F7),
                surfaceVariant = Color(0xFF2C2C2E),
                onSurfaceVariant = Color(0xFF98989F),
                surfaceContainer = Color(0xFF1C1C1E),
                surfaceContainerLow = Color(0xFF1C1C1E),
                surfaceContainerHigh = Color(0xFF2C2C2E),
                surfaceTint = Color.Transparent,
                outline = Color(0xFF48484A),
                outlineVariant = Color(0xFF38383A),
            )
        else
            lightColorScheme(
                primary = Color(0xFF007AFF),
                onPrimary = Color.White,
                primaryContainer = Color(0xFFE8F2FF),
                onPrimaryContainer = Color(0xFF0066D6),
                background = Color(0xFFF2F2F7),
                onBackground = Color(0xFF1C1C1E),
                surface = Color.White,
                onSurface = Color(0xFF1C1C1E),
                surfaceVariant = Color(0xFFE5E5EA),
                onSurfaceVariant = Color(0xFF6C6C70),
                surfaceContainer = Color.White,
                surfaceContainerLow = Color.White,
                surfaceContainerHigh = Color(0xFFF2F2F7),
                surfaceTint = Color.Transparent,
                outline = Color(0xFFC6C6C8),
                outlineVariant = Color(0xFFE5E5EA),
            )
    val base = Typography()
    MaterialTheme(
        colorScheme = colors,
        shapes =
            Shapes(
                small = RoundedCornerShape(10.dp),
                medium = RoundedCornerShape(14.dp),
                large = RoundedCornerShape(18.dp),
            ),
        typography =
            base.copy(
                headlineLarge =
                    base.headlineLarge.copy(
                        fontSize = 32.sp,
                        lineHeight = 38.sp,
                        fontWeight = FontWeight.Bold,
                    ),
                titleLarge =
                    base.titleLarge.copy(
                        fontSize = 22.sp,
                        lineHeight = 28.sp,
                        fontWeight = FontWeight.SemiBold,
                    ),
                titleMedium =
                    base.titleMedium.copy(
                        fontSize = 17.sp,
                        lineHeight = 23.sp,
                        fontWeight = FontWeight.Medium,
                    ),
                bodyLarge = base.bodyLarge.copy(fontSize = 16.sp, lineHeight = 23.sp),
                bodyMedium = base.bodyMedium.copy(fontSize = 14.sp, lineHeight = 20.sp),
            ),
        content = content,
    )
}

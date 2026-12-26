package local.aurafall.phone

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

/** The colours of the logo, as on the Mac. */
private val Coral = Color(0xFFFF8A5C)
private val Ember = Color(0xFFC23E08)   // a little darker than on the Mac, so white text on it is easy to read

private val Light = lightColorScheme(
    primary = Ember, onPrimary = Color.White, primaryContainer = Color(0xFFFFE3D6), onPrimaryContainer = Color(0xFF571A00),
    secondaryContainer = Color(0xFFF6E9E2), onSecondaryContainer = Color(0xFF3B2A22),
    background = Color(0xFFFFFAF7), onBackground = Color(0xFF241A16), surface = Color(0xFFFFFAF7), onSurface = Color(0xFF241A16),
    onSurfaceVariant = Color(0xFF6B5A52), surfaceContainer = Color(0xFFF8EEE9), surfaceContainerHigh = Color(0xFFF3E7E1),
    surfaceContainerHighest = Color(0xFFEFE1DA), outline = Color(0xFF8C7A71), outlineVariant = Color(0xFFE5D5CD),
)
private val Dark = darkColorScheme(
    primary = Coral, onPrimary = Color(0xFF3A1100), primaryContainer = Color(0xFF55230F), onPrimaryContainer = Color(0xFFFFDCCC),
    secondaryContainer = Color(0xFF3A2C26), onSecondaryContainer = Color(0xFFF6DFD5),
    background = Color(0xFF161110), onBackground = Color(0xFFF1E4DE), surface = Color(0xFF161110), onSurface = Color(0xFFF1E4DE),
    onSurfaceVariant = Color(0xFFBCA9A0), surfaceContainer = Color(0xFF221B18), surfaceContainerHigh = Color(0xFF2B2320),
    surfaceContainerHighest = Color(0xFF362D29), outline = Color(0xFF94827A), outlineVariant = Color(0xFF453833),
)

@Composable
fun AurafallTheme(content: @Composable () -> Unit) =
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) Dark else Light, content = content)

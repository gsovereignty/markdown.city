package city.markdown

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import city.markdown.core.AndroidSQLiteStore
import city.markdown.ui.AppRoot
import city.markdown.ui.AppViewModel

// Dark palette matching the macOS app's dark system appearance: #1E1E1E window/text
// background, #282828 secondary panels, #464646 selection, #F7821B orange accent.
private val OsxDarkColors = darkColorScheme(
    primary = Color(0xFFF7821B),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFF3F2D1E),
    onPrimaryContainer = Color(0xFFDDDDDD),
    secondary = Color(0xFF98989D),
    onSecondary = Color(0xFF1E1E1E),
    secondaryContainer = Color(0xFF464646),
    onSecondaryContainer = Color(0xFFDDDDDD),
    tertiary = Color(0xFF419CFF),
    onTertiary = Color(0xFF1E1E1E),
    tertiaryContainer = Color(0xFF233C55),
    onTertiaryContainer = Color(0xFFD6E8FF),
    background = Color(0xFF1E1E1E),
    onBackground = Color(0xFFDDDDDD),
    surface = Color(0xFF1E1E1E),
    onSurface = Color(0xFFDDDDDD),
    surfaceVariant = Color(0xFF282828),
    onSurfaceVariant = Color(0xFF9A9A9A),
    surfaceTint = Color(0xFF1E1E1E),
    inverseSurface = Color(0xFFE0E0E0),
    inverseOnSurface = Color(0xFF1E1E1E),
    inversePrimary = Color(0xFFC96003),
    error = Color(0xFFFF4245),
    onError = Color(0xFFFFFFFF),
    errorContainer = Color(0xFF5C1A1B),
    onErrorContainer = Color(0xFFFFDAD6),
    outline = Color(0xFF565656),
    outlineVariant = Color(0xFF353535),
    scrim = Color(0xFF000000),
    surfaceBright = Color(0xFF3A3A3A),
    surfaceContainer = Color(0xFF222222),
    surfaceContainerHigh = Color(0xFF282828),
    surfaceContainerHighest = Color(0xFF2C2C2C),
    surfaceContainerLow = Color(0xFF1E1E1E),
    surfaceContainerLowest = Color(0xFF1A1A1A),
    surfaceDim = Color(0xFF1A1A1A),
)

// Light counterpart for light mode and e-ink readers: white surfaces, dark ink,
// muted gray panels, and a darker orange accent for contrast on white.
private val OsxLightColors = lightColorScheme(
    primary = Color(0xFFB45309),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFFFE2CC),
    onPrimaryContainer = Color(0xFF3F1D00),
    secondary = Color(0xFF5F5F5F),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFE5E5E5),
    onSecondaryContainer = Color(0xFF1E1E1E),
    tertiary = Color(0xFF0A66C2),
    onTertiary = Color(0xFFFFFFFF),
    tertiaryContainer = Color(0xFFD6E8FF),
    onTertiaryContainer = Color(0xFF001B3D),
    background = Color(0xFFFFFFFF),
    onBackground = Color(0xFF1E1E1E),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF1E1E1E),
    surfaceVariant = Color(0xFFF2F2F2),
    onSurfaceVariant = Color(0xFF5A5A5A),
    surfaceTint = Color(0xFFFFFFFF),
    inverseSurface = Color(0xFF303030),
    inverseOnSurface = Color(0xFFF2F2F2),
    inversePrimary = Color(0xFFF7821B),
    error = Color(0xFFBA1A1A),
    onError = Color(0xFFFFFFFF),
    errorContainer = Color(0xFFFFDAD6),
    onErrorContainer = Color(0xFF410002),
    outline = Color(0xFF8A8A8A),
    outlineVariant = Color(0xFFD8D8D8),
    scrim = Color(0xFF000000),
    surfaceBright = Color(0xFFFFFFFF),
    surfaceContainer = Color(0xFFF7F7F7),
    surfaceContainerHigh = Color(0xFFF2F2F2),
    surfaceContainerHighest = Color(0xFFECECEC),
    surfaceContainerLow = Color(0xFFFAFAFA),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceDim = Color(0xFFE0E0E0),
)

@Composable
fun MarkdownCityTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (isSystemInDarkTheme()) OsxDarkColors else OsxLightColors,
        content = content,
    )
}

class MainActivity : ComponentActivity() {
    // ViewModel survives configuration changes (rotation, font scale) so the open screen and any
    // unsaved draft are not lost.
    private val vm: AppViewModel by viewModels {
        object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T {
                return AppViewModel(AndroidSQLiteStore(applicationContext, "markdowncity.sqlite")) as T
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MarkdownCityTheme {
                AppRoot(vm)
            }
        }
    }
}

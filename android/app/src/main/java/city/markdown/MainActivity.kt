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

private val LightColors = lightColorScheme(
    primary = Color(0xFF1F4E79),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFD3E4F5),
    onPrimaryContainer = Color(0xFF0B2540),
    secondary = Color(0xFF4A6572),
    background = Color(0xFFF7F8FA),
    surface = Color.White,
    surfaceVariant = Color(0xFFE8ECF1),
)

private val DarkColors = darkColorScheme(
    primary = Color(0xFF9CC7F0),
    onPrimary = Color(0xFF0B2540),
    primaryContainer = Color(0xFF2A4A68),
    onPrimaryContainer = Color(0xFFD3E4F5),
)

@Composable
fun MarkdownCityTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) DarkColors else LightColors, content = content)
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

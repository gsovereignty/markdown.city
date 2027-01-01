package city.markdown

import android.graphics.Color as AndroidColor
import android.graphics.drawable.ColorDrawable
import android.os.Bundle
import android.view.Window
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.core.view.WindowCompat
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import city.markdown.core.AndroidSQLiteStore
import city.markdown.core.AppUpdater
import city.markdown.ui.AppRoot
import city.markdown.ui.AppViewModel
import city.markdown.ui.DisplayPrefs
import city.markdown.ui.EinkColors
import city.markdown.ui.EinkModeProvider
import city.markdown.ui.OsxDarkModeColors
import city.markdown.ui.OsxLightModeColors

@Composable
fun MarkdownCityTheme(eink: Boolean, content: @Composable () -> Unit) {
    if (eink) {
        MaterialTheme(colorScheme = EinkColors) {
            EinkModeProvider(content = content)
        }
    } else {
        MaterialTheme(colorScheme = if (isSystemInDarkTheme()) OsxDarkModeColors else OsxLightModeColors, content = content)
    }
}

/** Keeps system bar icon contrast and the window background aligned with the active palette
 *  under edge-to-edge drawing. System bars are transparent over app content; in e-ink mode the
 *  window stays white with dark icons even when the system is in dark mode (black-on-white is
 *  the readable default for reflective displays). */
private fun applySystemBars(window: Window, eink: Boolean, dark: Boolean) {
    val bg = if (eink) {
        AndroidColor.WHITE
    } else if (dark) {
        AndroidColor.parseColor("#1E1E1E")
    } else {
        AndroidColor.WHITE
    }
    window.setBackgroundDrawable(ColorDrawable(bg))
    val controller = WindowCompat.getInsetsController(window, window.decorView)
    val lightIcons = !dark || eink
    controller.isAppearanceLightStatusBars = lightIcons
    controller.isAppearanceLightNavigationBars = lightIcons
}

class MainActivity : ComponentActivity() {
    // ViewModel survives configuration changes (rotation, font scale) so the open screen and any
    // unsaved draft are not lost.
    private val vm: AppViewModel by viewModels {
        object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T {
                return AppViewModel(
                    AndroidSQLiteStore(applicationContext, "markdowncity.sqlite"),
                    DisplayPrefs(applicationContext),
                    AppUpdater(applicationContext),
                ) as T
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Draw edge-to-edge; Scaffold/EinkScreen and IME padding handle system bar insets.
        enableEdgeToEdge()
        if (vm.einkActive) {
            // Avoid a dark window flash in e-ink mode when the system is in night mode.
            window.setBackgroundDrawable(ColorDrawable(AndroidColor.WHITE))
        }
        setContent {
            val eink = vm.einkActive
            val dark = !eink && isSystemInDarkTheme()
            SideEffect { applySystemBars(window, eink, dark) }
            MarkdownCityTheme(eink) {
                AppRoot(vm)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        vm.onAppResumed()
    }
}

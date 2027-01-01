package city.markdown.ui

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.IndicationNodeFactory
import androidx.compose.foundation.LocalOverscrollFactory
import androidx.compose.foundation.OverscrollEffect
import androidx.compose.foundation.OverscrollFactory
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.FlingBehavior
import androidx.compose.foundation.gestures.ScrollScope
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LocalRippleConfiguration
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalCursorBlinkEnabled
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

/** Display mode chosen by the user. AUTO uses hardware e-ink detection; the other modes force
 *  e-ink or the regular phone layout regardless of the device. */
enum class DisplayMode(val key: String, val label: String) {
    AUTO("auto", "Auto"),
    EINK("eink", "E-ink"),
    STANDARD("standard", "Standard");

    companion object {
        fun fromKey(key: String?): DisplayMode = entries.firstOrNull { it.key == key } ?: AUTO
    }
}

/** Bounds and steps for the e-ink reading display controls. */
object ReaderPrefsLimits {
    const val MIN_TEXT_SIZE = 14
    const val MAX_TEXT_SIZE = 32
    const val TEXT_SIZE_STEP = 2
    const val DEFAULT_TEXT_SIZE = 20

    const val MIN_LINE_SPACING_TENTHS = 12
    const val MAX_LINE_SPACING_TENTHS = 22
    const val LINE_SPACING_STEP_TENTHS = 1
    const val DEFAULT_LINE_SPACING_TENTHS = 15

    const val MIN_MARGIN = 8
    const val MAX_MARGIN = 40
    const val MARGIN_STEP = 8
    const val DEFAULT_MARGIN = 16

    fun clampTextSize(value: Int): Int = value.coerceIn(MIN_TEXT_SIZE, MAX_TEXT_SIZE)
    fun clampLineSpacingTenths(value: Int): Int = value.coerceIn(MIN_LINE_SPACING_TENTHS, MAX_LINE_SPACING_TENTHS)
    fun clampMargin(value: Int): Int = value.coerceIn(MIN_MARGIN, MAX_MARGIN)

    fun adjustedTextSize(current: Int, deltaSteps: Int): Int =
        clampTextSize(current + deltaSteps * TEXT_SIZE_STEP)

    fun adjustedLineSpacingTenths(current: Int, deltaSteps: Int): Int =
        clampLineSpacingTenths(current + deltaSteps * LINE_SPACING_STEP_TENTHS)

    fun adjustedMargin(current: Int, deltaSteps: Int): Int =
        clampMargin(current + deltaSteps * MARGIN_STEP)
}

/** SharedPreferences-backed display preferences (display mode and e-ink reading controls). */
class DisplayPrefs(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences("markdowncity_display", Context.MODE_PRIVATE)

    var displayMode: DisplayMode
        get() = DisplayMode.fromKey(prefs.getString(KEY_MODE, DisplayMode.AUTO.key))
        set(value) { prefs.edit().putString(KEY_MODE, value.key).apply() }

    var readerTextSize: Int
        get() = ReaderPrefsLimits.clampTextSize(prefs.getInt(KEY_TEXT_SIZE, ReaderPrefsLimits.DEFAULT_TEXT_SIZE))
        set(value) { prefs.edit().putInt(KEY_TEXT_SIZE, ReaderPrefsLimits.clampTextSize(value)).apply() }

    var readerLineSpacingTenths: Int
        get() = ReaderPrefsLimits.clampLineSpacingTenths(
            prefs.getInt(KEY_LINE_SPACING, ReaderPrefsLimits.DEFAULT_LINE_SPACING_TENTHS)
        )
        set(value) {
            prefs.edit().putInt(KEY_LINE_SPACING, ReaderPrefsLimits.clampLineSpacingTenths(value)).apply()
        }

    var readerMargin: Int
        get() = ReaderPrefsLimits.clampMargin(prefs.getInt(KEY_MARGIN, ReaderPrefsLimits.DEFAULT_MARGIN))
        set(value) { prefs.edit().putInt(KEY_MARGIN, ReaderPrefsLimits.clampMargin(value)).apply() }

    private companion object {
        const val KEY_MODE = "display_mode"
        const val KEY_TEXT_SIZE = "reader_text_size"
        const val KEY_LINE_SPACING = "reader_line_spacing_tenths"
        const val KEY_MARGIN = "reader_margin"
    }
}

/** Hardware profile detection for e-ink readers. Kept pure so it can be unit-tested. */
object EinkDetector {
    private val VENDOR_MARKERS = listOf(
        "onyx", "boox", "boyue", "likebook", "remarkable", "re-markable", "kobo", "pocketbook",
        "supernote", "bigme", "dasung", "mudita", "moaan", "inkpalm",
    )
    private val HISENSE_EINK_MODEL = Regex("^(A5|A6|A7|A9|TOUCH|HI READER|READER).*", RegexOption.IGNORE_CASE)

    fun isEinkDevice(
        manufacturer: String?,
        brand: String?,
        model: String?,
        device: String?,
        product: String?,
        hardware: String? = null,
    ): Boolean {
        val fields = listOf(manufacturer, brand, model, device, product, hardware)
            .map { it.orEmpty().lowercase() }
        if (VENDOR_MARKERS.any { marker -> fields.any { it.contains(marker) } }) return true
        if (fields.any { it.contains("eink") || it.contains("e-ink") || it.contains("epd") }) return true
        val vendors = listOf(manufacturer, brand).map { it.orEmpty().lowercase() }
        if (vendors.any { it.contains("hisense") } && HISENSE_EINK_MODEL.matches(model.orEmpty().trim())) return true
        return false
    }

    fun autoDetect(): Boolean = isEinkDevice(
        Build.MANUFACTURER, Build.BRAND, Build.MODEL, Build.DEVICE, Build.PRODUCT, Build.HARDWARE,
    )

    fun detectedDeviceLabel(): String =
        listOfNotNull(
            Build.MANUFACTURER?.trim()?.takeIf { it.isNotEmpty() },
            Build.MODEL?.trim()?.takeIf { it.isNotEmpty() },
        ).joinToString(" ").ifBlank { "this device" }
}

/** True while the app is rendering its e-ink mode. */
val LocalEinkMode = staticCompositionLocalOf { false }

/** Pure black-and-white Material palette used in e-ink mode. No grays, color, or alpha fills:
 *  hierarchy comes from black text on white, weight, size, spacing, and 1-2 dp black borders. */
val EinkColors = lightColorScheme(
    primary = Color.Black,
    onPrimary = Color.White,
    primaryContainer = Color.White,
    onPrimaryContainer = Color.Black,
    secondary = Color.Black,
    onSecondary = Color.White,
    secondaryContainer = Color.White,
    onSecondaryContainer = Color.Black,
    tertiary = Color.Black,
    onTertiary = Color.White,
    tertiaryContainer = Color.White,
    onTertiaryContainer = Color.Black,
    background = Color.White,
    onBackground = Color.Black,
    surface = Color.White,
    onSurface = Color.Black,
    surfaceVariant = Color.White,
    onSurfaceVariant = Color.Black,
    surfaceTint = Color.White,
    inverseSurface = Color.Black,
    inverseOnSurface = Color.White,
    inversePrimary = Color.White,
    error = Color.Black,
    onError = Color.White,
    errorContainer = Color.White,
    onErrorContainer = Color.Black,
    outline = Color.Black,
    outlineVariant = Color.Black,
    scrim = Color.Black,
    surfaceBright = Color.White,
    surfaceContainer = Color.White,
    surfaceContainerHigh = Color.White,
    surfaceContainerHighest = Color.White,
    surfaceContainerLow = Color.White,
    surfaceContainerLowest = Color.White,
    surfaceDim = Color.White,
)

/** UMD dark palette for regular phone/desktop-like dark system mode. */
val OsxDarkModeColors = darkColorScheme(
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

/** Light counterpart for standard light mode (non e-ink): white surfaces, dark ink,
 *  muted gray panels, and a darker orange accent for contrast on white. */
val OsxLightModeColors = lightColorScheme(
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

/** No-op ripple so e-ink mode never flashes or animates on touch. */
object NoIndication : IndicationNodeFactory {
    override fun create(interactionSource: InteractionSource): androidx.compose.ui.node.DelegatableNode = NoIndicationNode()
    override fun hashCode(): Int = 0xE1E0
    override fun equals(other: Any?): Boolean = other === this
}

private class NoIndicationNode : androidx.compose.ui.Modifier.Node()

/** No-op fling so lists and settings scroll only while the finger is down (no kinetic scroll). */
object NoFlingBehavior : FlingBehavior {
    override suspend fun ScrollScope.performFling(initialVelocity: Float): Float = 0f
}

/** No-op overscroll effect so drags at the edge never stretch, glow, or bounce. */
@OptIn(ExperimentalFoundationApi::class)
object NoOverscrollFactory : OverscrollFactory {
    override fun createOverscrollEffect(): OverscrollEffect = NoOverscrollEffect
    override fun hashCode(): Int = 0xE1E1
    override fun equals(other: Any?): Boolean = other === this
}

@OptIn(ExperimentalFoundationApi::class)
private object NoOverscrollEffect : OverscrollEffect {
    override val isInProgress: Boolean = false
    override fun applyToScroll(
        delta: androidx.compose.ui.geometry.Offset,
        source: androidx.compose.ui.input.nestedscroll.NestedScrollSource,
        performScroll: (androidx.compose.ui.geometry.Offset) -> androidx.compose.ui.geometry.Offset,
    ): androidx.compose.ui.geometry.Offset = performScroll(delta)

    override suspend fun applyToFling(
        velocity: androidx.compose.ui.unit.Velocity,
        performFling: suspend (androidx.compose.ui.unit.Velocity) -> androidx.compose.ui.unit.Velocity,
    ) {
        performFling(velocity)
    }
}

/** Wraps content in the e-ink composition locals: no ripples, no caret blink, no overscroll,
 *  and no kinetic fling. */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalComposeUiApi::class, ExperimentalFoundationApi::class)
@Composable
fun EinkModeProvider(content: @Composable () -> Unit) {
    CompositionLocalProvider(
        LocalEinkMode provides true,
        androidx.compose.foundation.LocalIndication provides NoIndication,
        LocalRippleConfiguration provides null,
        LocalCursorBlinkEnabled provides false,
        LocalOverscrollFactory provides NoOverscrollFactory,
        content = content,
    )
}

/** Full-screen e-ink screen with white background and system/cutout/IME insets respected. */
@Composable
fun EinkScreen(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier = modifier
            .fillMaxSize()
            .background(Color.White)
            .safeDrawingPadding(),
        content = content,
    )
}

/** Static header used on e-ink screens: visible Back/Close control, title, optional action row.
 *  Action buttons wrap onto additional rows at large text scales. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun EinkTopBar(
    title: String,
    modifier: Modifier = Modifier,
    navigation: (@Composable () -> Unit)? = null,
    actions: (@Composable () -> Unit)? = null,
) {
    Column(modifier.fillMaxWidth().background(Color.White)) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (navigation != null) {
                navigation()
                Spacer(Modifier.width(8.dp))
            }
            Text(
                title,
                fontSize = 20.sp,
                lineHeight = 26.sp,
                fontWeight = FontWeight.Bold,
                color = Color.Black,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
        }
        if (actions != null) {
            FlowRow(
                modifier = Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, bottom = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                actions()
            }
        }
        HorizontalDivider(color = Color.Black, thickness = 1.dp)
    }
}

/** High-contrast e-ink button. Selected/primary controls use a solid black fill with white
 *  text; secondary controls are white with a 2 dp black outline. Disabled controls keep black
 *  text on white with a thinner 1 dp outline (no alpha). Minimum touch target is 48 dp. */
@Composable
fun EinkButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    primary: Boolean = false,
    enabled: Boolean = true,
) {
    val shape = RoundedCornerShape(6.dp)
    val filled = primary && enabled
    val borderWidth: Dp = if (enabled) 2.dp else 1.dp
    val weight = if (filled || !enabled) FontWeight.Bold else FontWeight.Medium
    Box(
        modifier = modifier
            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
            .background(if (filled) Color.Black else Color.White, shape)
            .border(borderWidth, Color.Black, shape)
            .clickable(
                enabled = enabled,
                indication = null,
                interactionSource = remember { MutableInteractionSource() },
                onClick = onClick,
            )
            .padding(horizontal = 12.dp, vertical = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            color = if (filled) Color.White else Color.Black,
            fontSize = 15.sp,
            lineHeight = 20.sp,
            fontWeight = weight,
            textAlign = TextAlign.Center,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Static e-ink text field: white fill, 2 dp black border, black text, visible label and
 *  placeholder, no ripple, and no blinking caret (via LocalCursorBlinkEnabled). */
@Composable
fun EinkTextField(
    value: String,
    onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    label: String? = null,
    placeholder: String? = null,
    singleLine: Boolean = true,
    textStyle: TextStyle = TextStyle(fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.Medium),
    modifierForField: Modifier = Modifier,
    minHeight: Dp = 48.dp,
) {
    val shape = RoundedCornerShape(6.dp)
    Column(modifier) {
        if (label != null) {
            Text(
                label,
                fontSize = 14.sp,
                lineHeight = 19.sp,
                fontWeight = FontWeight.Bold,
                color = Color.Black,
                modifier = Modifier.padding(bottom = 4.dp),
            )
        }
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            modifier = modifierForField
                .fillMaxWidth()
                .defaultMinSize(minHeight = minHeight)
                .background(Color.White, shape)
                .border(2.dp, Color.Black, shape)
                .padding(horizontal = 12.dp, vertical = 10.dp),
            textStyle = textStyle.copy(color = Color.Black),
            singleLine = singleLine,
            cursorBrush = SolidColor(Color.Black),
            decorationBox = { inner ->
                Box(
                    modifier = Modifier.fillMaxWidth(),
                    contentAlignment = if (singleLine) Alignment.CenterStart else Alignment.TopStart,
                ) {
                    if (value.isEmpty() && placeholder != null) {
                        Text(
                            placeholder,
                            color = Color.Black,
                            fontSize = textStyle.fontSize,
                            lineHeight = textStyle.lineHeight,
                            fontWeight = FontWeight.Normal,
                            fontStyle = androidx.compose.ui.text.font.FontStyle.Italic,
                        )
                    }
                    inner()
                }
            },
        )
    }
}

/** One action on a static e-ink dialog screen. */
data class EinkDialogAction(
    val label: String,
    val onClick: () -> Unit,
    val primary: Boolean = false,
    val enabled: Boolean = true,
    val testTag: String? = null,
)

/** Full-screen static e-ink confirmation dialog: high-contrast bordered panel, stacked large
 *  labelled actions, no fade/scale animation, dismissible via visible Cancel and system Back. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun EinkDialogScreen(
    title: String,
    message: String,
    onBack: (() -> Unit)?,
    actions: List<EinkDialogAction>,
    extraContent: (@Composable ColumnScope.() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    androidx.activity.compose.BackHandler(enabled = onBack != null) { onBack?.invoke() }
    EinkScreen(modifier = modifier) {
        Column(
            Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
        ) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .background(Color.White, RoundedCornerShape(6.dp))
                    .border(2.dp, Color.Black, RoundedCornerShape(6.dp))
                    .padding(16.dp),
            ) {
                Text(title, fontSize = 20.sp, lineHeight = 26.sp, fontWeight = FontWeight.Bold, color = Color.Black)
                if (message.isNotEmpty()) {
                    Spacer(Modifier.height(10.dp))
                    Text(message, fontSize = 16.sp, lineHeight = 23.sp, fontWeight = FontWeight.Medium, color = Color.Black)
                }
                if (extraContent != null) {
                    Spacer(Modifier.height(10.dp))
                    extraContent()
                }
                Spacer(Modifier.height(16.dp))
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    actions.forEach { action ->
                        EinkButton(
                            text = action.label,
                            onClick = action.onClick,
                            enabled = action.enabled,
                            primary = action.primary,
                            modifier = Modifier.fillMaxWidth().then(
                                if (action.testTag != null) Modifier.testTag(action.testTag) else Modifier
                            ),
                        )
                    }
                }
            }
        }
    }
}

/** Mutable hook used by hardware page-key handlers to invoke the current page turn actions
 *  without restarting the key listener whenever pagination recomposes. */
class EinkPageKeyHandle {
    var prev: (() -> Unit)? = null
    var next: (() -> Unit)? = null
}

/** Maps hardware page-turn keys and remotes to a page direction: +1 next, -1 previous, 0 none. */
fun einkPageKeyDirection(event: KeyEvent, includeSpace: Boolean = true): Int {
    if (event.type != KeyEventType.KeyDown) return 0
    return when (event.key) {
        Key.PageDown, Key.DirectionRight, Key.DirectionDown, Key.VolumeDown -> 1
        Key.PageUp, Key.DirectionLeft, Key.DirectionUp, Key.VolumeUp -> -1
        Key.Spacebar -> if (includeSpace) 1 else 0
        else -> 0
    }
}

/** Inserts zero-width spaces into long unbroken tokens (keys/hex) so they wrap at 200% text
 *  without horizontal scrolling or clipping. */
fun wrapLongToken(token: String, chunk: Int = 8): String {
    if (token.length <= chunk) return token
    val sb = StringBuilder(token.length + token.length / chunk)
    var i = 0
    while (i < token.length) {
        if (i > 0) sb.append('\u200B')
        sb.append(token, i, minOf(i + chunk, token.length))
        i += chunk
    }
    return sb.toString()
}

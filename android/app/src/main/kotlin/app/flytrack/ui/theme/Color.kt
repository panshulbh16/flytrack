package app.flytrack.ui.theme

import androidx.compose.material3.ColorScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import app.flytrack.core.model.FlightStatusTone

// "Midnight & Pearl" (docs/UI_LIVELY_SPEC.md section 2.1): warm ivory paper and midnight ink in light, deep
// midnight and ivory in dark, a pearl-silver accent for marks, rules and progress (never small text), and calm,
// muted status hues. No warm metallic accents. Contrast ratios are in the spec.

/** Midnight navy: primary text and the primary button in light. */
internal val Midnight = Color(0xFF1C2433)

/** Warm ivory paper (light background). */
internal val Ivory = Color(0xFFF7F4EE)

/** Deep midnight (dark background). */
internal val MidnightNight = Color(0xFF0E1117)

/** Ivory text in dark. */
internal val IvoryText = Color(0xFFF2EEE6)

/** Pearl silver accent line (route arc, rules, progress fill, icons). Not for small text on ivory (2.7:1). */
internal val PearlLineLight = Color(0xFF8E96A3)
internal val PearlLineDark = Color(0xFFB4BAC4)

/** Pearl highlight: chips, selected rows, progress track, icon tiles. */
internal val PearlHighlightLight = Color(0xFFD9DCE1)
internal val PearlHighlightDark = Color(0xFF3A404C)

/** Tertiary, non-text only (icons, disabled glyphs). */
internal val FaintLight = Color(0xFF8A909A)
internal val FaintDark = Color(0xFF6E7583)

internal val LightColors: ColorScheme = lightColorScheme(
    primary = Midnight,
    onPrimary = Ivory,
    primaryContainer = PearlHighlightLight,
    onPrimaryContainer = Midnight,
    inversePrimary = Color(0xFFE6E8EC),
    secondary = Color(0xFF5B6472),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = PearlHighlightLight,
    onSecondaryContainer = Midnight,
    tertiary = PearlLineLight,
    onTertiary = Midnight,
    tertiaryContainer = Color(0xFFE6EBF2),
    onTertiaryContainer = Color(0xFF40639A),
    error = Color(0xFFA0464C),
    onError = Color(0xFFFFFFFF),
    errorContainer = Color(0xFFF4E7E8),
    onErrorContainer = Color(0xFF7E343A),
    background = Ivory,
    onBackground = Midnight,
    surface = Ivory,
    onSurface = Midnight,
    surfaceVariant = PearlHighlightLight,
    onSurfaceVariant = Color(0xFF5B6472),
    surfaceTint = Midnight,
    inverseSurface = Midnight,
    inverseOnSurface = IvoryText,
    outline = Color(0xFF7F8794),
    outlineVariant = Color(0xFFE4E6EA),
    scrim = MidnightNight.copy(alpha = 0.4f),
    surfaceBright = Color(0xFFFFFFFF),
    surfaceDim = Color(0xFFECE9E2),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFFFFFFF),
    surfaceContainer = Color(0xFFFBF9F5),
    surfaceContainerHigh = PearlHighlightLight,
    surfaceContainerHighest = Color(0xFFCFD3D9),
)

internal val DarkColors: ColorScheme = darkColorScheme(
    primary = Color(0xFFE6E8EC),
    onPrimary = Midnight,
    primaryContainer = PearlHighlightDark,
    onPrimaryContainer = IvoryText,
    inversePrimary = Midnight,
    secondary = Color(0xFFA7ADB8),
    onSecondary = MidnightNight,
    secondaryContainer = PearlHighlightDark,
    onSecondaryContainer = IvoryText,
    tertiary = PearlLineDark,
    onTertiary = MidnightNight,
    tertiaryContainer = Color(0xFF1F2838),
    onTertiaryContainer = Color(0xFF8AA8D6),
    error = Color(0xFFD9848A),
    onError = MidnightNight,
    errorContainer = Color(0xFF30242C),
    onErrorContainer = Color(0xFFF0C9CC),
    background = MidnightNight,
    onBackground = IvoryText,
    surface = MidnightNight,
    onSurface = IvoryText,
    surfaceVariant = PearlHighlightDark,
    onSurfaceVariant = Color(0xFFA7ADB8),
    surfaceTint = Color(0xFFE6E8EC),
    inverseSurface = IvoryText,
    inverseOnSurface = Midnight,
    outline = Color(0xFF666E7C),
    outlineVariant = Color(0xFF2A303C),
    scrim = Color(0x99000000),
    surfaceBright = Color(0xFF262B36),
    surfaceDim = MidnightNight,
    surfaceContainerLowest = MidnightNight,
    surfaceContainerLow = Color(0xFF171B23),
    surfaceContainer = Color(0xFF1F2430),
    surfaceContainerHigh = PearlHighlightDark,
    surfaceContainerHighest = Color(0xFF444B58),
)

/**
 * One flight-status colour family.
 * @property content for a status word or icon directly on the screen background
 * @property container pill/badge background
 * @property onContainer text on [container]; darker than [content] in the light theme so small
 *   pill text reaches WCAG AA contrast, which the brief's raw pairs do not
 * @property outline non-null only for "estimated", which is drawn as an outline instead of a fill
 * @property dot the base hue for dots, rules, icons and the hero's leading rule
 */
@Immutable
data class StatusColor(
    val content: Color,
    val container: Color,
    val onContainer: Color,
    val outline: Color? = null,
    val dot: Color = content,
)

/** The brief's extended flight-status palette. Read it with `FlyTrackTheme.statusColors`. */
@Immutable
data class FlightStatusColors(
    val onTime: StatusColor,
    val delayed: StatusColor,
    val cancelled: StatusColor,
    /** Boarding or in the air. */
    val active: StatusColor,
    /** No live data, schedule only: outline style. */
    val estimated: StatusColor,
    /** Landed or at the gate: midnight on pearl (light), pearl (dark). */
    val landed: StatusColor,
) {
    fun forTone(tone: FlightStatusTone): StatusColor = when (tone) {
        FlightStatusTone.ON_TIME -> onTime
        FlightStatusTone.DELAYED -> delayed
        FlightStatusTone.CANCELLED -> cancelled
        FlightStatusTone.ACTIVE -> active
        FlightStatusTone.ESTIMATED -> estimated
        FlightStatusTone.LANDED -> landed
    }
}

// Status hues: [StatusColor.content] is the per-theme text colour, [StatusColor.container] the 14% (light) / 16% (dark)
// tint precomputed over the surface, [StatusColor.onContainer] the text on it (AA). The base hue for dots and
// rules is [StatusColor.dot].
internal val LightStatusColors = FlightStatusColors(
    onTime = StatusColor(content = Color(0xFF46725E), container = Color(0xFFE8EFEC), onContainer = Color(0xFF46725E), dot = Color(0xFF5E8C76)),
    delayed = StatusColor(content = Color(0xFF855B22), container = Color(0xFFF6EFE4), onContainer = Color(0xFF855B22), dot = Color(0xFFC08A3E)),
    cancelled = StatusColor(content = Color(0xFFA0464C), container = Color(0xFFF4E7E8), onContainer = Color(0xFFA0464C), dot = Color(0xFFB4545A)),
    active = StatusColor(content = Color(0xFF40639A), container = Color(0xFFE6EBF2), onContainer = Color(0xFF40639A), dot = Color(0xFF4A6FA5)),
    estimated = StatusColor(
        content = Color(0xFF5B6472),
        container = Color.Transparent,
        onContainer = Color(0xFF5B6472),
        outline = Color(0xFF7F8794),
        dot = Color(0xFF7F8794),
    ),
    landed = StatusColor(content = Midnight, container = PearlHighlightLight, onContainer = Midnight, dot = Midnight),
)

internal val DarkStatusColors = FlightStatusColors(
    onTime = StatusColor(content = Color(0xFF7FB39A), container = Color(0xFF222D30), onContainer = Color(0xFF7FB39A), dot = Color(0xFF5E8C76)),
    delayed = StatusColor(content = Color(0xFFD9A65E), container = Color(0xFF322D27), onContainer = Color(0xFFD9A65E), dot = Color(0xFFC08A3E)),
    cancelled = StatusColor(content = Color(0xFFD9848A), container = Color(0xFF30242C), onContainer = Color(0xFFD9848A), dot = Color(0xFFB4545A)),
    active = StatusColor(content = Color(0xFF8AA8D6), container = Color(0xFF1F2838), onContainer = Color(0xFF8AA8D6), dot = Color(0xFF4A6FA5)),
    estimated = StatusColor(
        content = Color(0xFFA7ADB8),
        container = Color.Transparent,
        onContainer = Color(0xFFA7ADB8),
        outline = Color(0xFF666E7C),
        dot = Color(0xFF666E7C),
    ),
    landed = StatusColor(content = Color(0xFFE6E8EC), container = PearlHighlightDark, onContainer = Color(0xFFE6E8EC), dot = Color(0xFFE6E8EC)),
)

internal val LocalFlightStatusColors = staticCompositionLocalOf { LightStatusColors }

/**
 * Small caption TEXT (sentence-case section captions): slate in light (5.5:1 on ivory), pearl in dark. The pearl accent
 * line itself is too pale for small text on ivory, so captions use this instead.
 */
internal val LightAccentText = Color(0xFF5B6472)
internal val DarkAccentText = Color(0xFFB4BAC4)

internal val LocalAccentText = staticCompositionLocalOf { LightAccentText }

/** Extra Midnight & Pearl roles that Material's scheme has no slot for. Read them with `FlyTrackTheme.pearl`. */
@Immutable
data class PearlColors(
    /** The pearl-silver accent line: route arc, emphasised rules, progress fill, brand marks, icons. */
    val accentLine: Color,
    /** Pearl highlight: chips, icon tiles, selected rows, progress track. */
    val highlight: Color,
    /** Tertiary for non-text glyphs only. */
    val faint: Color,
    /** Soft shadow colour for cards in light; [Color.Transparent] in dark (surfaces step up instead). */
    val shadow: Color,
    val isDark: Boolean,
)

internal val LightPearl = PearlColors(PearlLineLight, PearlHighlightLight, FaintLight, Midnight, isDark = false)
internal val DarkPearl = PearlColors(PearlLineDark, PearlHighlightDark, FaintDark, Color.Transparent, isDark = true)

internal val LocalPearlColors = staticCompositionLocalOf { LightPearl }

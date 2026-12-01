package app.flytrack.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

// One face: the phone's own system sans (Roboto on most phones). No downloadable or bundled fonts,
// no italics and no letter-spacing. Hierarchy comes only from size and weight. Sizes are in sp, so
// every style follows the user's font-size setting.

/** Tabular numerals: digits share one width, so times and counters do not jitter or misalign. */
private const val TABULAR_NUMERALS = "tnum"

private fun sys(size: Int, lineHeight: Int, weight: FontWeight = FontWeight.Normal) = TextStyle(
    fontFamily = FontFamily.Default,
    fontWeight = weight,
    fontSize = size.sp,
    lineHeight = lineHeight.sp,
    fontFeatureSettings = TABULAR_NUMERALS,
)

internal val FlyTrackTypography = Typography(
    displayLarge = sys(57, 64, FontWeight.Bold),
    displayMedium = sys(45, 52, FontWeight.Bold),
    displaySmall = sys(34, 40, FontWeight.Bold),
    headlineLarge = sys(32, 40, FontWeight.Bold),
    headlineMedium = sys(28, 34, FontWeight.Bold),
    headlineSmall = sys(22, 28, FontWeight.SemiBold),
    titleLarge = sys(20, 26, FontWeight.SemiBold),
    titleMedium = sys(17, 24, FontWeight.SemiBold),
    titleSmall = sys(14, 20, FontWeight.Medium),
    bodyLarge = sys(16, 24),
    bodyMedium = sys(15, 22),
    bodySmall = sys(13, 18),
    labelLarge = sys(15, 20, FontWeight.SemiBold),
    labelMedium = sys(13, 18, FontWeight.SemiBold),
    labelSmall = sys(12, 16, FontWeight.Medium),
)

/** Text styles the app adds on top of the Material type scale. Read them with `FlyTrackTheme.type`. */
@Immutable
data class FlyTrackExtraType(
    /** Departure/arrival times on the detail screen: 38sp semibold, tabular numerals. */
    val numeral: TextStyle,
    /** Smaller times (struck-through old times): 22sp medium, tabular. */
    val numeralSmall: TextStyle,
    /** The key status word on a flight card ("Delayed", "On time"): 22sp semibold. */
    val statusWord: TextStyle,
    /** Status word inside list rows and widgets: 17sp semibold. */
    val statusWordSmall: TextStyle,
    /** Section caption: 13sp semibold, sentence case, no letter-spacing. Same as labelMedium. */
    val caption: TextStyle,
    /** The hero's countdown or gate: 64sp bold, tabular. */
    val numeralHero: TextStyle = sys(64, 68, FontWeight.Bold),
    /** "Belt 7" after landing: 88sp bold, tabular. The loudest thing on screen. */
    val numeralBelt: TextStyle = sys(88, 92, FontWeight.Bold),
    /** Hero departure/arrival times: 30sp semibold, tabular. */
    val numeralL: TextStyle = sys(30, 36, FontWeight.SemiBold),
    /** List row time: 20sp semibold, tabular. */
    val numeralM: TextStyle = sys(20, 26, FontWeight.SemiBold),
)

internal val FlyTrackExtras = FlyTrackExtraType(
    numeral = sys(38, 44, FontWeight.SemiBold),
    numeralSmall = sys(22, 28, FontWeight.Medium),
    statusWord = sys(22, 28, FontWeight.SemiBold),
    statusWordSmall = sys(17, 22, FontWeight.SemiBold),
    caption = FlyTrackTypography.labelMedium,
)

internal val LocalFlyTrackExtraType = staticCompositionLocalOf { FlyTrackExtras }

package app.flytrack.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp

/** Spec 2.3: chips 8dp, cards 14dp, hero 20dp; buttons and pills are capsules. */
internal val FlyTrackShapes = Shapes(
    extraSmall = RoundedCornerShape(4.dp),
    small = RoundedCornerShape(8.dp),
    medium = RoundedCornerShape(14.dp),
    large = RoundedCornerShape(20.dp),
    extraLarge = RoundedCornerShape(24.dp),
)

/**
 * The app theme: "Midnight & Pearl". Light is warm ivory with midnight ink; dark is deep midnight with ivory text.
 * It follows the system setting unless Settings forces either.
 * Dynamic colour is deliberately not used: the brand palette is the identity.
 */
@Composable
fun FlyTrackTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    CompositionLocalProvider(
        LocalFlightStatusColors provides if (darkTheme) DarkStatusColors else LightStatusColors,
        LocalAccentText provides if (darkTheme) DarkAccentText else LightAccentText,
        LocalPearlColors provides if (darkTheme) DarkPearl else LightPearl,
        LocalFlyTrackExtraType provides FlyTrackExtras,
    ) {
        MaterialTheme(
            colorScheme = if (darkTheme) DarkColors else LightColors,
            typography = FlyTrackTypography,
            shapes = FlyTrackShapes,
            content = content,
        )
    }
}

/** Access to the theme's extensions; Material roles stay on `MaterialTheme`. */
object FlyTrackTheme {
    /** On-time / delayed / cancelled / active / estimated colour families. */
    val statusColors: FlightStatusColors
        @Composable @ReadOnlyComposable get() = LocalFlightStatusColors.current

    /** numeral, statusWord and caption text styles. */
    val type: FlyTrackExtraType
        @Composable @ReadOnlyComposable get() = LocalFlyTrackExtraType.current

    /** Caption colour that is legible as small text in both themes (slate / pearl). */
    val accentText: Color
        @Composable @ReadOnlyComposable get() = LocalAccentText.current

    /** Pearl accent line, highlight, faint and shadow roles. */
    val pearl: PearlColors
        @Composable @ReadOnlyComposable get() = LocalPearlColors.current
}

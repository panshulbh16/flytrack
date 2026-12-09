package app.flytrack.ui.nav

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.ui.theme.FlyTrackTheme

/** The three tabs of the app shell, in display order. The app opens on [FLIGHTS]. */
enum class AppTab(val title: Int, val icon: Int) {
    FLIGHTS(R.string.flights_title, R.drawable.ic_takeoff),
    FRIENDS(R.string.friends_title, R.drawable.ic_social_family),
    AIR_TIME(R.string.passport_title, R.drawable.ic_airtime),
}

/**
 * What the tab roots and the bar tell each other. Provided by `FlyTrackNavHost`; outside of it (previews)
 * there is no bar, so the clearance is zero.
 */
@Stable
class ShellChrome {
    /** Counts taps on the tab that is already selected: its root scrolls back to the top. */
    var reselected by mutableIntStateOf(0)
        internal set

    /** A full-screen overlay of a tab root (the first-run tour) is up: the bar stays out of its way. */
    var barCovered by mutableStateOf(false)
}

val LocalShellChrome = staticCompositionLocalOf { ShellChrome() }

/**
 * Bottom room a tab root leaves so its last row and its snackbars are not covered by the floating bar
 * (on top of the navigation-bar inset its own Scaffold already applies). Zero where no bar is shown.
 */
val LocalBottomBarClearance = compositionLocalOf { 0.dp }

/** Bar height (64) plus its 12dp top and bottom margins. */
val BottomBarClearance: Dp = 88.dp

/**
 * The floating bottom bar of the tab roots: a capsule with the three tabs and, next to it, the round Search
 * button that opens Add flight. Material 3 parts and the app's own tokens; drawn only on tab roots.
 */
@Composable
fun FlightNudgeBottomBar(
    selected: AppTab,
    onSelect: (AppTab) -> Unit,
    onSearch: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val pearl = FlyTrackTheme.pearl
    val shadow = if (pearl.isDark) {
        Modifier
    } else {
        Modifier.shadow(8.dp, CircleShape, ambientColor = pearl.shadow.copy(alpha = 0.08f), spotColor = pearl.shadow.copy(alpha = 0.08f))
    }
    Row(
        modifier
            .fillMaxWidth()
            .windowInsetsPadding(WindowInsets.navigationBars)
            .padding(start = 16.dp, top = 12.dp, end = 16.dp, bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Surface(
            modifier = Modifier.weight(1f).height(64.dp).then(shadow),
            shape = CircleShape,
            color = MaterialTheme.colorScheme.surfaceContainerLow,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        ) {
            Row(Modifier.selectableGroup().padding(4.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                AppTab.entries.forEach { tab ->
                    TabItem(tab, selected = tab == selected, onClick = { onSelect(tab) }, modifier = Modifier.weight(1f))
                }
            }
        }
        Spacer(Modifier.width(12.dp))
        val searchLabel = stringResource(R.string.shell_search_a11y)
        Surface(
            onClick = onSearch,
            modifier = Modifier.size(64.dp).then(shadow).semantics {
                role = Role.Button
                contentDescription = searchLabel
            },
            shape = CircleShape,
            color = MaterialTheme.colorScheme.primary,
            contentColor = MaterialTheme.colorScheme.onPrimary,
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(painterResource(R.drawable.ic_search), contentDescription = null, modifier = Modifier.size(26.dp))
            }
        }
    }
}

@Composable
private fun TabItem(tab: AppTab, selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val title = stringResource(tab.title)
    val content = if (selected) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant
    Column(
        modifier
            .fillMaxHeight()
            .clip(CircleShape)
            .background(if (selected) MaterialTheme.colorScheme.secondaryContainer else androidx.compose.ui.graphics.Color.Transparent)
            .selectable(
                selected = selected,
                onClick = onClick,
                role = Role.Tab,
                interactionSource = remember { MutableInteractionSource() },
                indication = ripple(),
            )
            // The label is capped below; the description always carries the full name.
            .semantics { contentDescription = title }
            .padding(horizontal = 4.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Icon(painterResource(tab.icon), contentDescription = null, tint = content, modifier = Modifier.size(22.dp))
        // Labels stay on one line: the font scale is capped at 1.3 inside the bar.
        val density = LocalDensity.current
        val capped = remember(density) { Density(density.density, density.fontScale.coerceAtMost(MAX_LABEL_FONT_SCALE)) }
        androidx.compose.runtime.CompositionLocalProvider(LocalDensity provides capped) {
            Text(
                text = title,
                style = MaterialTheme.typography.labelMedium,
                color = content,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

private const val MAX_LABEL_FONT_SCALE = 1.3f

@Preview(name = "Bottom bar, light", showBackground = true)
@Composable
private fun BottomBarLightPreview() {
    FlyTrackTheme(darkTheme = false) { FlightNudgeBottomBar(AppTab.FLIGHTS, onSelect = {}, onSearch = {}) }
}

@Preview(name = "Bottom bar, dark", showBackground = true)
@Composable
private fun BottomBarDarkPreview() {
    FlyTrackTheme(darkTheme = true) { FlightNudgeBottomBar(AppTab.AIR_TIME, onSelect = {}, onSearch = {}) }
}

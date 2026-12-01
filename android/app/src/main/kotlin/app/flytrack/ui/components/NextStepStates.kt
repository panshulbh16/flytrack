package app.flytrack.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.res.stringResource
import app.flytrack.R
import app.flytrack.feature.settings.SettingsPageKind
import app.flytrack.ui.nav.LocalAppNavigator

/**
 * An empty state whose next step is going back to the Flights list ("Back to my flights"). For
 * screens with nothing to show and nothing to retry (docs/UI_FRIENDLY_PASS.md section 6).
 */
@Composable
fun EmptyStateBackToFlights(
    title: String,
    message: String?,
    icon: Painter?,
    modifier: Modifier = Modifier,
) {
    val navigator = LocalAppNavigator.current
    EmptyState(
        title = title,
        message = message,
        icon = icon,
        actionLabel = stringResource(R.string.action_back_to_flights),
        onAction = navigator::openFlightsList,
        modifier = modifier,
    )
}

/**
 * Crew mode hides Pro offers, so a Pro screen says why it is closed and where crew mode is turned
 * off ("Open Travel tools"). No paywall is shown, so the crew-mode gate is unchanged.
 */
@Composable
fun CrewProHiddenState(title: String, icon: Painter?, modifier: Modifier = Modifier) {
    val navigator = LocalAppNavigator.current
    EmptyState(
        title = title,
        message = stringResource(R.string.crew_pro_hidden_message),
        icon = icon,
        actionLabel = stringResource(R.string.action_open_travel_tools),
        onAction = { navigator.openSettingsPage(SettingsPageKind.TRAVEL.route) },
        modifier = modifier,
    )
}

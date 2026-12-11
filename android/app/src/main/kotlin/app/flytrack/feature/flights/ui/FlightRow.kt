package app.flytrack.feature.flights.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.core.model.FlightPhase
import app.flytrack.feature.flights.presentation.FlightCardUiModel
import app.flytrack.ui.motion.pressScale
import app.flytrack.ui.theme.FlyTrackTheme

/**
 * The compact list row (spec 5.4) for "Later" and "Past": badge, route codes, designator and date on the left, the
 * time and the status pill on the right. One TalkBack element; the [menu] slot stays its own button.
 */
@Composable
fun FlightRow(
    model: FlightCardUiModel,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    past: Boolean = false,
    menu: (@Composable () -> Unit)? = null,
) {
    val interaction = remember { MutableInteractionSource() }
    val date = flightDateText(model.departureDate, model.departureDay)
    val status = statusWordText(model.statusWord)
    val pnr = model.pnr?.let { stringResource(R.string.flights_card_pnr, it) }
    val spoken = stringResource(
        R.string.flights_row_a11y,
        model.designator,
        stringResource(R.string.flights_route_cities, model.depCity, model.arrCity),
        listOfNotNull(date, model.departure?.time).joinToString(", "),
        status,
    ) + pnr?.let { ", $it" }.orEmpty()
    val openLabel = stringResource(R.string.flights_action_open_details)
    Row(
        modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 72.dp)
            .pressScale(interaction)
            .clickable(interactionSource = interaction, indication = ripple(), role = Role.Button, onClickLabel = openLabel, onClick = onClick)
            .padding(start = 16.dp, end = if (menu != null) 4.dp else 16.dp, top = 12.dp, bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            // Not a merge boundary of its own: the label folds into the clickable row above, so TalkBack has one
            // element that both reads the flight and opens it (the menu stays a separate button).
            Modifier.weight(1f).clearAndSetSemantics { contentDescription = spoken },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PlaneBadge(model.phase, past = past, size = 40)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    stringResource(R.string.flights_route_codes, model.depCode, model.arrCode),
                    style = MaterialTheme.typography.titleMedium,
                    color = if (past) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                )
                Text(
                    listOfNotNull(stringResource(R.string.flights_joined, model.designator, date), pnr).joinToString(" · "),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Spacer(Modifier.width(8.dp))
            Column(horizontalAlignment = Alignment.End) {
                val time = if (past && model.phase == FlightPhase.LANDED) {
                    model.arrival?.time?.let { stringResource(R.string.flights_row_landed_at, it) }
                } else {
                    model.departure?.time
                }
                time?.let {
                    Text(
                        it,
                        style = if (past) MaterialTheme.typography.bodyMedium else FlyTrackTheme.type.numeralM,
                        color = if (past) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                    )
                }
                if (!(past && model.phase == FlightPhase.LANDED)) AnimatedStatusPill(status, model.tone)
            }
        }
        if (menu != null) menu()
    }
}

/**
 * Phase-aware plane badge. Upcoming: pearl ring. Check-in, boarding, in the air: dusk-blue tint (the plane tilts in
 * the air). Landed: the landed tone. Past rows: no ring, muted. Decorative: the status word carries the meaning.
 */
@Composable
fun PlaneBadge(phase: FlightPhase, modifier: Modifier = Modifier, past: Boolean = false, size: Int = 44) {
    val colors = FlyTrackTheme.statusColors
    val pearl = FlyTrackTheme.pearl
    val icon = when (phase) {
        FlightPhase.LANDED -> R.drawable.ic_landing
        FlightPhase.CANCELLED, FlightPhase.DIVERTED -> R.drawable.ic_warning
        FlightPhase.UPCOMING, FlightPhase.CHECK_IN, FlightPhase.BOARDING, FlightPhase.IN_AIR -> R.drawable.ic_plane
    }
    val (ring, fill, tint) = when {
        past -> Triple(null, null, MaterialTheme.colorScheme.onSurfaceVariant)
        phase == FlightPhase.CHECK_IN || phase == FlightPhase.BOARDING || phase == FlightPhase.IN_AIR ->
            Triple(colors.active.dot, colors.active.container, colors.active.content)
        phase == FlightPhase.LANDED -> Triple(colors.landed.dot, colors.landed.container, colors.landed.content)
        phase == FlightPhase.CANCELLED || phase == FlightPhase.DIVERTED -> Triple(colors.cancelled.dot, colors.cancelled.container, colors.cancelled.content)
        else -> Triple(pearl.highlight, null, MaterialTheme.colorScheme.onSurface)
    }
    Box(
        modifier = modifier
            .size(size.dp)
            .then(if (fill != null) Modifier.background(fill, CircleShape) else Modifier)
            .then(if (ring != null) Modifier.border(1.dp, ring, CircleShape) else Modifier),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painter = painterResource(icon),
            contentDescription = null,
            modifier = Modifier.size((size * 0.45f).dp).rotate(if (phase == FlightPhase.IN_AIR && !past) -20f else 0f),
            tint = tint,
        )
    }
}

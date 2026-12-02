package app.flytrack.feature.airtime

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.ui.components.EmptyState
import app.flytrack.ui.components.FlyCard
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.IconAction
import app.flytrack.ui.motion.RollingText
import app.flytrack.ui.theme.FlyTrackTheme

/** Entry point of the Delay report (docs/AIR_TIME_SPEC.md section 5), for the chip selected on the Air Time tab. */
@Composable
fun DelayReportRoute(airTime: AirTimeViewModel, onOpenFlight: (flightId: String) -> Unit, onBack: () -> Unit) {
    val state by airTime.uiState.collectAsStateWithLifecycle()
    val paywall = LocalPaywallLauncher.current
    val share = rememberAirTimeShare()
    val isPro = LocalProState.current.isPro
    LaunchedEffect(isPro) { airTime.onPlan(isPro) }
    DelayReportScreen(
        state = state,
        isPro = isPro,
        onBack = onBack,
        onSelect = airTime::select,
        onRefresh = airTime::refresh,
        onUpgrade = paywall::openPaywall,
        onOpenFlight = onOpenFlight,
        onNoticeShown = airTime::noticeShown,
        onShare = { share.share(ShareCardKind.DELAY_REPORT, it) },
    )
}

@Composable
fun DelayReportScreen(
    state: AirTimeUiState,
    isPro: Boolean,
    onBack: () -> Unit,
    onSelect: (Int?) -> Unit,
    onRefresh: () -> Unit,
    onUpgrade: () -> Unit,
    onOpenFlight: (String) -> Unit,
    onNoticeShown: () -> Unit = {},
    onShare: (AirTime) -> Unit = {},
) {
    val shareable = state.airTime?.takeIf { it.delayed.known > 0 }
    AirTimeSubScreen(
        title = stringResource(R.string.delayreport_title),
        state = state,
        isPro = isPro,
        onBack = onBack,
        onSelect = onSelect,
        onRefresh = onRefresh,
        onUpgrade = onUpgrade,
        onNoticeShown = onNoticeShown,
        actions = {
            if (shareable != null) {
                IconAction(
                    icon = painterResource(R.drawable.ic_share),
                    contentDescription = stringResource(R.string.delayreport_share_a11y),
                    onClick = { onShare(shareable) },
                )
            }
        },
    ) { airTime ->
        val delayed = airTime.delayed
        if (delayed.known == 0) {
            // Nothing has an arrival time yet: no cards.
            EmptyState(
                title = stringResource(R.string.delayreport_empty_title),
                message = stringResource(R.string.delayreport_empty_body),
                icon = painterResource(R.drawable.ic_clock),
            )
        } else {
            ShareOfLateFlightsCard(airTime)
            if (delayed.count > 0) {
                TimeLostCard(airTime)
                LongestDelayCard(delayed.worst, onOpenFlight)
                AirlinesCard(airTime.airlineDelay)
            }
        }
    }
}

/**
 * The frame of the screens pushed on top of the Air Time tab: a back bar, the shared year chips, the Pro
 * prompt under them when the answer was cut, and the loading / error / loaded states.
 */
@Composable
fun AirTimeSubScreen(
    title: String,
    state: AirTimeUiState,
    isPro: Boolean,
    onBack: () -> Unit,
    onSelect: (Int?) -> Unit,
    onRefresh: () -> Unit,
    onUpgrade: () -> Unit,
    onNoticeShown: () -> Unit,
    actions: @Composable RowScope.() -> Unit = {},
    content: @Composable ColumnScope.(AirTime) -> Unit,
) {
    val snackbars = remember { SnackbarHostState() }
    AirTimeNoticeSnackbar(state.notice, snackbars, onRetry = onRefresh, onShown = onNoticeShown)
    Scaffold(
        topBar = { FlyTrackTopBar(title = title, onBack = onBack, actions = actions) },
        snackbarHost = { SnackbarHost(snackbars) },
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            YearChips(state.chips(isPro), state.selectedYear, onSelect, known = state.chipsKnown || state.content !is AirTimeContent.Loading)
            AirTimeStates(state, onRefresh) { airTime ->
                if (airTime.core.proLimited && !isPro) AirTimeProPrompt(onUpgrade)
                content(airTime)
            }
        }
    }
}

/** "59% of your flights arrived late", with the counts behind it. One sentence for TalkBack. */
@Composable
private fun ShareOfLateFlightsCard(airTime: AirTime) {
    val delayed = airTime.delayed
    val pct = delayed.pct ?: 0
    val onTime = delayed.count == 0
    val headline = stringResource(if (onTime) R.string.airtime_delay_none else R.string.delayreport_pct_caption)
    val detail = stringResource(R.string.delayreport_pct_detail, delayed.count, delayed.known)
    val unknown = (airTime.core.flights - delayed.known).takeIf { it > 0 }
        ?.let { pluralStringResource(R.plurals.delayreport_unknown, it, it) }
    val percentText = stringResource(R.string.delayreport_pct, pct)
    val spoken = listOfNotNull("$percentText $headline.", "$detail.", unknown).joinToString(" ")
    FlyCard {
        Column(Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = spoken }) {
            RollingText(percentText, style = FlyTrackTheme.type.numeralHero, color = MaterialTheme.colorScheme.onSurface)
            Text(
                headline,
                style = MaterialTheme.typography.titleLarge,
                color = if (onTime) FlyTrackTheme.statusColors.onTime.content else MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.height(8.dp))
            Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (unknown != null) {
                Spacer(Modifier.height(4.dp))
                Text(unknown, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

/** Time lost: the number, a bar for its share of the time in the air, and the average delay. */
@Composable
private fun TimeLostCard(airTime: AirTime) {
    val words = rememberAirTimeWords()
    val delayed = airTime.delayed
    val caption = stringResource(R.string.passport_total_delay)
    val share = lostShare(delayed.totalMin, airTime.core.airborneMinutes)
    val percent = lostSharePercent(delayed.totalMin, airTime.core.airborneMinutes)
    val shareText = when {
        airTime.core.airborneMinutes <= 0 -> null
        percent == 0 && delayed.totalMin > 0 -> stringResource(R.string.delayreport_share_small)
        else -> stringResource(R.string.delayreport_share_of_air, percent)
    }
    val average = airTime.avgDelayMin?.let { stringResource(R.string.airtime_delay_avg, durationText(it, words)) }
    val spoken = listOfNotNull("$caption, ${spokenDuration(lostTimeSpokenMinutes(delayed.totalMin))}.", shareText?.let { "$it." }, average?.let { "$it." })
        .joinToString(" ")
    RuledCard(FlyTrackTheme.statusColors.delayed.dot) {
        Column(Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = spoken }) {
            CardCaption(caption)
            LostTimeNumber(delayed.totalMin)
            Spacer(Modifier.height(8.dp))
            FractionBar(share, fill = FlyTrackTheme.statusColors.delayed.dot)
            if (shareText != null) {
                Spacer(Modifier.height(8.dp))
                Text(shareText, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (average != null) {
                Spacer(Modifier.height(8.dp))
                Text(average, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurface)
            }
        }
    }
}

/** Longest delay: "1 h 12 min" and the flight it was. Opens the flight when it is a tracked one. */
@Composable
private fun LongestDelayCard(worst: WorstArrivalDelay?, onOpenFlight: (String) -> Unit) {
    if (worst == null) return
    val words = rememberAirTimeWords()
    val caption = stringResource(R.string.passport_worst_delay)
    val flight = listOf(worst.carrier, worst.number).filter { it.isNotBlank() }.joinToString(" ")
    val detail = if (flight.isNotEmpty() && worst.date != null) {
        stringResource(R.string.delayreport_worst_detail, flight, worst.dep, worst.arr, mediumDateText(worst.date))
    } else {
        listOfNotNull(flight.ifEmpty { null }, "${worst.dep} → ${worst.arr}", worst.date?.let { mediumDateText(it) }).joinToString(" · ")
    }
    val spoken = "$caption, ${spokenDuration(worst.arrDelayMin)}. $detail."
    FlyCard(onClick = worst.flightId?.let { id -> { onOpenFlight(id) } }) {
        Column(Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = spoken }) {
            CardCaption(caption)
            Spacer(Modifier.height(4.dp))
            RollingText(durationText(worst.arrDelayMin, words), style = FlyTrackTheme.type.numeralL, color = MaterialTheme.colorScheme.onSurface)
            Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** Airlines by time lost: up to five rows in the server's order, each with a bar relative to the largest. */
@Composable
private fun AirlinesCard(rows: List<AirlineDelay>) {
    if (rows.isEmpty()) return
    val words = rememberAirTimeWords()
    val max = rows.maxOf { it.totalMin }
    FlyCard {
        CardCaption(stringResource(R.string.delayreport_airlines_title))
        Column(verticalArrangement = Arrangement.spacedBy(16.dp), modifier = Modifier.padding(top = 12.dp)) {
            rows.take(5).forEachIndexed { index, row ->
                val name = airlineDisplayName(row.name, row.carrier) ?: row.carrier
                val detail = stringResource(R.string.delayreport_airline_detail, row.delayed, row.flights)
                val spoken = stringResource(R.string.delayreport_airline_a11y, name, spokenDuration(row.totalMin), row.delayed, row.flights)
                Column(Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = spoken }) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        AirlineMonogramTile(row.carrier, size = 28.dp)
                        Spacer(Modifier.width(12.dp))
                        Text(
                            name,
                            style = MaterialTheme.typography.titleMedium,
                            color = MaterialTheme.colorScheme.onSurface,
                            maxLines = if (isLargeText()) 3 else 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        Spacer(Modifier.width(12.dp))
                        Text(
                            durationText(row.totalMin, words),
                            style = MaterialTheme.typography.titleMedium,
                            color = MaterialTheme.colorScheme.onSurface,
                            maxLines = 1,
                            softWrap = false,
                        )
                    }
                    Spacer(Modifier.height(8.dp))
                    // The first row is the airline that cost the most time: it carries the delay hue.
                    FractionBar(
                        barFraction(row.totalMin, max),
                        fill = if (index == 0) FlyTrackTheme.statusColors.delayed.dot else FlyTrackTheme.pearl.accentLine,
                    )
                    Spacer(Modifier.height(6.dp))
                    Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

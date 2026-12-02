package app.flytrack.feature.passport

import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.ui.nav.LocalAppNavigator
import app.flytrack.core.time.FlightTimeFormat
import app.flytrack.feature.billing.ui.LocalCrewMode
import app.flytrack.feature.airtime.AirlineMonogramTile
import app.flytrack.feature.airtime.airlineDisplayName
import app.flytrack.feature.calendarimport.LogbookLeg
import app.flytrack.feature.calendarimport.LogbookSection
import app.flytrack.ui.components.FlyCard
import androidx.compose.foundation.layout.ColumnScope
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.feature.share.ShareTarget
import app.flytrack.ui.components.BackendNotConfiguredState
import app.flytrack.ui.components.EmptyState
import app.flytrack.ui.components.ErrorState
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.LoadingState
import app.flytrack.ui.components.OfflineState
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.theme.FlyTrackTheme
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.text.NumberFormat
import kotlin.time.Duration.Companion.minutes
import java.time.format.TextStyle
import java.util.Locale

/**
 * The "All stats" sections of the Route map screen (docs/AIR_TIME_SPEC.md 4.4). They are the blocks of the old
 * stats screen, moved as they were: Highlights, Flights by month, Airports, Airlines (with monogram tiles),
 * Planes, Carbon footprint, Year in the air and "Added from your calendar". Each is a card with a caption and is
 * shown only when it has content. Call it inside a Column that spaces its children.
 */
@Composable
fun ColumnScope.AllStatsSections(
    passport: Passport,
    today: java.time.LocalDate,
    yearCard: YearInReviewCardModel?,
    logbook: List<LogbookLeg>,
    onRemoveLogbookLeg: (String) -> Unit,
) {
    val numbers = remember { NumberFormat.getIntegerInstance() }
    if (passport.hasHighlights) {
        FlyCard { Highlights(passport, numbers) }
    }
    if (!passport.isEmpty) {
        FlyCard {
            SectionCaption(stringResource(R.string.passport_section_months))
            Spacer(Modifier.height(12.dp))
            MonthChart(passport.monthBars(today))
        }
    }
    if (passport.airports.isNotEmpty()) {
        FlyCard {
            CountList(stringResource(R.string.passport_section_airports), passport.airports.take(PASSPORT_LIST_LIMIT).map { CountRow(it.iata, it.count) })
        }
    }
    if (passport.airlines.isNotEmpty()) {
        FlyCard {
            CountList(
                stringResource(R.string.passport_section_airlines),
                passport.airlines.take(PASSPORT_LIST_LIMIT).map {
                    val name = airlineDisplayName(it.name, it.carrier)?.takeIf { n -> n != it.carrier }
                    CountRow(name?.let { n -> "$n (${it.carrier})" } ?: it.carrier, it.count, carrier = it.carrier)
                },
                withTiles = true,
            )
        }
    }
    if (passport.aircraft.isNotEmpty()) {
        FlyCard {
            CountList(stringResource(R.string.passport_section_aircraft), passport.aircraft.take(PASSPORT_LIST_LIMIT).map { CountRow(it.model, it.count) })
        }
    }
    if (!passport.isEmpty) {
        FlyCard { Co2Block(passport, numbers) }
    }
    yearCard?.let { card ->
        FlyCard {
            SectionCaption(stringResource(R.string.routemap_year_section))
            Spacer(Modifier.height(12.dp))
            YearCardBlock(card)
        }
    }
    // Calendar import v2: flights added from the calendar, with "Remove from Air Time".
    if (logbook.isNotEmpty()) {
        FlyCard { LogbookSection(logbook, onRemoveLogbookLeg) }
    }
}

/** Longest flight, most flown route, departed on time or longest delay: at least one of them is known. */
private val Passport.hasHighlights: Boolean
    get() = longest != null || topRoute != null || delay.onTimePct != null || (delay.worst?.depDelayMin ?: 0) > 0

@Composable
private fun MonthChart(bars: List<MonthBar>) {
    val locale = Locale.getDefault()
    val barColor = MaterialTheme.colorScheme.tertiary
    val emptyColor = MaterialTheme.colorScheme.outlineVariant
    Row(
        Modifier.fillMaxWidth().height(96.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.Bottom,
    ) {
        bars.forEach { bar ->
            val monthName = bar.month.month.getDisplayName(TextStyle.SHORT, locale)
            val description = stringResource(
                R.string.passport_month_bar,
                "$monthName ${bar.month.year}",
                pluralStringResource(R.plurals.passport_times, bar.flights, bar.flights),
            )
            Column(
                Modifier.weight(1f).fillMaxHeight().clearAndSetSemantics { contentDescription = description },
                verticalArrangement = Arrangement.Bottom,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (bar.flights > 0) {
                    Text(bar.flights.toString(), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Box(
                    Modifier
                        .fillMaxWidth()
                        .height(if (bar.flights == 0) 2.dp else (6 + 58 * bar.fraction).dp)
                        .clip(RoundedCornerShape(topStart = 3.dp, topEnd = 3.dp))
                        .background(if (bar.flights == 0) emptyColor else barColor),
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    bar.month.month.getDisplayName(TextStyle.NARROW, locale),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
private fun Highlights(passport: Passport, numbers: NumberFormat) {
    SectionCaption(stringResource(R.string.passport_section_highlights))
    Spacer(Modifier.height(4.dp))
    passport.longest?.let {
        Highlight(
            stringResource(R.string.passport_longest),
            if (it.hasNumber) {
                stringResource(R.string.passport_longest_value, it.carrier, it.number, it.dep, it.arr, numbers.format(it.distanceKm))
            } else {
                // An unnumbered calendar leg: the route alone.
                "${it.dep} → ${it.arr} · " + stringResource(R.string.calendarimport_stat_km, numbers.format(it.distanceKm))
            },
        )
    }
    passport.topRoute?.let {
        Highlight(
            stringResource(R.string.passport_top_route),
            pluralStringResource(R.plurals.passport_top_route_value, it.count, it.dep, it.arr, it.count),
        )
    }
    passport.delay.onTimePct?.let {
        Highlight(stringResource(R.string.passport_on_time), stringResource(R.string.passport_on_time_value, it))
    }
    passport.delay.worst?.takeIf { it.depDelayMin > 0 }?.let {
        Highlight(stringResource(R.string.passport_worst_delay), stringResource(R.string.passport_worst_delay_value, it.carrier, it.number, minutesText(it.depDelayMin)))
    }
}

@Composable
private fun minutesText(minutes: Int): String =
    app.flytrack.ui.components.durationText(minutes.minutes)

@Composable
private fun Highlight(label: String, value: String) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 8.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
        Spacer(Modifier.width(12.dp))
        Text(value, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onBackground)
    }
}

/** One row of a count list; [carrier] draws the airline's monogram tile in front. */
private data class CountRow(val name: String, val count: Int, val carrier: String? = null)

@Composable
private fun CountList(title: String, rows: List<CountRow>, withTiles: Boolean = false) {
    SectionCaption(title)
    Spacer(Modifier.height(4.dp))
    rows.forEach { row ->
        Row(
            Modifier.fillMaxWidth().padding(vertical = 6.dp).semantics(mergeDescendants = true) {},
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (withTiles) {
                AirlineMonogramTile(row.carrier, size = 28.dp)
                Spacer(Modifier.width(12.dp))
            }
            Text(row.name, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
            Text(
                pluralStringResource(R.plurals.passport_times, row.count, row.count),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun Co2Block(passport: Passport, numbers: NumberFormat) {
    SectionCaption(stringResource(R.string.passport_section_co2))
    Text(
        stringResource(R.string.passport_co2_value, numbers.format(passport.co2Kg)),
        style = MaterialTheme.typography.titleLarge,
        modifier = Modifier.padding(top = 8.dp),
    )
    Text(
        stringResource(R.string.passport_co2_note),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(top = 4.dp),
    )
}

/** The card on screen, recorded into a [GraphicsLayer] so "Share" can turn exactly that into a PNG. */
@Composable
private fun YearCardBlock(card: YearInReviewCardModel) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val layer = rememberGraphicsLayer()
    var sharing by remember { mutableStateOf(false) }
    val palette = if (MaterialTheme.colorScheme.background.luminance() < 0.5f) CardPalette.Night else CardPalette.Light
    val numbers = NumberFormat.getIntegerInstance()
    val text = stringResource(R.string.passport_share_text, card.year, numbers.format(card.flights), numbers.format(card.distanceKm))
    val subject = stringResource(R.string.passport_share_subject, card.year)
    val chooser = stringResource(R.string.passport_share_chooser)

    Box(
        Modifier
            .fillMaxWidth()
            .clip(MaterialTheme.shapes.medium)
            .drawWithContent {
                layer.record { this@drawWithContent.drawContent() }
                drawLayer(layer)
            },
    ) {
        YearInReviewCard(card, palette)
    }
    Spacer(Modifier.height(12.dp))
    PrimaryButton(
        text = stringResource(if (sharing) R.string.passport_share_preparing else R.string.passport_share_action),
        onClick = {
            if (sharing) return@PrimaryButton
            sharing = true
            scope.launch {
                val ok = try {
                    val bitmap = layer.toImageBitmap().asAndroidBitmap()
                    val uri = writeCardPng(context, bitmap, card.year)
                    uri != null && shareCardImage(context, uri, text, subject, chooser, ShareTarget.SHARE_SHEET)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    false
                }
                sharing = false
                if (!ok) Toast.makeText(context, R.string.passport_share_failed, Toast.LENGTH_LONG).show()
            }
        },
        loading = sharing,
        enabled = !sharing,
        icon = painterResource(R.drawable.ic_share),
        modifier = Modifier.fillMaxWidth(),
    )
}

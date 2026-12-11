package app.flytrack.feature.flights.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.snap
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.core.model.FlightPhase
import app.flytrack.core.model.FlightStatusTone
import app.flytrack.core.time.RelativeDay
import app.flytrack.core.time.toDurationParts
import app.flytrack.feature.flights.presentation.ArrivalMoment
import app.flytrack.feature.flights.presentation.Countdown
import app.flytrack.feature.flights.presentation.FlightCardUiModel
import app.flytrack.feature.flights.presentation.NextFlightUiModel
import app.flytrack.ui.components.FlyHeroCard
import app.flytrack.ui.components.StatusPill
import app.flytrack.ui.components.durationText
import app.flytrack.ui.components.updatedAgoText
import app.flytrack.ui.motion.FlyMotion
import app.flytrack.ui.motion.PulsingDot
import app.flytrack.ui.motion.RollingText
import app.flytrack.ui.motion.rememberReducedMotion
import app.flytrack.ui.theme.FlyTrackTheme
import kotlin.math.roundToInt

/**
 * The home hero (spec 5.3): one rich card for the next flight. A big tabular numeral tells the one thing that matters
 * now (days to go, hours to take-off, the boarding gate, time to landing) above a route arc and the times. From
 * touchdown until a while after the gate, the baggage belt takes over the card (spec 6.3).
 */
@Composable
fun NextFlightCard(
    model: NextFlightUiModel,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    onFindBelt: ((FlightCardUiModel) -> Unit)? = null,
    /** The card's own menu (archive, stop tracking): the hero flight is no longer repeated in the list below. */
    menu: (@Composable () -> Unit)? = null,
    /**
     * TalkBack actions for what sits inside the card: the card is one combined element, so its inner buttons
     * (the menu, "Find your belt on the map") are offered as custom actions instead.
     */
    extraActions: List<CustomAccessibilityAction> = emptyList(),
) {
    val card = model.card
    val colors = FlyTrackTheme.statusColors
    val tone = colors.forTone(card.tone)
    val arriving = model.arrival != ArrivalMoment.None
    val tint = when {
        arriving || card.tone == FlightStatusTone.LANDED -> FlyTrackTheme.pearl.highlight
        card.tone == FlightStatusTone.ACTIVE || card.tone == FlightStatusTone.DELAYED -> tone.dot
        else -> null
    }
    val rule = when (card.tone) {
        FlightStatusTone.ACTIVE, FlightStatusTone.DELAYED, FlightStatusTone.CANCELLED -> tone.dot
        else -> null
    }
    val openLabel = stringResource(R.string.flights_action_open_details)
    val spoken = heroDescription(model)
    val findBeltLabel = stringResource(R.string.flights_arrival_find_belt)
    val beltAction = if (onFindBelt != null && model.arrival is ArrivalMoment.Belt) {
        listOf(CustomAccessibilityAction(findBeltLabel) { onFindBelt(card); true })
    } else {
        emptyList()
    }
    FlyHeroCard(
        modifier = modifier.clearAndSetSemantics {
            contentDescription = spoken
            role = Role.Button
            onClick(label = openLabel) { onClick(); true }
            (beltAction + extraActions).takeIf { it.isNotEmpty() }?.let { customActions = it }
        },
        tint = tint,
        tintAlpha = if (arriving || card.tone == FlightStatusTone.LANDED) 0.5f else 0.05f,
        rule = rule,
        onClick = onClick,
        onClickLabel = openLabel,
    ) {
        HeroHeader(card, live = card.phase == FlightPhase.IN_AIR && !arriving, menu = menu)
        Spacer(Modifier.height(6.dp))
        Text(
            text = stringResource(R.string.flights_route_codes, card.depCity, card.arrCity),
            style = MaterialTheme.typography.headlineMedium,
            color = MaterialTheme.colorScheme.onSurface,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        Spacer(Modifier.height(16.dp))
        if (arriving) {
            ArrivalHeroContent(card, model.arrival, card.arrTz, onFindBelt = onFindBelt?.let { { it(card) } })
        } else {
            HeroNumeral(model)
            Spacer(Modifier.height(16.dp))
            RouteArc(card.depCode, card.arrCode, progress = card.progress ?: 0f)
            Spacer(Modifier.height(12.dp))
            HeroTimes(card)
            if (card.info.isNotEmpty() || card.updatedAt != null) {
                Spacer(Modifier.height(14.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FlightInfoChips(card.info, Modifier.weight(1f))
                    card.updatedAt?.let {
                        Spacer(Modifier.width(8.dp))
                        Text(updatedAgoText(it, card.asOf), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
}

@Composable
private fun HeroHeader(card: FlightCardUiModel, live: Boolean, menu: (@Composable () -> Unit)? = null) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(
            text = listOfNotNull(card.designator, card.pnr?.let { stringResource(R.string.flights_card_pnr, it) }, card.airlineName).joinToString(" · "),
            style = FlyTrackTheme.type.caption,
            color = FlyTrackTheme.accentText,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        if (live) PulsingDot(FlyTrackTheme.statusColors.active.dot, active = true, dotSize = 8.dp)
        AnimatedStatusPill(statusWordText(card.statusWord), card.tone)
        menu?.invoke()
    }
}

/** The status pill; a new word cross-fades in with a short upward slide (instant with animations off). */
@Composable
fun AnimatedStatusPill(text: String, tone: FlightStatusTone, modifier: Modifier = Modifier) {
    val reduced = rememberReducedMotion()
    AnimatedContent(
        targetState = text to tone,
        transitionSpec = {
            if (reduced) {
                fadeIn(snap()) togetherWith fadeOut(snap())
            } else {
                (slideInVertically(FlyMotion.standard()) { it / 6 } + fadeIn(FlyMotion.standard())) togetherWith fadeOut(FlyMotion.standard())
            }
        },
        modifier = modifier,
        label = "status",
    ) { (word, t) -> StatusPill(text = word, tone = t) }
}

@Composable
private fun HeroNumeral(model: NextFlightUiModel) {
    val card = model.card
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val ink = MaterialTheme.colorScheme.onSurface
    val big = if (LocalDensity.current.fontScale > 1.3f) FlyTrackTheme.type.numeralL else FlyTrackTheme.type.numeralHero
    @Composable
    fun caption(res: Int) = Text(stringResource(res), style = FlyTrackTheme.type.caption, color = FlyTrackTheme.accentText)

    val countdown = model.countdown
    when {
        card.phase == FlightPhase.BOARDING && card.depGate != null -> {
            caption(R.string.flights_hero_boarding)
            Row(verticalAlignment = Alignment.Bottom) {
                Text(stringResource(R.string.flights_hero_gate), style = MaterialTheme.typography.headlineSmall, color = muted, modifier = Modifier.padding(bottom = 10.dp))
                Spacer(Modifier.width(10.dp))
                RollingText(card.depGate, big, color = ink)
            }
        }
        countdown is Countdown.Lands -> {
            caption(R.string.flights_hero_lands_in)
            val left = card.arrivalAt?.let { (it - card.asOf).toDurationParts() }
            RollingText(left?.let { hoursMinutes(it.hours, it.minutes) } ?: countdownDistanceText(countdown), big, color = ink)
        }
        countdown is Countdown.Departs -> {
            caption(R.string.flights_hero_takes_off_in)
            val left = card.departureAt?.let { (it - card.asOf).toDurationParts() }
            RollingText(left?.let { hoursMinutes(it.hours, it.minutes) } ?: countdownDistanceText(countdown), big, color = ink)
        }
        countdown is Countdown.DepartsOn && countdown.day is RelativeDay.InDays -> {
            val days = (countdown.day as RelativeDay.InDays).days
            caption(R.string.flights_hero_takes_off_in)
            Row(verticalAlignment = Alignment.Bottom) {
                RollingText(days.toString(), big, color = ink)
                Spacer(Modifier.width(10.dp))
                Text(
                    pluralStringResource(R.plurals.flights_hero_days, days, days),
                    style = MaterialTheme.typography.headlineSmall,
                    color = muted,
                    modifier = Modifier.padding(bottom = 10.dp),
                )
            }
        }
        countdown is Countdown.DepartsOn -> {
            caption(R.string.flights_hero_takes_off)
            Text(
                if (countdown.day == RelativeDay.Tomorrow) stringResource(R.string.flights_hero_tomorrow) else countdownDistanceText(countdown),
                style = MaterialTheme.typography.headlineMedium,
                color = ink,
            )
            card.departure?.let { Text(it.time, style = FlyTrackTheme.type.numeralM, color = muted) }
        }
        else -> {
            // No countdown (past its time, data behind): the status line says what is known.
            Text(statusLineText(card.statusLine, card.arrCity), style = MaterialTheme.typography.bodyLarge, color = ink)
        }
    }
}

@Composable
private fun hoursMinutes(hours: Int, minutes: Int): String =
    if (hours > 0) stringResource(R.string.duration_hours_minutes, hours, minutes) else stringResource(R.string.duration_minutes, minutes)

@Composable
private fun HeroTimes(card: FlightCardUiModel) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val ink = MaterialTheme.colorScheme.onSurface
    // Two 30sp times plus the duration do not fit side by side once the user enlarges text.
    val timeStyle = if (LocalDensity.current.fontScale > 1.3f) FlyTrackTheme.type.numeralM else FlyTrackTheme.type.numeralL
    Row(verticalAlignment = Alignment.Top) {
        Column(Modifier.weight(1f)) {
            Text(card.departure?.time ?: stringResource(R.string.flights_time_unknown), style = timeStyle, color = ink, maxLines = 1)
            Text(flightDateText(card.departureDate, card.departureDay), style = MaterialTheme.typography.bodySmall, color = muted)
        }
        card.duration?.let {
            Text(
                durationText(it),
                style = MaterialTheme.typography.bodySmall,
                color = muted,
                modifier = Modifier.padding(top = 12.dp, start = 8.dp, end = 8.dp),
            )
        }
        Column(Modifier.weight(1f), horizontalAlignment = Alignment.End) {
            Row(verticalAlignment = Alignment.Top) {
                Text(card.arrival?.time ?: stringResource(R.string.flights_time_unknown), style = timeStyle, color = ink, maxLines = 1)
                card.arrival?.dayOffset?.takeIf { it != 0 }?.let { offset ->
                    Text(
                        stringResource(R.string.flights_day_offset, offset),
                        style = MaterialTheme.typography.labelMedium,
                        color = FlyTrackTheme.accentText,
                        modifier = Modifier.padding(start = 2.dp, top = 2.dp),
                    )
                }
            }
            card.arrival?.let { Text(timeKindText(it.kind, isDeparture = false), style = MaterialTheme.typography.bodySmall, color = muted) }
        }
    }
}

/** "Next flight, 6E 331, Bengaluru to Bareilly. Takes off in 11 days. Scheduled." */
@Composable
private fun heroDescription(model: NextFlightUiModel): String {
    val card = model.card
    val route = stringResource(R.string.flights_route_cities, card.depCity, card.arrCity)
    val countdown = countdownSentence(model.countdown)
        ?: (model.countdown as? Countdown.DepartsOn)?.let { stringResource(R.string.flights_countdown_takes_off, countdownDistanceText(it)) }
    val time = listOfNotNull(countdown, flightDateText(card.departureDate, card.departureDay), card.departure?.time).joinToString(", ")
    val belt = when (val a = model.arrival) {
        is ArrivalMoment.Belt -> a.terminal?.let { stringResource(R.string.flights_arrival_a11y, a.belt, it) } ?: stringResource(R.string.flights_arrival_a11y_no_terminal, a.belt)
        is ArrivalMoment.AwaitingBelt, is ArrivalMoment.Taxiing -> stringResource(R.string.flights_arrival_a11y_pending)
        ArrivalMoment.None -> null
    }
    return stringResource(
        R.string.flights_hero_a11y,
        stringResource(R.string.flights_hero_a11y_prefix),
        card.designator,
        route,
        belt ?: time,
        statusWordText(card.statusWord),
    ) + card.pnr?.let { " " + stringResource(R.string.flights_card_pnr, it) + "." }.orEmpty()
}

/**
 * A simple line from origin to destination with the plane at the fraction flown. The fraction
 * comes from the departure and arrival times, not from the aircraft's position.
 */
@Composable
fun FlightProgressLine(
    progress: Float,
    depCode: String,
    arrCode: String,
    modifier: Modifier = Modifier,
) {
    // Row weights must be positive, so the plane never sits exactly on either end.
    val flown = progress.coerceIn(0.02f, 0.98f)
    val percent = (progress.coerceIn(0f, 1f) * 100).roundToInt()
    val spoken = stringResource(R.string.flights_cd_progress, percent, depCode, arrCode)
    Row(
        modifier = modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = spoken },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text = depCode, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.width(8.dp))
        Row(modifier = Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(flown).height(2.dp).background(MaterialTheme.colorScheme.onSurface))
            Icon(
                painter = painterResource(R.drawable.ic_plane),
                contentDescription = null,
                modifier = Modifier.padding(horizontal = 2.dp).size(18.dp),
                tint = MaterialTheme.colorScheme.onSurface,
            )
            Box(Modifier.weight(1f - flown).height(2.dp).background(FlyTrackTheme.pearl.highlight))
        }
        Spacer(Modifier.width(8.dp))
        Text(text = arrCode, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

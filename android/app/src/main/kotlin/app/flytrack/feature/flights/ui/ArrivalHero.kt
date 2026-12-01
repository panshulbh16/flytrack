package app.flytrack.feature.flights.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.core.time.FlightTimeFormat
import app.flytrack.feature.flights.presentation.ArrivalMoment
import app.flytrack.feature.flights.presentation.FlightCardUiModel
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.motion.FlyHaptics
import app.flytrack.ui.motion.FlyMotion
import app.flytrack.ui.motion.highlightOnChange
import app.flytrack.ui.motion.rememberReducedMotion
import app.flytrack.ui.theme.FlyTrackTheme
import kotlinx.coroutines.launch
import kotlin.time.Instant

/**
 * The landed / baggage-belt block (spec 6.3): "LANDED IN BAREILLY · 13:12", then the belt in huge type, or a calm
 * pending state. When the belt appears while the block is on screen, the numeral eases in (cross-fade only with
 * animations off), a confirm haptic plays and TalkBack hears "Your bags: belt 7", once per flight and belt.
 *
 * @param arrTz the arrival airport's zone (the landing time is shown there)
 * @param onFindBelt opens the arrival terminal map with the belt highlighted; null hides the button
 */
@Composable
fun ArrivalHeroContent(
    card: FlightCardUiModel,
    moment: ArrivalMoment,
    arrTz: String?,
    modifier: Modifier = Modifier,
    onFindBelt: (() -> Unit)? = null,
) {
    if (moment == ArrivalMoment.None) return
    val landedAt: Instant = when (moment) {
        is ArrivalMoment.Belt -> moment.landedAt
        is ArrivalMoment.AwaitingBelt -> moment.landedAt
        is ArrivalMoment.Taxiing -> moment.landedAt
        ArrivalMoment.None -> return
    }
    val landed = FlyTrackTheme.statusColors.landed
    val belt = (moment as? ArrivalMoment.Belt)?.belt
    val terminal = (moment as? ArrivalMoment.Belt)?.terminal
    BeltReveal(card.flightId, belt) { scale, alpha ->
        Column(modifier) {
            // Wraps instead of SectionCaption's single line: a long city (or large text) must never cut the time off.
            Text(
                stringResource(R.string.flights_arrival_landed_in, card.arrCity, FlightTimeFormat.time(landedAt, arrTz)).uppercase(),
                style = FlyTrackTheme.type.caption,
                color = landed.content,
                modifier = Modifier.semantics { heading() },
            )
            Spacer(Modifier.height(2.dp))
            Text(
                stringResource(R.string.flights_arrival_from, card.designator, card.depCity),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(16.dp))
            val spoken = when {
                belt != null && terminal != null -> stringResource(R.string.flights_arrival_a11y, belt, terminal)
                belt != null -> stringResource(R.string.flights_arrival_a11y_no_terminal, belt)
                else -> stringResource(R.string.flights_arrival_a11y_pending)
            }
            Column(Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = spoken; heading() }) {
                Text(
                    stringResource(R.string.flights_arrival_belt_caption).uppercase(),
                    style = FlyTrackTheme.type.caption,
                    color = FlyTrackTheme.accentText,
                )
                val beltStyle = if (LocalDensity.current.fontScale > 1.3f) FlyTrackTheme.type.numeralHero else FlyTrackTheme.type.numeralBelt
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (belt != null) {
                        Text(
                            belt,
                            style = beltStyle,
                            color = MaterialTheme.colorScheme.onSurface,
                            maxLines = 1,
                            modifier = Modifier
                                .graphicsLayer { scaleX = scale; scaleY = scale; this.alpha = alpha }
                                .highlightOnChange(belt),
                        )
                        if ((moment as ArrivalMoment.Belt).isNew) {
                            Spacer(Modifier.width(12.dp))
                            Surface(shape = CircleShape, color = FlyTrackTheme.pearl.highlight, contentColor = MaterialTheme.colorScheme.onSurface) {
                                Text(
                                    stringResource(R.string.flights_chip_new).uppercase(),
                                    style = FlyTrackTheme.type.caption,
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                                )
                            }
                        }
                    } else {
                        Text("—", style = beltStyle, color = FlyTrackTheme.pearl.faint, maxLines = 1)
                    }
                }
                if (belt == null) {
                    Text(
                        stringResource(R.string.flights_arrival_belt_pending),
                        style = MaterialTheme.typography.titleMedium,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                }
            }
            Spacer(Modifier.height(6.dp))
            val under = when (moment) {
                is ArrivalMoment.Belt -> when {
                    moment.terminal != null && card.arrGate != null -> stringResource(R.string.flights_arrival_terminal_gate, moment.terminal, card.arrGate)
                    moment.terminal != null -> stringResource(R.string.flights_arrival_terminal, moment.terminal)
                    card.arrGate != null -> stringResource(R.string.flights_arrival_gate, card.arrGate)
                    else -> null
                }
                is ArrivalMoment.AwaitingBelt -> moment.bagsExpectedAt?.let {
                    stringResource(R.string.flights_arrival_bags_expected, FlightTimeFormat.time(it, arrTz))
                } ?: stringResource(R.string.flights_arrival_bags_usually)
                is ArrivalMoment.Taxiing -> stringResource(R.string.flights_arrival_taxiing)
                ArrivalMoment.None -> null
            }
            under?.let {
                Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (onFindBelt != null && belt != null) {
                Spacer(Modifier.height(14.dp))
                SecondaryButton(
                    text = stringResource(R.string.flights_arrival_find_belt),
                    onClick = onFindBelt,
                    icon = painterResource(R.drawable.ic_terminalmap),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
    }
}

/**
 * Plays the belt reveal once per flight and belt value: only when the belt appears or changes while on screen
 * (never on first appearance), with a haptic and a TalkBack announcement. Haptic and announcement also play with
 * animations off; the motion becomes an instant swap.
 */
@Composable
private fun BeltReveal(flightId: String, belt: String?, content: @Composable (scale: Float, alpha: Float) -> Unit) {
    val reduced = rememberReducedMotion()
    val haptics = LocalHapticFeedback.current
    val view = LocalView.current
    // The first look at a flight records its belt without a reveal; later changes reveal once, whichever screen
    // (home hero or detail) sees them first, so going back to home does not announce the same belt again.
    remember(flightId) { BeltReveals.firstSeen(flightId, belt) }
    val scale = remember { Animatable(1f) }
    val alpha = remember { Animatable(1f) }
    val announcement = belt?.let { stringResource(R.string.flights_arrival_announce, it) }
    LaunchedEffect(flightId, belt) {
        if (!BeltReveals.shouldReveal(flightId, belt)) return@LaunchedEffect
        FlyHaptics.beltRevealed(haptics)
        announcement?.let { view.announceForAccessibility(it) }
        if (!reduced) {
            scale.snapTo(0.92f)
            alpha.snapTo(0f)
            launch { scale.animateTo(1f, FlyMotion.spring()) }
            launch { alpha.animateTo(1f, FlyMotion.standard()) }
        }
    }
    content(scale.value, alpha.value)
}

/**
 * The last belt each flight was seen with, for the whole process: the reveal, haptic and announcement play once
 * per flight and belt value even though the belt shows on both the home hero and the detail screen.
 */
internal object BeltReveals {
    private const val NONE = ""
    private val seen = java.util.concurrent.ConcurrentHashMap<String, String>()

    /** Records [belt] as already known when this flight is seen for the first time. */
    fun firstSeen(flightId: String, belt: String?) {
        seen.putIfAbsent(flightId, belt ?: NONE)
    }

    /** True once for each new non-null belt of [flightId]; records it. */
    fun shouldReveal(flightId: String, belt: String?): Boolean {
        if (belt == null) return false
        val previous = seen.put(flightId, belt)
        return previous != null && previous != belt
    }

    internal fun clear() = seen.clear()
}

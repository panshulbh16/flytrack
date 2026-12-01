package app.flytrack.feature.calendarimport

import android.content.Context
import android.os.Build
import android.provider.Settings
import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.core.model.UserProfile
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SecondaryButton
import kotlinx.coroutines.launch
import java.text.NumberFormat

/** Android's "Remove animations" (animator duration scale 0): the finish state then shows its final numbers at once. */
internal fun animationsOff(context: Context): Boolean =
    try {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    } catch (e: SecurityException) {
        false
    }

/** Section 5.5: the celebratory end of a run (also after a Stop). */
@Composable
fun CalendarImportFinish(
    finish: FinishState,
    modifier: Modifier,
    onOpenPassport: () -> Unit,
    onDone: () -> Unit,
    onReviewRest: () -> Unit,
) {
    val context = LocalContext.current
    val view = LocalView.current
    // Once per finish: a rotation or a return from Passport shows the final state without celebrating again.
    var celebrated by rememberSaveable(finish) { mutableStateOf(false) }
    val still = remember { animationsOff(context) } || celebrated
    val check = remember { Animatable(if (still) 1f else 0f) }
    val count = remember { Animatable(if (still) 1f else 0f) }
    LaunchedEffect(finish) {
        if (celebrated) return@LaunchedEffect
        celebrated = true
        // The haptic is not motion: it plays even with animations off. CONFIRM exists from API 30.
        if (finish.counts.anything && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            view.performHapticFeedback(HapticFeedbackConstants.CONFIRM)
        }
        if (!still) {
            launch { check.animateTo(1f, tween(durationMillis = 300, easing = FastOutSlowInEasing)) }
            launch { count.animateTo(1f, tween(durationMillis = 600, easing = FastOutSlowInEasing)) }
        }
    }
    val counts = finish.counts
    val upsellsHidden = LocalUpsellsHidden.current
    Column(
        modifier.verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Surface(
            shape = CircleShape,
            color = MaterialTheme.colorScheme.primaryContainer,
            modifier = Modifier.size(88.dp).scale(check.value),
        ) {
            Icon(
                painterResource(if (counts.anything) R.drawable.ic_check else R.drawable.ic_calendar),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onPrimaryContainer,
                modifier = Modifier.padding(24.dp),
            )
        }
        Spacer(Modifier.height(20.dp))
        Text(
            stringResource(if (counts.anything) R.string.calendarimport_done_title else R.string.calendarimport_done_nothing_title),
            style = MaterialTheme.typography.headlineSmall,
            textAlign = TextAlign.Center,
            modifier = Modifier.semantics { heading() },
        )
        Spacer(Modifier.height(12.dp))
        val lines = listOfNotNull(
            counts.tracked.takeIf { it > 0 }?.let { pluralStringResource(R.plurals.calendarimport_done_tracked, it, it) },
            counts.added.takeIf { it > 0 }?.let { pluralStringResource(R.plurals.calendarimport_done_added, it, it) },
            counts.pick.takeIf { it > 0 }?.let { pluralStringResource(R.plurals.calendarimport_done_pick, it, it) },
            // Crew mode hides the free-plan upsell, so the rows it would name count as "couldn't be added yet".
            (counts.retry + if (upsellsHidden) counts.needsPro else 0).takeIf { it > 0 }
                ?.let { pluralStringResource(R.plurals.calendarimport_done_retry, it, it) },
        )
        lines.forEach { line ->
            Text(line, style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center, modifier = Modifier.padding(vertical = 2.dp))
        }
        // Pro tiers: the free plan's limit stopped the run. An upsell, not an error (never in crew mode).
        if (counts.needsPro > 0 && !upsellsHidden) {
            Spacer(Modifier.height(16.dp))
            FreeLimitUpsell(waiting = counts.needsPro)
        }
        finish.teaser?.let { teaser ->
            Spacer(Modifier.height(24.dp))
            Text(
                stringResource(R.string.calendarimport_done_passport_caption),
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(4.dp))
            Text(
                teaserText(teaser, count.value),
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.primary,
                textAlign = TextAlign.Center,
            )
        }
        Spacer(Modifier.height(28.dp))
        PrimaryButton(text = stringResource(R.string.calendarimport_done_open_passport), onClick = onOpenPassport, modifier = Modifier.fillMaxWidth())
        Spacer(Modifier.height(8.dp))
        SecondaryButton(text = stringResource(R.string.calendarimport_done_close), onClick = onDone, modifier = Modifier.fillMaxWidth())
        if (counts.pick > 0 || counts.retry > 0 || counts.needsPro > 0 || finish.moreLeft) {
            TextButton(onClick = onReviewRest, modifier = Modifier.padding(top = 8.dp)) {
                Text(stringResource(R.string.calendarimport_done_review))
            }
        }
    }
}

/** "2 flights not tracked yet": the same tertiary card as the other Pro upsells; opens the paywall. */
@Composable
private fun FreeLimitUpsell(waiting: Int) {
    val paywall = LocalPaywallLauncher.current
    val limit = UserProfile.FREE_TRACKING_LIMIT
    Surface(
        onClick = paywall::openPaywall,
        modifier = Modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.tertiaryContainer,
        contentColor = MaterialTheme.colorScheme.onTertiaryContainer,
    ) {
        Column(Modifier.padding(16.dp)) {
            Text(pluralStringResource(R.plurals.calendarimport_free_limit_title, waiting, waiting), style = MaterialTheme.typography.titleMedium)
            Spacer(Modifier.height(4.dp))
            Text(pluralStringResource(R.plurals.calendarimport_free_limit_body, limit, limit), style = MaterialTheme.typography.bodyMedium)
            Spacer(Modifier.height(10.dp))
            Text(stringResource(R.string.billing_action_see_plans), style = MaterialTheme.typography.labelLarge)
        }
    }
}

/** "47 flights · 82,000 km · 19 airports", each number at [progress] (0..1) of its value while counting up. */
@Composable
private fun teaserText(teaser: PassportTeaser, progress: Float): String {
    val numbers = remember { NumberFormat.getIntegerInstance() }
    fun at(value: Int): Int = if (progress >= 1f) value else (value * progress).toInt()
    val flights = at(teaser.flights)
    val airports = at(teaser.airports)
    return listOf(
        pluralStringResource(R.plurals.calendarimport_stat_flights, teaser.flights, numbers.format(flights)),
        stringResource(R.string.calendarimport_stat_km, numbers.format(at(teaser.distanceKm))),
        pluralStringResource(R.plurals.calendarimport_stat_airports, teaser.airports, numbers.format(airports)),
    ).joinToString(" · ")
}

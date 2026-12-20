package app.flytrack.feature.intel

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.core.model.DELAY_THRESHOLD_MINUTES
import app.flytrack.core.time.MilestoneTime
import app.flytrack.core.time.label
import app.flytrack.core.time.spokenLabel
import app.flytrack.feature.billing.ui.LocalPaywallLauncher
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.feature.flights.ui.minutesAmountText
import app.flytrack.ui.components.FlyCard
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.components.relativeDayText
import app.flytrack.ui.components.relativeTimeText
import app.flytrack.ui.motion.FlyHaptics
import app.flytrack.ui.motion.FlyMotion
import app.flytrack.ui.motion.PulsingDot
import app.flytrack.ui.motion.highlightOnChange
import app.flytrack.ui.motion.rememberReducedMotion
import app.flytrack.ui.nav.LocalAppNavigator
import app.flytrack.core.time.RelativeDay
import app.flytrack.ui.theme.FlyTrackTheme
import kotlin.time.Clock
import kotlin.time.Instant

// The collapsible timeline tree on the flight detail screen (docs/UI_LIVELY_SPEC.md 4.4-4.6). One card, four
// journey stages; exactly one opens by itself for the flight's phase, and the user's own choices stick.

/** Placeholder height while the first answer loads, so the blocks below do not jump. */
private val PLACEHOLDER_HEIGHT = 132.dp

@Composable
fun TimelineTreeCard(
    state: FlightIntelUiState,
    flightId: String,
    modifier: Modifier = Modifier,
    now: Instant = Clock.System.now(),
) {
    val tree = state.tree
    if (tree == null) {
        if (state.timelineLoading) TimelinePlaceholder(modifier)
        return
    }
    if (tree.groups.isEmpty()) return
    // Per flight, while the screen lives: kind name -> expanded. Anything not overridden follows the phase.
    var overrides by rememberSaveable(flightId) { mutableStateOf(mapOf<String, Boolean>()) }
    fun expanded(kind: TimelineGroupKind) = overrides[kind.name] ?: (kind == tree.autoExpanded)
    val allExpanded = tree.groups.all { expanded(it.kind) }
    val haptics = LocalHapticFeedback.current

    FlyCard(modifier.padding(top = 16.dp), contentPadding = androidx.compose.foundation.layout.PaddingValues(start = 16.dp, top = 8.dp, end = 8.dp, bottom = 12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionCaption(stringResource(R.string.intel_timeline_title), modifier = Modifier.weight(1f))
            TextButton(onClick = {
                FlyHaptics.timelineToggle(haptics)
                overrides = tree.groups.associate { it.kind.name to !allExpanded }
            }) {
                Text(stringResource(if (allExpanded) R.string.intel_timeline_collapse_all else R.string.intel_timeline_expand_all))
            }
        }
        tree.groups.forEachIndexed { index, group ->
            val open = expanded(group.kind)
            TimelineGroupHeader(
                group = group,
                title = groupTitle(group.kind, state),
                expanded = open,
                pulsing = state.pulsingGroup == group.kind,
                isFirst = index == 0,
                isLast = index == tree.groups.lastIndex && !open,
                now = now,
                onToggle = {
                    FlyHaptics.timelineToggle(haptics)
                    overrides = overrides + (group.kind.name to !open)
                },
            )
            TimelineChildren(group, open, isLastGroup = index == tree.groups.lastIndex, state = state, flightId = flightId)
        }
        state.timeline?.blockMinutes?.let {
            Text(
                stringResource(R.string.intel_timeline_block, minutesAmountText(it)),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 8.dp, end = 8.dp),
            )
        }
        if (state.timeline?.hasProDetail == false && !LocalUpsellsHidden.current) {
            // Free users get the milestones; one quiet line says what Pro adds.
            val launcher = LocalPaywallLauncher.current
            Text(
                stringResource(R.string.intel_timeline_pro_hint),
                style = MaterialTheme.typography.bodySmall,
                color = FlyTrackTheme.accentText,
                modifier = Modifier
                    .padding(top = 4.dp)
                    .defaultMinSize(minHeight = 48.dp)
                    .clickable(role = Role.Button, onClick = launcher::openPaywall)
                    .padding(vertical = 8.dp),
            )
        }
    }
}

@Composable
private fun groupTitle(kind: TimelineGroupKind, state: FlightIntelUiState): String = when (kind) {
    TimelineGroupKind.BEFORE_YOU_FLY -> stringResource(R.string.intel_timeline_group_before)
    TimelineGroupKind.AT_DEPARTURE -> stringResource(R.string.intel_timeline_group_at, state.depCity)
    TimelineGroupKind.IN_THE_AIR -> stringResource(R.string.intel_timeline_group_air)
    TimelineGroupKind.AT_ARRIVAL -> stringResource(R.string.intel_timeline_group_at, state.arrCity)
    TimelineGroupKind.CANCELLED -> stringResource(R.string.intel_timeline_cancelled)
}

private fun groupIcon(kind: TimelineGroupKind): Int = when (kind) {
    TimelineGroupKind.BEFORE_YOU_FLY -> R.drawable.ic_ticket
    TimelineGroupKind.AT_DEPARTURE -> R.drawable.ic_gate
    TimelineGroupKind.IN_THE_AIR -> R.drawable.ic_takeoff
    TimelineGroupKind.AT_ARRIVAL -> R.drawable.ic_baggage
    TimelineGroupKind.CANCELLED -> R.drawable.ic_warning
}

/** A summary time: its date only when it is not today at that airport (spec 4.2). */
private fun MilestoneTime.summaryLabel(now: Instant): String = relativeToToday(now).label()

@Composable
fun timelineSummaryText(summary: TimelineSummary, now: Instant): AnnotatedString {
    val delayed = FlyTrackTheme.statusColors.delayed.content
    fun plain(text: String) = AnnotatedString(text)
    return when (summary) {
        is TimelineSummary.CheckinOpen -> plain(
            summary.closes?.let { stringResource(R.string.intel_timeline_sum_checkin_open_closes, it.summaryLabel(now)) }
                ?: stringResource(R.string.intel_timeline_sum_checkin_open),
        )
        TimelineSummary.CheckinOpened -> plain(stringResource(R.string.intel_timeline_sum_checkin_opened))
        TimelineSummary.CheckinClosed -> plain(stringResource(R.string.intel_timeline_sum_checkin_closed))
        is TimelineSummary.CheckinOpens -> plain(
            if (summary.day == RelativeDay.Today) {
                stringResource(R.string.intel_timeline_sum_checkin_opens, summary.time.summaryLabel(now))
            } else {
                stringResource(R.string.intel_timeline_sum_checkin_opens_rel, summary.time.summaryLabel(now), relativeDayText(summary.day))
            },
        )
        TimelineSummary.CheckinUnknown -> plain(stringResource(R.string.intel_timeline_sum_checkin_unknown))
        is TimelineSummary.GateClosed -> plain(
            summary.gate?.let { stringResource(R.string.intel_timeline_sum_gate_closed_gate, it) } ?: stringResource(R.string.intel_timeline_sum_gate_closed),
        )
        is TimelineSummary.Boarding -> plain(
            summary.gate?.let { stringResource(R.string.intel_timeline_sum_boarding_gate, it) } ?: stringResource(R.string.intel_timeline_sum_boarding),
        )
        is TimelineSummary.Gate -> plain(
            summary.terminal?.let { stringResource(R.string.intel_timeline_sum_gate_terminal, summary.gate, it) }
                ?: stringResource(R.string.intel_timeline_sum_gate, summary.gate),
        )
        is TimelineSummary.GateUnknown -> plain(
            summary.terminal?.let { stringResource(R.string.intel_timeline_sum_gate_unknown_terminal, it) }
                ?: stringResource(R.string.intel_timeline_sum_gate_unknown),
        )
        is TimelineSummary.Diverted -> plain(
            summary.to?.let { stringResource(R.string.intel_timeline_sum_diverted_to, it) } ?: stringResource(R.string.intel_timeline_sum_diverted),
        )
        is TimelineSummary.Flown -> plain(
            listOfNotNull(summary.takeoff?.summaryLabel(now), summary.landing?.summaryLabel(now)).joinToString(" → "),
        )
        TimelineSummary.ArrivalUnconfirmed -> plain(stringResource(R.string.flights_word_arrival_unconfirmed))
        is TimelineSummary.InAir -> {
            val landing = summary.landing?.summaryLabel(now)
            val rel = summary.landsIn?.let { relativeTimeText(it) }
            plain(
                when {
                    rel != null && landing != null -> stringResource(R.string.intel_timeline_sum_lands_in, rel, landing)
                    // No time left to count: "Lands 13:20" (same as iOS), never a bare time.
                    landing != null -> stringResource(R.string.flights_countdown_lands, landing)
                    else -> stringResource(R.string.intel_timeline_group_air)
                },
            )
        }
        is TimelineSummary.Planned -> {
            val base = stringResource(
                R.string.intel_timeline_sum_planned,
                summary.departs?.summaryLabel(now) ?: stringResource(R.string.flights_time_unknown),
                summary.lands?.summaryLabel(now) ?: stringResource(R.string.flights_time_unknown),
            )
            val delay = summary.arrivalDelayMin
            val note = when {
                delay == null || delay == 0 -> null
                delay > 0 -> stringResource(R.string.intel_timeline_sum_min_late, delay)
                else -> stringResource(R.string.intel_timeline_sum_min_early, -delay)
            }
            buildAnnotatedString {
                append(base)
                if (note != null) {
                    append(" · ")
                    // Under the 15-minute threshold a delay is not shouted: muted, like the card's "No changes".
                    if (delay != null && delay >= DELAY_THRESHOLD_MINUTES) withStyle(SpanStyle(color = delayed)) { append(note) } else append(note)
                }
            }
        }
        is TimelineSummary.Arrived -> plain(
            when {
                summary.atGate != null && summary.belt != null -> stringResource(
                    R.string.intel_timeline_sum_joined,
                    stringResource(R.string.intel_timeline_sum_at_gate, summary.atGate.summaryLabel(now)),
                    stringResource(R.string.intel_timeline_sum_belt, summary.belt),
                )
                summary.atGate != null -> stringResource(
                    R.string.intel_timeline_sum_joined,
                    stringResource(R.string.intel_timeline_sum_at_gate, summary.atGate.summaryLabel(now)),
                    stringResource(R.string.intel_timeline_sum_belt_pending),
                )
                summary.belt != null -> stringResource(R.string.intel_timeline_sum_belt, summary.belt)
                else -> stringResource(R.string.intel_timeline_sum_belt_pending)
            },
        )
        TimelineSummary.BeltPending -> plain(stringResource(R.string.intel_timeline_sum_belt_pending))
        TimelineSummary.BeltAfterLanding -> plain(stringResource(R.string.intel_timeline_sum_belt_after_landing))
        TimelineSummary.Cancelled -> plain(stringResource(R.string.intel_timeline_sum_cancelled))
    }
}

@Composable
private fun TimelineGroupHeader(
    group: TimelineGroupUiModel,
    title: String,
    expanded: Boolean,
    pulsing: Boolean,
    isFirst: Boolean,
    isLast: Boolean,
    now: Instant,
    onToggle: () -> Unit,
) {
    val reduced = rememberReducedMotion()
    val summary = timelineSummaryText(group.summary, now)
    val counts = stringResource(R.string.intel_timeline_steps_done, group.doneCount, group.total)
    val spoken = stringResource(R.string.intel_timeline_a11y_group, title, summary.text, counts)
    val stateText = stringResource(if (expanded) R.string.intel_timeline_expanded else R.string.intel_timeline_collapsed)
    val actionLabel = stringResource(if (expanded) R.string.intel_timeline_collapse else R.string.intel_timeline_expand)
    val chevron by animateFloatAsState(if (expanded) 90f else 0f, if (reduced) snap() else FlyMotion.standard(), label = "chevron")
    val colors = FlyTrackTheme.statusColors
    val pearl = FlyTrackTheme.pearl
    val spineDone = colors.onTime.dot
    val hairline = MaterialTheme.colorScheme.outlineVariant
    Row(
        Modifier
            .fillMaxWidth()
            .height(IntrinsicSize.Min)
            .defaultMinSize(minHeight = 56.dp)
            .clickable(onClick = onToggle)
            .clearAndSetSemantics {
                role = Role.Button
                contentDescription = spoken
                stateDescription = stateText
                onClick(label = actionLabel) { onToggle(); true }
            }
            .highlightOnChange(group.state),
    ) {
        // The spine runs through the state glyphs of all groups.
        Box(Modifier.width(28.dp).fillMaxHeight(), contentAlignment = Alignment.TopCenter) {
            Canvas(Modifier.width(28.dp).fillMaxHeight()) {
                val x = size.width / 2
                val glyphY = 22.dp.toPx()
                val up = if (group.state == TimelineGroupState.DONE || group.state == TimelineGroupState.NOW) spineDone else hairline
                val down = if (group.state == TimelineGroupState.DONE) spineDone else hairline
                if (!isFirst) drawLine(up, Offset(x, 0f), Offset(x, glyphY - 8.dp.toPx()), strokeWidth = if (up == hairline) 1.dp.toPx() else 2.dp.toPx())
                if (!isLast) drawLine(down, Offset(x, glyphY + 8.dp.toPx()), Offset(x, size.height), strokeWidth = if (down == hairline) 1.dp.toPx() else 2.dp.toPx())
            }
            Box(Modifier.padding(top = 12.dp).size(20.dp), contentAlignment = Alignment.Center) {
                when (group.state) {
                    TimelineGroupState.DONE -> Box(Modifier.size(16.dp).background(spineDone, CircleShape), contentAlignment = Alignment.Center) {
                        Icon(painterResource(R.drawable.ic_check), contentDescription = null, tint = MaterialTheme.colorScheme.surfaceContainerLow, modifier = Modifier.size(11.dp))
                    }
                    TimelineGroupState.NOW -> if (group.kind == TimelineGroupKind.CANCELLED) {
                        Box(Modifier.size(10.dp).background(colors.cancelled.dot, CircleShape))
                    } else {
                        PulsingDot(colors.active.dot, active = pulsing, dotSize = 10.dp)
                    }
                    TimelineGroupState.NEXT -> {
                        val ink = MaterialTheme.colorScheme.onSurface
                        Canvas(Modifier.size(10.dp)) { drawCircle(ink, style = Stroke(1.5.dp.toPx())) }
                    }
                    TimelineGroupState.LATER -> {
                        val outline = MaterialTheme.colorScheme.outline
                        Canvas(Modifier.size(10.dp)) { drawCircle(outline, style = Stroke(1.5.dp.toPx())) }
                    }
                }
            }
        }
        Spacer(Modifier.width(4.dp))
        Icon(
            painterResource(groupIcon(group.kind)),
            contentDescription = null,
            tint = pearl.accentLine,
            modifier = Modifier.padding(top = 14.dp).size(18.dp),
        )
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f).padding(vertical = 10.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurface)
            // Wraps, never truncates.
            Text(summary, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (group.kind != TimelineGroupKind.CANCELLED) {
            Text(
                "${group.doneCount}/${group.total}",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 14.dp, start = 8.dp),
            )
        }
        Icon(
            painterResource(R.drawable.ic_chevron_right),
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 12.dp, start = 4.dp, end = 4.dp).size(20.dp).rotate(chevron),
        )
    }
}

@Composable
private fun TimelineChildren(group: TimelineGroupUiModel, expanded: Boolean, isLastGroup: Boolean, state: FlightIntelUiState, flightId: String) {
    val reduced = rememberReducedMotion()
    AnimatedVisibility(
        visible = expanded,
        enter = if (reduced) fadeIn(snap()) else expandVertically(tween(250, easing = FlyMotion.Standard)) + fadeIn(tween(200)),
        exit = if (reduced) fadeOut(snap()) else shrinkVertically(tween(250, easing = FlyMotion.Standard)) + fadeOut(tween(150)),
    ) {
        Column {
            group.rows.forEachIndexed { index, row ->
                TimelineChildRow(
                    row = row,
                    isLast = isLastGroup && index == group.rows.lastIndex,
                    nextReached = group.rows.getOrNull(index + 1)?.state?.let { it != TimelineState.NEXT },
                    state = state,
                    flightId = flightId,
                )
            }
        }
    }
}

@Composable
private fun TimelineChildRow(row: TimelineRowUiModel, isLast: Boolean, nextReached: Boolean?, state: FlightIntelUiState, flightId: String) {
    val reduced = rememberReducedMotion()
    val colors = FlyTrackTheme.statusColors
    val reached = row.state != TimelineState.NEXT
    val target = when (row.state) {
        TimelineState.DONE -> colors.onTime.dot
        TimelineState.CURRENT -> colors.active.dot
        TimelineState.NEXT -> MaterialTheme.colorScheme.outline
    }
    val dotColor by animateColorAsState(target, if (reduced) snap() else FlyMotion.standard(), label = "dot")
    val hairline = MaterialTheme.colorScheme.outlineVariant
    val lineBelow = when {
        nextReached == true -> colors.onTime.dot
        reached && nextReached == false -> hairline
        else -> hairline
    }
    val label = timelineLabel(row.key)
    val stateWord = stringResource(
        when (row.state) {
            TimelineState.DONE -> R.string.intel_timeline_a11y_done
            TimelineState.CURRENT -> R.string.intel_timeline_a11y_now
            TimelineState.NEXT -> R.string.intel_timeline_a11y_expected
        },
    )
    val spokenTime = row.time?.spokenLabel()
    val facts = row.facts.map { it to timelineFactText(it) }
    val head = if (spokenTime != null) stringResource(R.string.intel_timeline_a11y_row, label, spokenTime, stateWord) else stringResource(R.string.intel_timeline_sum_joined, label, stateWord)
    val spoken = (listOf(head) + facts.map { it.second }).joinToString(". ")
    val navigator = LocalAppNavigator.current
    val gate = row.facts.firstNotNullOfOrNull { (it as? TimelineFact.Gate)?.gate }
    val belt = row.facts.firstNotNullOfOrNull { (it as? TimelineFact.Belt)?.belt }
    // Only where a destination already exists: the terminal map with the gate or the belt highlighted.
    val onClick: (() -> Unit)? = when {
        gate != null && row.key in GATE_KEYS -> { { navigator.openTerminalMap(state.depIata, gate = gate, flightId = flightId) } }
        gate != null && row.key == TimelineKey.AT_GATE -> { { navigator.openTerminalMap(state.arrIata, gate = gate, flightId = flightId) } }
        belt != null -> { { navigator.openTerminalMap(state.arrIata, belt = belt, flightId = flightId) } }
        else -> null
    }
    val openLabel = stringResource(R.string.intel_timeline_open_map)
    val large = LocalDensity.current.fontScale > 1.3f
    Row(
        Modifier
            .fillMaxWidth()
            // A tappable row is at least 48dp tall (before the intrinsic height, which respects it).
            .then(if (onClick != null) Modifier.heightIn(min = 48.dp) else Modifier)
            .height(IntrinsicSize.Min)
            .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClickLabel = openLabel, onClick = onClick) else Modifier)
            .clearAndSetSemantics {
                contentDescription = spoken
                if (onClick != null) {
                    role = Role.Button
                    onClick(label = openLabel) { onClick(); true }
                }
            }
            .highlightOnChange(row.state),
    ) {
        // Spine (continues from the group glyph above).
        Canvas(Modifier.width(28.dp).fillMaxHeight()) {
            val x = size.width / 2
            val dotY = 14.dp.toPx()
            val r = if (row.state == TimelineState.CURRENT) 5.dp.toPx() else 4.dp.toPx()
            drawLine(if (reached) colors.onTime.dot else hairline, Offset(x, 0f), Offset(x, dotY - r), strokeWidth = if (reached) 2.dp.toPx() else 1.dp.toPx())
            if (!isLast) drawLine(lineBelow, Offset(x, dotY + r), Offset(x, size.height), strokeWidth = if (lineBelow == hairline) 1.dp.toPx() else 2.dp.toPx())
            if (reached) drawCircle(dotColor, r, Offset(x + 0f, dotY)) else drawCircle(dotColor, r, Offset(x, dotY), style = Stroke(1.5.dp.toPx()))
        }
        Spacer(Modifier.width(32.dp))
        Column(Modifier.weight(1f).padding(top = 4.dp, bottom = 10.dp, end = 8.dp)) {
            Row(verticalAlignment = Alignment.Top) {
                Text(
                    label,
                    style = MaterialTheme.typography.bodyLarge,
                    fontWeight = if (row.state == TimelineState.CURRENT) FontWeight.SemiBold else null,
                    color = if (reached) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
                if (!large) row.time?.let { TimeLabel(it, reached) }
                if (onClick != null) {
                    Icon(
                        painterResource(R.drawable.ic_chevron_right),
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(start = 4.dp).size(18.dp),
                    )
                }
            }
            if (large) row.time?.let { TimeLabel(it, reached) }
            facts.forEach { (fact, text) ->
                val delayed = fact is TimelineFact.Delay && fact.minutes >= DELAY_THRESHOLD_MINUTES
                Text(
                    text,
                    style = MaterialTheme.typography.bodySmall,
                    color = if (delayed) colors.delayed.content else MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

private val GATE_KEYS = setOf(TimelineKey.GATE_ASSIGNED, TimelineKey.BOARDING, TimelineKey.GATE_CLOSED)

@Composable
private fun TimeLabel(time: MilestoneTime, reached: Boolean) {
    // Done/current in ink, expected in muted. No "Expected" word: the hollow dot says it.
    Text(
        time.label(),
        style = MaterialTheme.typography.bodyLarge,
        color = if (reached) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
private fun TimelinePlaceholder(modifier: Modifier) {
    val fill = MaterialTheme.colorScheme.surfaceContainer
    FlyCard(modifier.padding(top = 16.dp).heightIn(min = PLACEHOLDER_HEIGHT)) {
        SectionCaption(stringResource(R.string.intel_timeline_title))
        Spacer(Modifier.height(12.dp))
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.clearAndSetSemantics {}) {
            repeat(3) { i ->
                Box(Modifier.fillMaxWidth(if (i == 1) 0.6f else 0.8f).height(16.dp).background(fill, RoundedCornerShape(8.dp)))
            }
        }
    }
}

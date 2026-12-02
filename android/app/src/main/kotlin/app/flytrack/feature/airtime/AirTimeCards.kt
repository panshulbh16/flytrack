package app.flytrack.feature.airtime

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathOperation
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.flytrack.R
import app.flytrack.feature.billing.ui.LocalCrewMode
import app.flytrack.feature.billing.ui.LocalUpsellsHidden
import app.flytrack.feature.passport.PassportScope
import app.flytrack.feature.passport.blockHours
import app.flytrack.ui.components.FlyCard
import app.flytrack.ui.motion.RollingText
import app.flytrack.ui.theme.FlyTrackTheme
import java.text.NumberFormat

// The building blocks every Air Time surface shares (docs/AIR_TIME_SPEC.md section 2): the year chips, the
// stub card with its perforation, the field grid, the Pro prompt and the small row button. The look is a
// flight log laid out as boarding-pass stubs, in the app's own Midnight & Pearl tokens.

/** [AirTimeWords] read from the string resources. */
@Composable
fun rememberAirTimeWords(): AirTimeWords {
    val dh = stringResource(R.string.airtime_time_dh)
    val hm = stringResource(R.string.airtime_time_hm)
    val m = stringResource(R.string.airtime_time_m)
    val unitH = stringResource(R.string.airtime_unit_h)
    val unitMin = stringResource(R.string.airtime_unit_min)
    val hMin = stringResource(R.string.airtime_duration_h_min)
    return remember(dh, hm, m, unitH, unitMin, hMin) {
        object : AirTimeWords {
            override fun daysHours(days: Int, hours: Int) = dh.format(days, hours)
            override fun hoursMinutes(hours: Int, minutes: Int) = hm.format(hours, minutes)
            override fun minutesOnly(minutes: Int) = m.format(minutes)
            override fun unitHours(hours: Int) = unitH.format(hours)
            override fun unitMinutes(minutes: Int) = unitMin.format(minutes)
            override fun hoursAndMinutes(hours: Int, minutes: Int) = hMin.format(hours, minutes)
        }
    }
}

/** At large text sizes grids become one column and rows stack (spec 10.2). */
@Composable
fun isLargeText(): Boolean = LocalDensity.current.fontScale >= 1.3f

/** The scope line of a card: "All time", "Last 12 months" or the year. */
@Composable
fun scopeLine(scope: PassportScope, year: Int): String = when (scope) {
    PassportScope.ALL -> stringResource(R.string.passport_tab_overview_all)
    PassportScope.LAST_12_MONTHS -> stringResource(R.string.passport_tab_overview_last12)
    PassportScope.YEAR -> year.toString()
}

// ---- year chips ----------------------------------------------------------------------------------------

/**
 * The year chips: the overview first, then each year, newest first. One horizontally scrolling row that
 * never wraps. A locked year (free plan) shows a small lock and can still be selected.
 */
@Composable
fun YearChips(
    chips: List<AirTimeChip>,
    selectedYear: Int?,
    onSelect: (Int?) -> Unit,
    modifier: Modifier = Modifier,
    /** False until the first answer arrived: grey placeholders. */
    known: Boolean = true,
) {
    val haptics = LocalHapticFeedback.current
    LazyRow(
        modifier = modifier.fillMaxWidth(),
        contentPadding = PaddingValues(horizontal = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (!known) {
            items(5) { index ->
                Box(Modifier.height(48.dp), contentAlignment = Alignment.Center) {
                    SkeletonBlock(width = if (index == 0) 96.dp else 56.dp, height = 36.dp, shape = MaterialTheme.shapes.small)
                }
            }
            return@LazyRow
        }
        items(chips, key = { it.year ?: 0 }) { chip ->
            val selected = chip.year == selectedYear
            val label = when (chip.kind) {
                ChipKind.ALL -> stringResource(R.string.passport_tab_overview_all)
                ChipKind.LAST12 -> stringResource(R.string.passport_tab_overview_last12)
                ChipKind.YEAR -> chip.year.toString()
            }
            val spoken = if (chip.locked && chip.year != null) stringResource(R.string.airtime_chip_locked_a11y, chip.year) else label
            // A 36dp chip inside a 48dp target.
            Box(
                Modifier
                    .height(48.dp)
                    .selectable(
                        selected = selected,
                        role = Role.Tab,
                        onClick = {
                            if (!selected) haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                            onSelect(chip.year)
                        },
                    )
                    .clearAndSetSemantics { contentDescription = spoken }
                    .padding(vertical = 6.dp)
                    .clip(MaterialTheme.shapes.small)
                    .background(if (selected) MaterialTheme.colorScheme.primary else Color.Transparent)
                    .padding(horizontal = 14.dp),
                contentAlignment = Alignment.Center,
            ) {
                val content = if (selected) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurfaceVariant
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (chip.locked) {
                        Icon(
                            painterResource(R.drawable.ic_lock),
                            contentDescription = null,
                            tint = if (selected) content else FlyTrackTheme.pearl.faint,
                            modifier = Modifier.size(12.dp),
                        )
                        Spacer(Modifier.width(4.dp))
                    }
                    Text(label, style = MaterialTheme.typography.titleMedium, color = content, maxLines = 1, softWrap = false)
                }
            }
        }
    }
}

// ---- stub card -----------------------------------------------------------------------------------------

private val StubRadius = 20.dp
private val NotchRadius = 8.dp

/** A rounded card with a half-circle notch cut out of each side at [notchY] (px from the top). */
private class StubShape(private val notchY: Float, private val radius: Dp, private val notch: Dp) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline {
        val r = with(density) { radius.toPx() }
        val body = Path().apply { addRoundRect(RoundRect(Rect(Offset.Zero, size), CornerRadius(r))) }
        if (notchY <= 0f || notchY >= size.height) return Outline.Generic(body)
        val n = with(density) { notch.toPx() }
        val notches = Path().apply {
            addOval(Rect(Offset(0f, notchY), n))
            addOval(Rect(Offset(size.width, notchY), n))
        }
        return Outline.Generic(Path().apply { op(body, notches, PathOperation.Difference) })
    }
}

/**
 * The stub card: a hero card cut into two parts by a perforation, a dashed line that runs edge to edge with
 * a half-circle notch at each end (the notch shows the screen behind). [top] and [bottom] get 20dp padding.
 */
@Composable
fun StubCard(
    modifier: Modifier = Modifier,
    top: @Composable ColumnScope.() -> Unit,
    bottom: @Composable ColumnScope.() -> Unit,
) {
    val pearl = FlyTrackTheme.pearl
    var notchY by remember { mutableFloatStateOf(0f) }
    val shape = remember(notchY) { StubShape(notchY, StubRadius, NotchRadius) }
    val shadow = if (pearl.isDark) {
        Modifier
    } else {
        // The plain rounded outline casts the shadow: a notched outline is not convex, which older phones cannot shadow.
        Modifier.shadow(8.dp, RoundedCornerShape(StubRadius), ambientColor = pearl.shadow.copy(alpha = 0.08f), spotColor = pearl.shadow.copy(alpha = 0.08f))
    }
    Column(
        modifier
            .fillMaxWidth()
            .then(shadow)
            .clip(shape)
            .background(MaterialTheme.colorScheme.surfaceContainerLow)
            .border(1.dp, MaterialTheme.colorScheme.outlineVariant, shape),
    ) {
        Column(Modifier.fillMaxWidth().padding(20.dp), content = top)
        Perforation(Modifier.onPlaced { notchY = it.positionInParent().y + it.size.height / 2f })
        Column(Modifier.fillMaxWidth().padding(20.dp), content = bottom)
    }
}

/** The dashed line between the two parts of a stub card: 1dp, dash 4, gap 4. Decorative. */
@Composable
fun Perforation(modifier: Modifier = Modifier, color: Color = MaterialTheme.colorScheme.outlineVariant) {
    Canvas(modifier.fillMaxWidth().height(1.dp).clearAndSetSemantics {}) {
        val inset = NotchRadius.toPx() + 4.dp.toPx()
        drawLine(
            color = color,
            start = Offset(inset, size.height / 2),
            end = Offset(size.width - inset, size.height / 2),
            strokeWidth = 1.dp.toPx(),
            pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 4.dp.toPx())),
        )
    }
}

// ---- fields --------------------------------------------------------------------------------------------

/** One boarding-pass field: a small label over a value, with an optional sub-line. */
data class AirTimeField(val label: String, val value: String, val sub: String? = null)

/** The summary fields of [airTime], in display order. With [withTime], time in the air comes first. */
@Composable
fun airTimeFields(airTime: AirTime, withTime: Boolean = false): List<AirTimeField> {
    val numbers = remember { NumberFormat.getIntegerInstance() }
    val core = airTime.core
    val words = rememberAirTimeWords()
    return buildList {
        if (withTime) add(AirTimeField(stringResource(R.string.airtime_time_label), airTimeText(core.airborneMinutes, words)))
        add(
            AirTimeField(
                stringResource(R.string.passport_tile_flights),
                numbers.format(core.flights),
                if (airTime.longHaul > 0) pluralStringResource(R.plurals.airtime_long_haul, airTime.longHaul, airTime.longHaul) else null,
            ),
        )
        add(
            AirTimeField(
                stringResource(R.string.airtime_field_distance),
                stringResource(R.string.airtime_distance_km, numbers.format(core.distanceKm)),
                if (showsEarthLaps(airTime.earthLaps)) stringResource(R.string.airtime_earth_laps, earthLapsText(airTime.earthLaps)) else null,
            ),
        )
        add(AirTimeField(stringResource(R.string.passport_tile_airports), numbers.format(core.airports.size)))
        add(AirTimeField(stringResource(R.string.passport_tile_airlines), numbers.format(core.airlines.size)))
        add(AirTimeField(stringResource(R.string.passport_tile_countries), numbers.format(core.countries.size)))
        // Crew mode also counts gate-to-gate hours.
        if (LocalCrewMode.current) {
            add(AirTimeField(stringResource(R.string.social_passport_tile_block_hours), numbers.format(core.blockHours)))
        }
    }
}

/** Two columns of fields, 16dp between rows; one column at large text sizes. Each field is one TalkBack element. */
@Composable
fun FieldGrid(fields: List<AirTimeField>, modifier: Modifier = Modifier) {
    val columns = if (isLargeText()) 1 else 2
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        fields.chunked(columns).forEach { row ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                row.forEach { field -> FieldView(field, Modifier.weight(1f)) }
                repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

@Composable
private fun FieldView(field: AirTimeField, modifier: Modifier = Modifier) {
    val spoken = listOfNotNull(field.label, field.value, field.sub).joinToString(", ")
    Column(modifier.clearAndSetSemantics { contentDescription = spoken }) {
        Text(field.label, style = FlyTrackTheme.type.caption, color = FlyTrackTheme.accentText, maxLines = 1, overflow = TextOverflow.Ellipsis)
        FittedNumber(field.value, FlyTrackTheme.type.numeralL, MaterialTheme.colorScheme.onSurface)
        if (field.sub != null) {
            Text(field.sub, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/**
 * A number in [style] that rolls when it changes and is never cut off: when it would not fit the width, the
 * type size steps down (to [minScale] of the style at most) instead.
 */
@Composable
fun FittedNumber(text: String, style: TextStyle, color: Color, modifier: Modifier = Modifier, minScale: Float = 0.6f) {
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val density = LocalDensity.current
        // Tabular digits and the unit letters are about 0.62em wide in the system face.
        val fits = with(density) { maxWidth.toPx() / (text.length.coerceAtLeast(1) * 0.62f) }.let { px -> with(density) { px.toSp() } }
        val size = minOf(style.fontSize.value, maxOf(fits.value, style.fontSize.value * minScale)).sp
        val scaled = if (size.value < style.fontSize.value) {
            style.copy(fontSize = size, lineHeight = (style.lineHeight.value * size.value / style.fontSize.value).sp)
        } else {
            style
        }
        RollingText(text, style = scaled, color = color)
    }
}

// ---- small parts ---------------------------------------------------------------------------------------

/** Full-width row button: 48dp, sunken fill, radius 14, a trailing chevron. */
@Composable
fun RowButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Row(
        modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .clip(MaterialTheme.shapes.medium)
            .background(MaterialTheme.colorScheme.surfaceContainerHigh)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurface, modifier = Modifier.weight(1f))
        Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** A card caption in the caption token, announced as a heading. */
@Composable
fun CardCaption(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        modifier = modifier.semantics { heading() },
        style = FlyTrackTheme.type.caption,
        color = FlyTrackTheme.accentText,
    )
}

/**
 * The Pro prompt: shown when the answer was cut to the last 12 months. Never in crew mode, which hides
 * every Pro offer. Not dismissible.
 */
@Composable
fun AirTimeProPrompt(onUpgrade: () -> Unit, modifier: Modifier = Modifier) {
    if (LocalUpsellsHidden.current) return
    androidx.compose.material3.Surface(
        onClick = onUpgrade,
        modifier = modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.tertiaryContainer,
        contentColor = MaterialTheme.colorScheme.onTertiaryContainer,
    ) {
        Column(Modifier.padding(16.dp)) {
            Text(stringResource(R.string.airtime_pro_title), style = MaterialTheme.typography.titleMedium)
            Spacer(Modifier.height(4.dp))
            Text(stringResource(R.string.airtime_pro_body), style = MaterialTheme.typography.bodyMedium)
            Spacer(Modifier.height(10.dp))
            Text(stringResource(R.string.passport_pro_action), style = MaterialTheme.typography.labelLarge)
        }
    }
}

/** A flat grey placeholder for content that is still loading. It does not move. */
@Composable
fun SkeletonBlock(width: Dp?, height: Dp, modifier: Modifier = Modifier, shape: Shape = RoundedCornerShape(6.dp)) {
    Box(
        modifier
            .then(if (width != null) Modifier.width(width) else Modifier.fillMaxWidth())
            .height(height)
            .clip(shape)
            .background(FlyTrackTheme.pearl.highlight.copy(alpha = 0.6f))
            .clearAndSetSemantics {},
    )
}

/** A card-shaped skeleton: the frame of a card with placeholder lines. */
@Composable
fun SkeletonCard(modifier: Modifier = Modifier, lines: Int = 2, hero: Boolean = false) {
    FlyCard(modifier) {
        SkeletonBlock(width = 120.dp, height = 14.dp)
        Spacer(Modifier.height(12.dp))
        SkeletonBlock(width = 180.dp, height = if (hero) 56.dp else 32.dp)
        repeat(lines) {
            Spacer(Modifier.height(10.dp))
            SkeletonBlock(width = null, height = 14.dp)
        }
    }
}

/** A thin bar: a capsule track with a fill of [fraction] of the width (at least 6dp when above zero). Decorative. */
@Composable
fun FractionBar(fraction: Double, fill: Color, modifier: Modifier = Modifier, track: Color = FlyTrackTheme.pearl.highlight) {
    val shown by androidx.compose.animation.core.animateFloatAsState(
        targetValue = fraction.toFloat().coerceIn(0f, 1f),
        animationSpec = if (app.flytrack.ui.motion.rememberReducedMotion()) androidx.compose.animation.core.snap() else app.flytrack.ui.motion.FlyMotion.standard(),
        label = "bar",
    )
    Box(
        modifier
            .fillMaxWidth()
            .height(6.dp)
            .clip(CircleShape)
            .background(track)
            .drawBehind {
                if (shown > 0f) {
                    val width = maxOf(size.width * shown, 6.dp.toPx()).coerceAtMost(size.width)
                    drawRoundRect(fill, size = Size(width, size.height), cornerRadius = CornerRadius(size.height / 2))
                }
            }
            .clearAndSetSemantics {},
    )
}

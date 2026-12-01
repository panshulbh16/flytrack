package app.flytrack.feature.calendarimport

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.core.time.FlightTimeFormat
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.IconAction
import app.flytrack.ui.components.SectionCaption
import java.text.NumberFormat

/** Rows shown before "Show all (N)". */
const val LOGBOOK_PREVIEW_ROWS = 20

/** "6E 2341 · DEL → BOM", or "DEL → BOM" for an unnumbered leg. */
fun LogbookLeg.label(): String = listOfNotNull(flight, "$dep → $arr").joinToString(" · ")

/** Passport, "Added from your calendar" (section 7.7). Nothing when [legs] is empty. */
@Composable
fun LogbookSection(legs: List<LogbookLeg>, onRemove: (String) -> Unit, modifier: Modifier = Modifier) {
    if (legs.isEmpty()) return
    var expanded by rememberSaveable { mutableStateOf(false) }
    var confirmId by rememberSaveable { mutableStateOf<String?>(null) }
    val numbers = remember { NumberFormat.getIntegerInstance() }
    Column(modifier) {
        SectionCaption(stringResource(R.string.calendarimport_passport_section))
        Spacer(Modifier.height(4.dp))
        val shown = if (expanded) legs else legs.take(LOGBOOK_PREVIEW_ROWS)
        shown.forEachIndexed { i, leg ->
            if (i > 0) HairlineDivider()
            LogbookRow(leg, numbers, onRemove = { confirmId = leg.id })
        }
        if (!expanded && legs.size > LOGBOOK_PREVIEW_ROWS) {
            TextButton(onClick = { expanded = true }) {
                Text(stringResource(R.string.calendarimport_passport_show_all, legs.size))
            }
        }
        Text(
            stringResource(R.string.calendarimport_passport_note),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 8.dp),
        )
    }
    confirmId?.let { id ->
        AlertDialog(
            onDismissRequest = { confirmId = null },
            text = { Text(stringResource(R.string.calendarimport_passport_remove_confirm)) },
            confirmButton = {
                TextButton(onClick = {
                    confirmId = null
                    onRemove(id)
                }) { Text(stringResource(R.string.calendarimport_passport_remove_action)) }
            },
            dismissButton = {
                TextButton(onClick = { confirmId = null }) { Text(stringResource(android.R.string.cancel)) }
            },
        )
    }
}

@Composable
private fun LogbookRow(leg: LogbookLeg, numbers: NumberFormat, onRemove: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().defaultMinSize(minHeight = 56.dp).padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}) {
            Text(leg.label(), style = MaterialTheme.typography.bodyLarge)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "${FlightTimeFormat.fullDate(leg.date)} · ${numbers.format(leg.distanceKm)} km",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.width(8.dp))
                FromCalendarChip()
            }
        }
        Box {
            IconAction(
                icon = painterResource(R.drawable.ic_more_vert),
                contentDescription = stringResource(R.string.calendarimport_passport_remove) + ": " + leg.label(),
                onClick = { menu = true },
            )
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                DropdownMenuItem(
                    text = { Text(stringResource(R.string.calendarimport_passport_remove)) },
                    onClick = {
                        menu = false
                        onRemove()
                    },
                    leadingIcon = { Icon(painterResource(R.drawable.ic_delete), contentDescription = null) },
                )
            }
        }
    }
}

/** The small "From calendar" label. */
@Composable
fun FromCalendarChip(modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(6.dp),
        color = MaterialTheme.colorScheme.secondaryContainer,
    ) {
        Text(
            stringResource(R.string.calendarimport_from_calendar_label),
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSecondaryContainer,
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
        )
    }
}

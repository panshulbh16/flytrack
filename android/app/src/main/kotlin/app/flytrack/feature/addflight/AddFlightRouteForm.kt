package app.flytrack.feature.addflight

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import app.flytrack.R
import app.flytrack.core.time.RelativeDay
import app.flytrack.feature.airports.AirportCatalog
import app.flytrack.feature.airports.AirportList
import app.flytrack.feature.airports.CatalogAirport
import app.flytrack.feature.airports.search
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.IconAction
import app.flytrack.ui.components.LoadingState
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.relativeDayText
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.datetime.LocalDate
import javax.inject.Inject

/** "By route" | "Flight number" (P3 B5): route on the left. */
@Composable
internal fun AddFlightModeTabs(mode: AddFlightMode, enabled: Boolean, onModeChange: (AddFlightMode) -> Unit) {
    val labels = listOf(
        AddFlightMode.ROUTE to stringResource(R.string.search_tab_route),
        AddFlightMode.FLIGHT_NUMBER to stringResource(R.string.search_tab_flight_number),
    )
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        labels.forEachIndexed { index, (value, label) ->
            SegmentedButton(
                selected = mode == value,
                onClick = { onModeChange(value) },
                enabled = enabled,
                shape = SegmentedButtonDefaults.itemShape(index, labels.size),
            ) { Text(label, maxLines = 1) }
        }
    }
}

/** The "By route" form: from, to (optional), date, airline (optional), search. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun RouteSearchForm(
    state: AddFlightUiState,
    route: RouteForm,
    onFromChange: (CatalogAirport?) -> Unit,
    onToChange: (CatalogAirport?) -> Unit,
    onFromQueryChange: (String) -> Unit,
    onToQueryChange: (String) -> Unit,
    onSwap: () -> Unit,
    onAirlineChange: (String) -> Unit,
    onDateChange: (LocalDate) -> Unit,
    onPickDate: () -> Unit,
    onSearch: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val editable = !state.isTracking
    val airports by hiltViewModel<AirportSuggestionsViewModel>().airports.collectAsStateWithLifecycle()

    Column(modifier.fillMaxWidth()) {
        state.prefillNotice?.let { notice ->
            PrefillNoticeRow(notice, state)
            Spacer(Modifier.height(16.dp))
        }
        Text(
            stringResource(R.string.search_route_intro),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(16.dp))

        val fromError = when (route.error) {
            RouteInputError.FROM_REQUIRED -> stringResource(R.string.search_route_error_from)
            RouteInputError.FROM_NOT_FOUND -> stringResource(R.string.search_airport_none)
            RouteInputError.SAME_AIRPORT -> stringResource(R.string.search_route_error_same)
            else -> null
        }
        AirportBox(
            label = stringResource(R.string.search_route_from),
            airport = route.from,
            query = route.fromQuery,
            airports = airports,
            placeholder = stringResource(R.string.search_airport_query_hint),
            clearDescription = stringResource(R.string.search_route_clear_from),
            errorText = fromError,
            enabled = editable,
            onQueryChange = onFromQueryChange,
            onAirportChange = onFromChange,
        )
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            IconAction(
                icon = painterResource(R.drawable.ic_search_swap),
                contentDescription = stringResource(R.string.search_route_swap),
                onClick = onSwap,
                enabled = editable && route.from != null && route.to != null,
            )
        }
        AirportBox(
            label = stringResource(R.string.search_route_to),
            airport = route.to,
            query = route.toQuery,
            airports = airports,
            placeholder = stringResource(R.string.search_route_any_destination),
            clearDescription = stringResource(R.string.search_route_clear_to),
            errorText = if (route.error == RouteInputError.TO_NOT_FOUND) stringResource(R.string.search_airport_none) else null,
            enabled = editable,
            onQueryChange = onToQueryChange,
            onAirportChange = onToChange,
        )
        Spacer(Modifier.height(20.dp))

        FieldLabel(stringResource(R.string.addflight_date_label))
        Spacer(Modifier.height(4.dp))
        val shortcuts = listOf(
            state.today to RelativeDay.Today,
            state.today.plusDays(1) to RelativeDay.Tomorrow,
        )
        val isOtherDate = shortcuts.none { (day, _) -> day == route.date }
        FlowRow(modifier = Modifier.selectableGroup(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            shortcuts.forEach { (day, relative) ->
                DayChip(
                    text = relativeDayText(relative),
                    selected = day == route.date,
                    enabled = editable && route.isSelectable(day),
                    onClick = { onDateChange(day) },
                )
            }
            val otherText = if (isOtherDate) formDateText(route.date, state.today) else stringResource(R.string.addflight_date_other)
            val otherDescription = stringResource(R.string.addflight_date_pick_description, otherText)
            DayChip(
                text = otherText,
                selected = isOtherDate,
                enabled = editable,
                onClick = onPickDate,
                icon = painterResource(R.drawable.ic_calendar),
                modifier = Modifier.semantics { contentDescription = otherDescription },
            )
        }
        Spacer(Modifier.height(4.dp))
        Text(
            stringResource(R.string.search_route_date_hint, ROUTE_SEARCH_DAYS),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(20.dp))

        val airlineError = if (route.error == RouteInputError.AIRLINE_INCOMPLETE) stringResource(R.string.search_route_error_airline) else null
        OutlinedTextField(
            value = route.airlineInput,
            onValueChange = onAirlineChange,
            modifier = Modifier.fillMaxWidth(),
            enabled = editable,
            label = { Text(stringResource(R.string.search_route_airline)) },
            supportingText = { Text(airlineError ?: stringResource(R.string.search_route_airline_hint)) },
            isError = airlineError != null,
            singleLine = true,
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Characters,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Ascii,
                imeAction = ImeAction.Done,
            ),
            shape = MaterialTheme.shapes.small,
        )
        Spacer(Modifier.height(16.dp))
        PrimaryButton(
            text = stringResource(R.string.search_route_search),
            onClick = onSearch,
            modifier = Modifier.fillMaxWidth(),
            enabled = state.isBackendConfigured && editable,
            loading = state.isSearching,
            icon = painterResource(R.drawable.ic_search),
        )
    }
}

private const val ROUTE_SEARCH_DAYS = 30

/** How many airports list under a box while typing. */
private const val SUGGESTION_LIMIT = 6

/**
 * A box to type a code, city or airport name into. Matching airports list right under it while typing; once one is
 * picked the box reads "Delhi · DEL" with a clear button.
 */
@Composable
private fun AirportBox(
    label: String,
    airport: CatalogAirport?,
    query: String,
    airports: AirportList?,
    placeholder: String,
    clearDescription: String,
    errorText: String?,
    enabled: Boolean,
    onQueryChange: (String) -> Unit,
    /** Null clears the box. */
    onAirportChange: (CatalogAirport?) -> Unit,
) {
    val focus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val typing = airport == null && query.isNotBlank()
    val suggestions = remember(airports, query, typing) {
        if (typing) airports?.search(query, limit = SUGGESTION_LIMIT).orEmpty() else emptyList()
    }
    val pick = { picked: CatalogAirport ->
        focusManager.clearFocus()
        onAirportChange(picked)
    }
    val intoView = remember { BringIntoViewRequester() }
    LaunchedEffect(typing, suggestions.size) {
        if (!typing) return@LaunchedEffect
        // The new suggestions are laid out in the next frame. Compose alone keeps only the field above the keyboard.
        withFrameNanos {}
        intoView.bringIntoView()
    }
    Column(Modifier.bringIntoViewRequester(intoView)) {
        OutlinedTextField(
            value = airport?.let { stringResource(R.string.search_airport_value, it.city, it.iata) } ?: query,
            onValueChange = { if (airport == null) onQueryChange(it) },
            modifier = Modifier
                .fillMaxWidth()
                .focusRequester(focus)
                .semantics { if (errorText != null) error(errorText) },
            enabled = enabled,
            readOnly = airport != null,
            label = { Text(label) },
            placeholder = { Text(placeholder, maxLines = 1, overflow = TextOverflow.Ellipsis) },
            trailingIcon = if (enabled && (airport != null || query.isNotEmpty())) {
                {
                    IconAction(
                        icon = painterResource(R.drawable.ic_close),
                        contentDescription = clearDescription,
                        onClick = {
                            onAirportChange(null)
                            runCatching { focus.requestFocus() }
                        },
                    )
                }
            } else {
                null
            },
            supportingText = errorText?.let { { Text(it) } },
            isError = errorText != null,
            singleLine = true,
            keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Done),
            // Done picks the best match; without one it closes the keyboard.
            keyboardActions = KeyboardActions(onDone = { suggestions.firstOrNull()?.let(pick) ?: focusManager.clearFocus() }),
            shape = MaterialTheme.shapes.small,
        )
        // The box's error already says that nothing matches.
        if (typing && (errorText == null || suggestions.isNotEmpty())) {
            Spacer(Modifier.height(4.dp))
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = MaterialTheme.shapes.small,
                color = MaterialTheme.colorScheme.surfaceContainerLowest,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
            ) {
                Column {
                    if (airports == null) {
                        LoadingState()
                    } else if (suggestions.isEmpty()) {
                        Text(
                            stringResource(R.string.search_airport_none),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(16.dp),
                        )
                    }
                    suggestions.forEachIndexed { index, suggestion ->
                        if (index > 0) HairlineDivider()
                        AirportRow(suggestion, onClick = { pick(suggestion) })
                    }
                }
            }
        }
    }
}

/** Holds the bundled catalog for the airport boxes' suggestions. */
@HiltViewModel
class AirportSuggestionsViewModel @Inject constructor(catalog: AirportCatalog) : ViewModel() {
    private val _airports = MutableStateFlow<AirportList?>(null)
    val airports: StateFlow<AirportList?> = _airports.asStateFlow()

    init {
        viewModelScope.launch { _airports.value = catalog.load() }
    }
}

/** One suggestion: city over the airport's name, the code on the right. */
@Composable
private fun AirportRow(airport: CatalogAirport, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .semantics(mergeDescendants = true) {}
            .defaultMinSize(minHeight = 48.dp)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                airport.city,
                style = MaterialTheme.typography.bodyLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                airport.name,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Spacer(Modifier.width(12.dp))
        Text(airport.iata, style = MaterialTheme.typography.titleMedium)
    }
}

/** "Departures from DEL", "DEL → BOM", plus " · 6E" for an airline: the caption of a route search. */
@Composable
internal fun searchLabel(query: SearchQuery): String {
    val route = query.route ?: return query.flight
    val base = if (route.arr == null) {
        stringResource(R.string.search_route_label_from, route.dep)
    } else {
        stringResource(R.string.addflight_leg_route, route.dep, route.arr)
    }
    return if (route.airline == null) base else stringResource(R.string.search_route_label_airline, base, route.airline)
}

package app.flytrack.feature.addflight

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.core.flightnumber.parseFlightNumber
import app.flytrack.core.model.RouteSearchQuery
import app.flytrack.core.model.bestDeparture
import app.flytrack.core.model.TrackExtras
import app.flytrack.core.model.TrackSource
import app.flytrack.core.model.TrackedFlight
import app.flytrack.core.model.UserProfile
import app.flytrack.core.result.ActionResult
import app.flytrack.core.result.BadInputReason
import app.flytrack.core.result.SearchResult
import app.flytrack.core.result.TrackField
import app.flytrack.core.result.TrackResult
import app.flytrack.core.time.today
import app.flytrack.data.remote.BackendConfig
import app.flytrack.data.remote.PgErrors
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.FlightRepository
import app.flytrack.data.repo.ProfileRepository
import app.flytrack.data.repo.SessionState
import app.flytrack.feature.airports.AirportCatalog
import app.flytrack.feature.airports.CatalogAirport
import app.flytrack.feature.gmailimport.GmailNotifier
import app.flytrack.feature.gmailimport.GmailSuggestionStore
import app.flytrack.feature.gmailimport.GmailSuggestions
import app.flytrack.feature.gmailimport.SuggestionStatus
import app.flytrack.feature.settings.DefaultAlertPreferences
import dagger.assisted.Assisted
import dagger.assisted.AssistedFactory
import dagger.assisted.AssistedInject
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.datetime.LocalDate
import kotlin.time.Clock

/**
 * Add-flight flow: type a flight number and date, search, pick a leg, track it.
 *
 * The form is validated locally with the same parser as the server, so a search (they are
 * limited per day) is never spent on input the server would reject.
 */
@HiltViewModel(assistedFactory = AddFlightViewModel.Factory::class)
class AddFlightViewModel @AssistedInject constructor(
    @Assisted prefill: AddFlightPrefill,
    private val flights: FlightRepository,
    private val auth: AuthRepository,
    profiles: ProfileRepository,
    private val clock: Clock,
    homeTimeZone: HomeTimeZone,
    backendConfig: BackendConfig,
    private val gmailSuggestions: GmailSuggestionStore,
    private val gmailNotifier: GmailNotifier,
    private val defaultAlerts: DefaultAlertPreferences = DefaultAlertPreferences.AllOn,
    private val airports: AirportCatalog = AirportCatalog.Empty,
) : ViewModel() {

    @AssistedFactory
    interface Factory {
        fun create(prefill: AddFlightPrefill): AddFlightViewModel
    }

    private val _uiState: MutableStateFlow<AddFlightUiState>
    val uiState: StateFlow<AddFlightUiState>

    private val _events = Channel<AddFlightEvent>(Channel.BUFFERED)
    val events: Flow<AddFlightEvent> = _events.receiveAsFlow()

    // A prefill without a source is a share (the route did not say which). An empty form was typed.
    private val source = prefill.source ?: if (prefill.isEmpty) TrackSource.MANUAL else TrackSource.SHARE
    private val gmailSuggestionId = prefill.gmailSuggestionId

    private var searchJob: Job? = null

    /** The upcoming-flight date range; [pastSelectableDates] replaces it while the past-flight toggle is on. */
    private val upcomingDates: ClosedRange<LocalDate>
    private val pastDates: ClosedRange<LocalDate>

    /** The date picked for upcoming flights, restored when the past-flight toggle is switched off again. */
    private var upcomingDate: LocalDate? = null
    private var trackedByFlightId: Map<String, TrackedFlight> = emptyMap()
    private var profile: UserProfile? = null

    init {
        val today = clock.today(homeTimeZone.id)
        upcomingDates = selectableDates(today, clock.now())
        pastDates = pastSelectableDates(today, clock.now())
        // A past prefill (calendar import v2) opens with the past-flight toggle on and the past date range.
        val pastPrefill = prefill.past && !prefill.isRoutePrefill
        val selectable = if (pastPrefill) pastDates else upcomingDates
        val routeDates = routeSelectableDates(today, clock.now())
        val routePrefill = prefill.isRoutePrefill
        val resolved = if (routePrefill) {
            ResolvedPrefill(flightInput = "", date = null, pnrInput = sanitizePnrInput(prefill.pnr.orEmpty()), notice = null, autoSearch = false)
        } else {
            resolvePrefill(prefill, selectable).let { r ->
                // A calendar suggestion says where it came from instead of "your ticket".
                if (prefill.source == TrackSource.CALENDAR && r.notice == PrefillNotice.CheckDetails) r.copy(notice = PrefillNotice.FromCalendar) else r
            }
        }
        val routeEventDate = prefill.date?.trim()?.let { runCatching { LocalDate.parse(it) }.getOrNull() }
        val routeDate = routeEventDate?.takeIf { it in routeDates } ?: today.coerceIn(routeDates)
        _uiState = MutableStateFlow(
            AddFlightUiState(
                flightInput = resolved.flightInput,
                date = resolved.date ?: today.coerceIn(selectable),
                today = today,
                firstSelectableDate = selectable.start,
                lastSelectableDate = selectable.endInclusive,
                pnrInput = resolved.pnrInput,
                seatInput = sanitizeSeatInput(prefill.seat.orEmpty()),
                prefillNotice = resolved.notice,
                isFromTicket = !prefill.isEmpty,
                mode = if (routePrefill) AddFlightMode.ROUTE else AddFlightMode.FLIGHT_NUMBER,
                pastFlight = pastPrefill,
                route = RouteForm(date = routeDate, firstSelectableDate = routeDates.start, lastSelectableDate = routeDates.endInclusive),
            ).withFlightInput(resolved.flightInput),
        )
        uiState = _uiState.asStateFlow()
        if (routePrefill) {
            val tooFar = routeEventDate != null && routeEventDate !in routeDates && routeEventDate > routeDates.endInclusive
            viewModelScope.launch { applyRoutePrefill(prefill, autoSearch = routeEventDate != null && !tooFar) }
            if (tooFar) {
                _uiState.update { it.copy(prefillNotice = PrefillNotice.RouteDateTooFar(routeEventDate, routeDates.endInclusive)) }
            }
        }

        viewModelScope.launch {
            auth.session.collect { session ->
                _uiState.update {
                    it.copy(
                        isBackendConfigured = session != SessionState.NotConfigured,
                        canRaiseSearchLimit = session is SessionState.SignedIn && session.isAnonymous &&
                            backendConfig.isGoogleSignInConfigured,
                    )
                }
            }
        }
        viewModelScope.launch {
            flights.observeTrackedFlights().collect { list ->
                trackedByFlightId = list.associate { it.flight.id to it.tracking }
                _uiState.update { it.copy(trackedFlightIds = trackedByFlightId.keys) }
            }
        }
        viewModelScope.launch { profiles.observeProfile().collect { profile = it } }

        if (resolved.autoSearch) onSearch()
    }

    // ---- form -------------------------------------------------------------------------------------

    /** Resolves the calendar's airports in the bundled catalog, then searches when the date is searchable. */
    private suspend fun applyRoutePrefill(prefill: AddFlightPrefill, autoSearch: Boolean) {
        val list = airports.load()
        val from = prefill.routeFrom?.trim()?.uppercase()?.let { list[it] }
        val to = prefill.routeTo?.trim()?.uppercase()?.let { list[it] }?.takeIf { it.iata != from?.iata }
        _uiState.update { s -> s.copy(route = s.route?.copy(from = from, to = to), prefillNotice = s.prefillNotice ?: PrefillNotice.FromCalendar) }
        if (autoSearch && from != null) onSearch()
    }

    // ---- tabs and past flights (P3 B5, B6) --------------------------------------------------------

    fun onModeChange(mode: AddFlightMode) {
        val state = _uiState.value
        if (state.isTracking || state.mode == mode || state.route == null) return
        resetSearch()
        _uiState.update { it.copy(mode = mode, prefillNotice = null) }
    }

    /** "Add a past flight (for Passport)". Switches the date range; a date outside the new range moves into it. */
    fun onPastFlightChange(past: Boolean) {
        val state = _uiState.value
        if (state.isTracking || state.pastFlight == past) return
        resetSearch()
        _uiState.update {
            if (past) {
                upcomingDate = it.date
                val date = if (it.date in pastDates) it.date else it.today.plusDays(-1).coerceIn(pastDates)
                it.copy(pastFlight = true, date = date, firstSelectableDate = pastDates.start, lastSelectableDate = pastDates.endInclusive,
                    dateRejected = false, prefillNotice = null)
            } else {
                val date = (upcomingDate ?: it.today).takeIf { d -> d in upcomingDates } ?: it.today.coerceIn(upcomingDates)
                it.copy(pastFlight = false, date = date, firstSelectableDate = upcomingDates.start, lastSelectableDate = upcomingDates.endInclusive,
                    dateRejected = false, prefillNotice = null)
            }
        }
    }

    /** Null clears the departure airport (its box's clear button). */
    fun onRouteFromChange(airport: CatalogAirport?) = updateRoute { r ->
        r.copy(from = airport, fromQuery = "", to = r.to?.takeIf { it.iata != airport?.iata }, error = null)
    }

    fun onRouteFromQueryChange(text: String) = updateRoute { r ->
        if (r.from != null) r else r.copy(fromQuery = text.take(MAX_AIRPORT_QUERY_LENGTH), error = null)
    }

    /** Null clears the arrival airport ("any destination"). */
    fun onRouteToChange(airport: CatalogAirport?) = updateRoute { r ->
        r.copy(to = airport?.takeIf { it.iata != r.from?.iata }, toQuery = "", error = null)
    }

    fun onRouteToQueryChange(text: String) = updateRoute { r ->
        if (r.to != null) r else r.copy(toQuery = text.take(MAX_AIRPORT_QUERY_LENGTH), error = null)
    }

    fun onRouteSwap() = updateRoute { r ->
        if (r.to == null) r else r.copy(from = r.to, to = r.from, error = null)
    }

    fun onRouteAirlineChange(text: String) = updateRoute { r ->
        r.copy(airlineInput = RouteSearchQuery.sanitizeAirlineInput(text), error = r.error?.takeUnless { it == RouteInputError.AIRLINE_INCOMPLETE })
    }

    fun onRouteDateChange(date: LocalDate) {
        val route = _uiState.value.route ?: return
        if (!route.isSelectable(date)) return
        updateRoute { it.copy(date = date) }
    }

    private fun updateRoute(change: (RouteForm) -> RouteForm) {
        val state = _uiState.value
        val route = state.route ?: return
        if (state.isTracking) return
        val next = change(route)
        if (next == route) return
        resetSearch()
        _uiState.update { it.copy(route = next, prefillNotice = null) }
    }

    // ---- form -------------------------------------------------------------------------------------

    fun onFlightInputChange(text: String) {
        val input = text.take(MAX_FLIGHT_INPUT_LENGTH)
        if (_uiState.value.isTracking || input == _uiState.value.flightInput) return
        resetSearch()
        _uiState.update { it.withFlightInput(input).copy(prefillNotice = null) }
    }

    fun onDateChange(date: LocalDate) {
        val state = _uiState.value
        if (state.isTracking || !state.isSelectable(date)) return
        if (date == state.date) {
            _uiState.update { it.copy(dateRejected = false) }
            return
        }
        resetSearch()
        _uiState.update { it.copy(date = date, dateRejected = false, prefillNotice = null) }
    }

    fun onPnrInputChange(text: String) {
        _uiState.update { it.copy(pnrInput = sanitizePnrInput(text), pnrInvalid = false).withoutDetailsNotice() }
    }

    fun onSeatInputChange(text: String) {
        _uiState.update { it.copy(seatInput = sanitizeSeatInput(text), seatInvalid = false).withoutDetailsNotice() }
    }

    /** A changed flight number or date makes whatever is shown below the form stale. */
    private fun resetSearch() {
        searchJob?.cancel()
        _uiState.update { it.copy(search = SearchUiState.Idle, trackNotice = null) }
    }

    // ---- search -----------------------------------------------------------------------------------

    /** Also the "Try again" action of every error state: those states only exist for the current input. */
    fun onSearch() {
        val state = _uiState.value
        if (state.isSearching || state.isTracking) return
        if (state.mode == AddFlightMode.ROUTE) return onRouteSearch()

        val number = parseFlightNumber(state.flightInput)
        val pnrOk = isPnrInputAcceptable(state.pnrInput)
        if (number == null || !pnrOk) {
            _uiState.update {
                it.copy(
                    flightError = when {
                        number != null -> null
                        checkFlightInput(it.flightInput) == FlightInputCheck.INVALID -> FlightInputError.NOT_A_FLIGHT_NUMBER
                        else -> FlightInputError.REQUIRED
                    },
                    pnrInvalid = !pnrOk,
                )
            }
            return
        }
        if (!state.isBackendConfigured) {
            _uiState.update { it.copy(search = SearchUiState.NotConfigured) }
            return
        }

        val query = SearchQuery(number.display, state.date, past = state.pastFlight)
        _uiState.update { it.copy(search = SearchUiState.Searching(query), trackNotice = null, dateRejected = false) }
        searchJob = viewModelScope.launch {
            val result = if (query.past) flights.searchPast(query.flight, query.date) else flights.search(query.flight, query.date)
            ensureActive()
            _uiState.update { if (it.search == SearchUiState.Searching(query)) it.withSearchResult(query, result) else it }
        }
    }

    private fun onRouteSearch() {
        val state = _uiState.value
        val route = state.route ?: return
        if (route.hasUnpickedText) {
            searchJob?.cancel()
            // Lazy: with the list already loaded the block runs at once, and onSearch() sets searchJob to the real search.
            // Assigned after that, the finished outer job would replace it and the search could not be cancelled.
            val resolve = viewModelScope.launch(start = CoroutineStart.LAZY) {
                val list = airports.load()
                ensureActive()
                _uiState.update { it.copy(route = it.route?.withTypedAirports(list), prefillNotice = null) }
                if (_uiState.value.route?.hasUnpickedText == false) onSearch()
            }
            searchJob = resolve
            resolve.start()
            return
        }
        val error = when {
            route.from == null -> RouteInputError.FROM_REQUIRED
            route.to != null && route.to.iata == route.from.iata -> RouteInputError.SAME_AIRPORT
            !isAirlineInputAcceptable(route.airlineInput) -> RouteInputError.AIRLINE_INCOMPLETE
            else -> null
        }
        if (error != null || route.from == null) {
            _uiState.update { it.copy(route = route.copy(error = error ?: RouteInputError.FROM_REQUIRED)) }
            return
        }
        if (!state.isBackendConfigured) {
            _uiState.update { it.copy(search = SearchUiState.NotConfigured) }
            return
        }
        val routeQuery = RouteSearchQuery(dep = route.from.iata, arr = route.to?.iata, date = route.date, airline = route.airlineInput.ifEmpty { null })
        val label = listOfNotNull(route.from.iata, route.to?.iata).joinToString(" → ")
        val query = SearchQuery(label, route.date, route = routeQuery)
        _uiState.update { it.copy(search = SearchUiState.Searching(query), trackNotice = null) }
        searchJob = viewModelScope.launch {
            val result = flights.searchRoute(routeQuery)
            ensureActive()
            _uiState.update { if (it.search == SearchUiState.Searching(query)) it.withSearchResult(query, result) else it }
        }
    }

    private fun AddFlightUiState.withSearchResult(query: SearchQuery, result: SearchResult): AddFlightUiState = when (result) {
        is SearchResult.Found ->
            copy(search = if (result.legs.isEmpty()) SearchUiState.NotFound(query) else SearchUiState.Results(query, result.legs))
        SearchResult.NotFound -> copy(search = SearchUiState.NotFound(query))
        SearchResult.RateLimited -> copy(search = SearchUiState.RateLimited)
        SearchResult.ProviderBudget -> copy(search = SearchUiState.ProviderBudget)
        SearchResult.ProviderError -> copy(search = SearchUiState.ProviderError)
        SearchResult.Offline -> copy(search = SearchUiState.Offline)
        SearchResult.NotConfigured -> copy(search = SearchUiState.NotConfigured)
        // The form validates like the server, so these only happen when the two disagree
        // (a newer server rule, or a phone clock that is days off).
        is SearchResult.BadInput -> when {
            query.route != null -> copy(search = SearchUiState.Rejected)
            result.reason == BadInputReason.FLIGHT_NUMBER -> copy(search = SearchUiState.Idle, flightError = FlightInputError.NOT_A_FLIGHT_NUMBER)
            result.reason == BadInputReason.DATE -> copy(search = SearchUiState.Idle, dateRejected = true)
            else -> copy(search = SearchUiState.Rejected)
        }
    }

    // ---- track ------------------------------------------------------------------------------------

    /** "Track" on a leg. Ignored while any track request runs, which also swallows a double tap. */
    fun onTrack(flightId: String) {
        if (_uiState.value.isTracking) return
        val extras = validatedExtras(flightId) ?: return
        val generation = auth.session.value as? SessionState.SignedIn
        val results = _uiState.value.search as? SearchUiState.Results
        _uiState.update { it.copy(trackingFlightId = flightId, trackNotice = null) }
        viewModelScope.launch {
            when (val result = flights.track(flightId, extras)) {
                is TrackResult.Tracked -> {
                    applyDefaultMutes(flightId)
                    val row = result.tracking
                    val flight = results?.legs?.singleOrNull { it.id == flightId }
                    val eligible = result.write == TrackResult.Write.INSERTED && result.emptyBeforeInsert &&
                        generation != null && generation === auth.session.value && generation.userId == auth.currentUserId &&
                        row.userId == generation.userId && row.flightId == flightId && !row.isArchived &&
                        row.source == TrackSource.MANUAL && extras.source == TrackSource.MANUAL && !extras.archived &&
                        results?.query?.route == null && flight != null && flight.upcomingForAlerts(clock.now())
                    finish(flightId, row.id.takeIf { eligible && it.isNotBlank() })
                }
                // The local list was stale. The flight is tracked, but the details typed here are not on it yet.
                is TrackResult.AlreadyTracked -> saveDetailsAndFinish(result.tracking, extras)
                is TrackResult.TrackingLimitReached -> trackFailed(flightId, limitReached(result.limitHint))
                is TrackResult.InvalidInput -> detailsRejected(flightId, result.field)
                TrackResult.FlightNotFound -> trackFailed(flightId, TrackProblem.FlightGone)
                TrackResult.Offline -> trackFailed(flightId, TrackProblem.Offline)
                TrackResult.NotConfigured -> trackFailed(flightId, TrackProblem.NotConfigured)
                is TrackResult.Failed -> trackFailed(flightId, TrackProblem.Failed)
            }
        }
    }

    /** "Open" on a leg the user tracks already. A PNR or seat typed in the form is saved to it first. */
    fun onOpenTracked(flightId: String) {
        if (_uiState.value.isTracking) return
        val existing = trackedByFlightId[flightId] ?: return onTrack(flightId)
        val extras = validatedExtras(flightId) ?: return
        _uiState.update { it.copy(trackingFlightId = flightId, trackNotice = null) }
        viewModelScope.launch { saveDetailsAndFinish(existing, extras) }
    }

    /** The form's optional details, or null (with the fields and the leg marked) when they are not acceptable. */
    private fun validatedExtras(flightId: String): TrackExtras? {
        val state = _uiState.value
        if (!isPnrInputAcceptable(state.pnrInput)) {
            _uiState.update { it.copy(pnrInvalid = true, trackNotice = TrackNotice(flightId, TrackProblem.InvalidDetails)) }
            return null
        }
        // The leg on screen decides: a past search's legs go straight to Passport (B6, source 'manual').
        val past = (state.search as? SearchUiState.Results)?.query?.past == true
        return TrackExtras(
            pnr = state.pnrInput.ifEmpty { null },
            seat = state.seatInput.ifEmpty { null },
            source = if (past) TrackSource.MANUAL else source,
            archived = past,
        )
    }

    private suspend fun saveDetailsAndFinish(existing: TrackedFlight, typed: TrackExtras) {
        val flightId = existing.flightId
        val pnr = typed.pnr ?: existing.pnr
        val seat = typed.seat ?: existing.seat
        if (pnr == existing.pnr && seat == existing.seat) return finish(flightId)

        // updateTrackingDetails replaces all four fields, so the untouched ones are passed back as they are.
        val merged = TrackExtras(pnr = pnr, seat = seat, cabin = existing.cabin, source = existing.source, note = existing.note)
        when (val result = flights.updateTrackingDetails(flightId, merged)) {
            ActionResult.Success -> finish(flightId)
            is ActionResult.InvalidInput -> detailsRejected(flightId, result.field)
            ActionResult.Offline, ActionResult.NotConfigured, ActionResult.NotFound,
            ActionResult.TrackingLimitReached, is ActionResult.Failed,
            -> trackFailed(flightId, TrackProblem.DetailsNotSaved)
        }
    }

    private suspend fun applyDefaultMutes(flightId: String) {
        val muted = defaultAlerts.muted.first()
        if (muted.isEmpty()) return
        flights.updateNotifyPrefs(flightId, muted.associateWith { false })
    }

    // Keep evidence out of serialized navigation arguments. Only this exact completion can claim it.
    private var receipt: Pair<AddFlightEvent.Finished, String>? = null

    internal fun takeInsert(event: AddFlightEvent.Finished): String? {
        val pending = receipt ?: return null
        if (pending.first !== event) return null
        receipt = null
        return pending.second
    }

    private suspend fun finish(flightId: String, insertedRow: String? = null) {
        // The flight is tracked now, so the Gmail suggestion it came from is done, but only when the user tracked
        // that suggestion's flight and date: after an edit it stays pending (scan cleanup marks it added if that
        // flight gets tracked later). Editing the form resets the search, so this query is the tracked leg's.
        // Backing out never gets here.
        val query = (_uiState.value.search as? SearchUiState.Results)?.query
        val id = gmailSuggestionId?.takeIf {
            query != null && it == GmailSuggestions.suggestionId(GmailSuggestions.compact(query.flight), query.date)
        }
        if (id != null) {
            try {
                gmailSuggestions.setStatus(listOf(id), SuggestionStatus.ADDED)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // The flight is tracked: finish anyway. The next scan's cleanup marks the suggestion added.
            }
            gmailNotifier.cancel(listOf(id))
        }
        // trackingFlightId stays set: the screen is about to close, and a late tap must not start a second request.
        val event = AddFlightEvent.Finished(flightId)
        receipt = insertedRow?.let { event to it }
        _events.send(event)
    }

    private fun trackFailed(flightId: String, problem: TrackProblem) {
        _uiState.update { it.copy(trackingFlightId = null, trackNotice = TrackNotice(flightId, problem)) }
    }

    private fun detailsRejected(flightId: String, field: TrackField) {
        _uiState.update {
            it.copy(
                trackingFlightId = null,
                pnrInvalid = it.pnrInvalid || field == TrackField.PNR,
                seatInvalid = it.seatInvalid || field == TrackField.SEAT,
                // The form has no note field, so a rejected note is not something the user can fix here.
                trackNotice = TrackNotice(flightId, if (field == TrackField.NOTE) TrackProblem.Failed else TrackProblem.InvalidDetails),
            )
        }
    }

    /**
     * Pro tiers: the free plan follows [UserProfile.FREE_TRACKING_LIMIT] active flights, so its limit is an
     * upsell ([TrackProblem.LimitReached.canUpgrade]). The server's hint decides: `abuse_cap` is the Pro cap
     * (only archiving helps; a family member is Pro on the server with a free `plan`, so their cap is 300).
     * Anything else (`free_limit`, or no hint from an old server) is the free limit unless the profile is Pro.
     */
    private fun limitReached(hint: String?): TrackProblem.LimitReached {
        val now = clock.now()
        val canUpgrade = hint != PgErrors.HINT_ABUSE_CAP && profile?.isPro(now) != true
        if (canUpgrade) return TrackProblem.LimitReached(limit = UserProfile.FREE_TRACKING_LIMIT, canUpgrade = true)
        val profileCap = if (hint == PgErrors.HINT_ABUSE_CAP) UserProfile.PRO_TRACKING_LIMIT else profile?.trackingLimit(now) ?: UserProfile.PRO_TRACKING_LIMIT
        val active = trackedByFlightId.values.count { !it.isArchived }
        return TrackProblem.LimitReached(limit = maxOf(profileCap, active), canUpgrade = false)
    }
}

private fun AddFlightUiState.withFlightInput(input: String): AddFlightUiState {
    val check = checkFlightInput(input)
    return copy(
        flightInput = input,
        normalisedFlight = parseFlightNumber(input)?.display,
        // Only text that can no longer become a flight number is flagged while typing.
        flightError = FlightInputError.NOT_A_FLIGHT_NUMBER.takeIf { check == FlightInputCheck.INVALID },
    )
}

/** Editing PNR or seat answers an "invalid details" notice; other notices stay. */
private fun AddFlightUiState.withoutDetailsNotice(): AddFlightUiState =
    if (trackNotice?.problem == TrackProblem.InvalidDetails || trackNotice?.problem == TrackProblem.DetailsNotSaved) {
        copy(trackNotice = null)
    } else {
        this
    }

internal fun app.flytrack.core.model.Flight.upcomingForAlerts(now: kotlin.time.Instant): Boolean =
    status in setOf(app.flytrack.core.model.FlightStatus.SCHEDULED, app.flytrack.core.model.FlightStatus.CHECK_IN,
        app.flytrack.core.model.FlightStatus.BOARDING) && actDep == null && actArr == null &&
        (bestDeparture?.let { it > now } == true)

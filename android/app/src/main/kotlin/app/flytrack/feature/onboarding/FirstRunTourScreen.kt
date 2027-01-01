package app.flytrack.feature.onboarding

import androidx.activity.compose.BackHandler
import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.flytrack.R
import app.flytrack.data.repo.SettingsStore
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.motion.rememberReducedMotion
import app.flytrack.ui.theme.FlyTrackTheme
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.async
import javax.inject.Inject

/** Holds the "tour seen" flag. Local only (DataStore), never synced. */
@HiltViewModel
class FirstRunTourViewModel @Inject constructor(
    private val settings: SettingsStore,
    private val auth: app.flytrack.data.repo.AuthRepository,
    @app.flytrack.di.ApplicationScope private val scope: kotlinx.coroutines.CoroutineScope,
) : ViewModel() {
    /** null until DataStore has answered once. */
    val seen: StateFlow<Boolean?> = settings.firstRunTourSeen
        .stateIn(viewModelScope, SharingStarted.Eagerly, null)

    val session = auth.session
    val closed = kotlinx.coroutines.flow.MutableStateFlow(FirstRunLaunch.closed)

    fun current(): Any? = (session.value as? app.flytrack.data.repo.SessionState.SignedIn)
        ?.takeIf { it.userId.isNotBlank() && it.userId == auth.currentUserId }

    fun markSeen(): kotlinx.coroutines.Deferred<Boolean> {
        FirstRunLaunch.closed = true
        closed.value = true
        return scope.async {
            try {
                settings.setFirstRunTourSeen(true)
                true
            } catch (cancel: kotlinx.coroutines.CancellationException) {
                throw cancel
            } catch (_: Exception) { false }
        }
    }
}

/** One card of the tour. */
private data class TourCard(@DrawableRes val icon: Int, @StringRes val title: Int, @StringRes val body: Int)

private val TourCards = listOf(
    TourCard(R.drawable.ic_plane, R.string.tour_add_title, R.string.tour_add_body),
    TourCard(R.drawable.ic_bell, R.string.tour_alerts_title, R.string.tour_alerts_body),
    TourCard(R.drawable.ic_calendar, R.string.tour_calendar_title, R.string.tour_calendar_body),
)

/**
 * The first-run tour (docs/UI_FRIENDLY_PASS.md section 7): three swipeable cards over the Flights
 * screen. Card 1 also opens a blank number form. Cards 1-2 have "Next" and "Skip"; card 3 has "Find my flights" and "Not now". System back
 * closes it like "Skip". Every control is at least 48dp.
 */
@Composable
fun FirstRunTourScreen(
    onSkip: () -> Unit,
    onFindMyFlights: () -> Unit,
    onAddByNumber: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    check(TourCards.size == TOUR_PAGES)
    val pager = rememberPagerState(pageCount = { TOUR_PAGES })
    val scope = rememberCoroutineScope()
    val reduced = rememberReducedMotion()
    BackHandler(onBack = onSkip)

    Surface(modifier = modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxSize().safeDrawingPadding()) {
            val page = pager.currentPage
            // Top row: "Skip" on the first two cards; the same height on the last, so nothing jumps.
            Box(Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).padding(horizontal = 8.dp)) {
                if (tourShowsSkip(page)) {
                    val skipA11y = stringResource(R.string.tour_skip_a11y)
                    TextButton(
                        onClick = onSkip,
                        modifier = Modifier
                            .align(Alignment.CenterEnd)
                            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                            .semantics { contentDescription = skipA11y },
                    ) { Text(stringResource(R.string.tour_skip)) }
                }
            }
            HorizontalPager(
                state = pager,
                modifier = Modifier.weight(1f).fillMaxWidth(),
            ) { index ->
                TourCardView(TourCards[index], index)
            }
            PageDots(current = page, modifier = Modifier.align(Alignment.CenterHorizontally).padding(vertical = 16.dp))
            Column(
                Modifier.fillMaxWidth().weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 24.dp, bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                when (tourPrimaryAction(page)) {
                    TourPrimaryAction.ADD_BY_NUMBER -> {
                        PrimaryButton(
                            text = stringResource(R.string.tour_number_action),
                            onClick = onAddByNumber,
                            modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp),
                        )
                        SecondaryButton(
                            text = stringResource(R.string.tour_next),
                            onClick = { scope.launch {
                                if (reduced) pager.scrollToPage(1) else pager.animateScrollToPage(1)
                            } },
                            modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp),
                        )
                    }
                    TourPrimaryAction.NEXT -> PrimaryButton(
                        text = stringResource(R.string.tour_next),
                        onClick = {
                            scope.launch {
                                if (reduced) pager.scrollToPage(page + 1) else pager.animateScrollToPage(page + 1)
                            }
                        },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    TourPrimaryAction.FIND_MY_FLIGHTS -> {
                        PrimaryButton(
                            text = stringResource(R.string.calendarimport_cta_find),
                            onClick = onFindMyFlights,
                            icon = painterResource(R.drawable.ic_calendar),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        SecondaryButton(
                            text = stringResource(R.string.calendarimport_promo_dismiss),
                            onClick = onSkip,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }
        }
    }
}

/** One card, read by TalkBack as one element: "Card 1 of 3. Add a flight. Type your flight number…". */
@Composable
private fun TourCardView(card: TourCard, index: Int) {
    val position = stringResource(R.string.tour_page_a11y, index + 1, TOUR_PAGES)
    val title = stringResource(card.title)
    val body = stringResource(card.body)
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 32.dp)
            .clearAndSetSemantics { contentDescription = "$position. $title. $body" },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Spacer(Modifier.height(24.dp))
        Box(
            Modifier.size(72.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primaryContainer),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                painter = painterResource(card.icon),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onPrimaryContainer,
                modifier = Modifier.size(32.dp),
            )
        }
        Spacer(Modifier.height(24.dp))
        Text(
            text = title,
            style = MaterialTheme.typography.headlineMedium,
            color = MaterialTheme.colorScheme.onBackground,
            textAlign = TextAlign.Center,
            modifier = Modifier.widthIn(max = 420.dp),
        )
        Spacer(Modifier.height(12.dp))
        Text(
            text = body,
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
            modifier = Modifier.widthIn(max = 420.dp),
        )
        Spacer(Modifier.height(24.dp))
    }
}

/** Decorative page dots: hidden from TalkBack, which already hears "Card 1 of 3". */
@Composable
private fun PageDots(current: Int, modifier: Modifier = Modifier) {
    Row(modifier.clearAndSetSemantics {}, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        repeat(TOUR_PAGES) { index ->
            Box(
                Modifier
                    .size(8.dp)
                    .clip(CircleShape)
                    .background(
                        if (index == current) MaterialTheme.colorScheme.onBackground else MaterialTheme.colorScheme.outlineVariant,
                    ),
            )
        }
    }
}

@Preview
@Composable
private fun FirstRunTourPreview() {
    FlyTrackTheme(darkTheme = false) { FirstRunTourScreen(onSkip = {}, onFindMyFlights = {}) }
}

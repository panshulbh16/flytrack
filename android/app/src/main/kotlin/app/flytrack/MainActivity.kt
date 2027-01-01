package app.flytrack

import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.activity.viewModels
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.core.content.IntentCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.compose.rememberNavController
import app.flytrack.core.push.PushContract
import app.flytrack.data.repo.Appearance
import app.flytrack.data.repo.SessionState
import app.flytrack.data.repo.SettingsStore
import app.flytrack.feature.checkin.KEY_CHECKIN_URL
import app.flytrack.feature.checkin.openCheckinPageFromPush
import app.flytrack.feature.checkin.CheckinRulesRepository
import app.flytrack.feature.checkin.checkinPageStillUseful
import app.flytrack.feature.checkin.checkinUrlFromPush
import app.flytrack.data.repo.FlightRepository
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlin.time.Clock
import app.flytrack.feature.calendarimport.CalendarAutoPickup
import app.flytrack.feature.gmailimport.GmailAppOpenCheck
import app.flytrack.feature.tripit.TripItDeepLinks
import app.flytrack.ui.components.BackendNotConfiguredBanner
import app.flytrack.ui.nav.EXTRA_GMAIL_SUGGESTION_ID
import app.flytrack.ui.nav.FlyTrackNavHost
import app.flytrack.ui.nav.IncomingIntent
import app.flytrack.feature.onboarding.FirstRunLaunch
import app.flytrack.ui.nav.NavControllerNavigator
import app.flytrack.ui.theme.FlyTrackTheme
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject

/** The single activity: hosts the NavHost and turns incoming intents (push taps, shares) into navigation. */
@AndroidEntryPoint
class MainActivity : ComponentActivity() {

    private val viewModel: MainViewModel by viewModels()

    @Inject lateinit var settings: SettingsStore

    @Inject lateinit var pushAck: app.flytrack.push.PushAckSender

    // Lazy: a build with Gmail import off never builds the scanner or its HTTP client.
    @Inject lateinit var gmailAppOpenCheck: dagger.Lazy<GmailAppOpenCheck>

    // Calendar import v2: quiet re-scan of the calendar (12-hour throttle, only with the permission already granted).
    @Inject lateinit var calendarAutoPickup: dagger.Lazy<CalendarAutoPickup>

    // A check-in alert tap checks the window first: no airline page after web check-in has closed.
    @Inject lateinit var flights: dagger.Lazy<FlightRepository>
    @Inject lateinit var checkinRules: dagger.Lazy<CheckinRulesRepository>

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // Only a fresh start handles the launch intent; after rotation it was already handled.
        if (savedInstanceState == null) {
            // P4: flightnudge://tripit/... back from the TripIt Custom Tab; FlyTrackNavHost opens Settings for it.
            TripItDeepLinks.offer(intent.dataString)
            noteLaunch(intent)
            viewModel.onIntent(intent.toIncomingIntent())
            openCheckinPageIfAsked(intent)
            ackOpenedAlert(intent)
        }
        setContent {
            val appearance by settings.appearance.collectAsStateWithLifecycle(initialValue = Appearance.SYSTEM)
            val darkTheme = when (appearance) {
                Appearance.SYSTEM -> isSystemInDarkTheme()
                Appearance.LIGHT -> false
                Appearance.DARK -> true
            }
            // System bar icons follow the app's appearance choice, not the phone's.
            DisposableEffect(darkTheme) {
                enableEdgeToEdge(
                    statusBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT) { darkTheme },
                    navigationBarStyle = SystemBarStyle.auto(LIGHT_NAV_SCRIM, DARK_NAV_SCRIM) { darkTheme },
                )
                onDispose {}
            }
            FlyTrackTheme(darkTheme = darkTheme) {
                FlyTrackShell(viewModel)
            }
        }
    }

    private companion object {
        // The same scrims androidx's enableEdgeToEdge() uses by default for 3-button navigation.
        val LIGHT_NAV_SCRIM = Color.argb(0xe6, 0xFF, 0xFF, 0xFF)
        val DARK_NAV_SCRIM = Color.argb(0x80, 0x1b, 0x1b, 0x1b)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        TripItDeepLinks.offer(intent.dataString)
        noteLaunch(intent)
        viewModel.onIntent(intent.toIncomingIntent())
        openCheckinPageIfAsked(intent)
        ackOpenedAlert(intent)
    }

    /** A tapped alert Play services showed while the app was in the background: send its delivery receipt (P2 section 3). */
    /** The first-run tour waits for a plain launch: not one from a link or a notification. */
    private fun noteLaunch(intent: Intent) {
        FirstRunLaunch.noteLaunch(
            action = intent.action,
            data = intent.dataString,
            flightId = intent.getStringExtra(PushContract.KEY_FLIGHT_ID),
            gmailSuggestionId = intent.getStringExtra(EXTRA_GMAIL_SUGGESTION_ID),
        )
    }

    private fun ackOpenedAlert(intent: Intent) {
        if (intent.action != PushContract.ACTION_OPEN_FLIGHT) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        pushAck.ack(intent.getStringExtra(PushContract.KEY_EVENT_ID))
    }

    /** A tapped CHECKIN_OPEN / CHECKIN_CLOSING alert also opens the airline's page (the flight stays underneath). */
    private fun openCheckinPageIfAsked(intent: Intent) {
        if (intent.action != PushContract.ACTION_OPEN_FLIGHT) return
        // Reopened from Recents with the old notification intent: the page was already opened once.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val eventType = intent.getStringExtra(PushContract.KEY_EVENT_TYPE)
        val url = intent.getStringExtra(KEY_CHECKIN_URL)
        if (checkinUrlFromPush(eventType, url) == null) return
        val flightId = intent.getStringExtra(PushContract.KEY_FLIGHT_ID)
        lifecycleScope.launch {
            val flight = flightId?.let { flights.get().observeTrackedFlight(it).first()?.flight }
            val rule = flight?.let { checkinRules.get().ruleFor(it.carrierIata) }
            if (checkinPageStillUseful(flight, rule, Clock.System.now())) openCheckinPageFromPush(this@MainActivity, eventType, url)
        }
    }

    // Launch and every return to the foreground; GmailAppOpenCheck throttles itself to once an hour.
    override fun onStart() {
        super.onStart()
        if (BuildConfig.GMAIL_IMPORT_ENABLED) gmailAppOpenCheck.get().onForeground()
        calendarAutoPickup.get().onForeground()
    }

    private fun Intent.toIncomingIntent(): IncomingIntent {
        val streams: List<Uri> = when (action) {
            Intent.ACTION_SEND ->
                listOfNotNull(IntentCompat.getParcelableExtra(this, Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE ->
                IntentCompat.getParcelableArrayListExtra(this, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            else -> emptyList()
        }
        return IncomingIntent(
            action = action,
            mimeType = type,
            data = dataString,
            familyAlert = getStringExtra("role") == "friend",
            flightId = getStringExtra(PushContract.KEY_FLIGHT_ID),
            text = getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString(),
            streamUris = streams.map(Uri::toString),
            gmailSuggestionId = getStringExtra(EXTRA_GMAIL_SUGGESTION_ID),
        )
    }
}

@Composable
private fun FlyTrackShell(viewModel: MainViewModel) {
    val navController = rememberNavController()
    val navigator = remember(navController) { NavControllerNavigator(navController) }
    val session by viewModel.session.collectAsStateWithLifecycle()
    val link by viewModel.sharedFlight.collectAsStateWithLifecycle()
    link?.let { request ->
        androidx.compose.runtime.key(request) {
            app.flytrack.feature.share.SharedFlightDialog(request.token) { viewModel.sharedFlight.value = null }
        }
    }
    val nameOwner by viewModel.nameRequiredFor.collectAsStateWithLifecycle(initialValue = null)
    val account = session as? SessionState.SignedIn
    if (link == null && account != null && !account.isAnonymous && nameOwner == account.userId) {
        app.flytrack.feature.profile.RequiredNameDialog(account.userId)
    }

    LaunchedEffect(navigator) {
        viewModel.destinations.collect { destination ->
            when (destination) {
                ShellDestination.Family -> navigator.openFriendsTab()
                is ShellDestination.Flight -> navigator.openFlight(destination.flightId)
                ShellDestination.ImportTicket -> navigator.openImportTicket()
                is ShellDestination.FamilyFlightInvite -> {
                    navigator.openFriendsTab()
                    navigator.openAcceptFriendInvite(destination.code)
                }
                is ShellDestination.AddFromGmail -> navigator.openAddFlightFromGmail(destination.suggestion)
            }
        }
    }

    Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        // The "no server address" strip is for developers: release builds show nothing (spec 5.6).
        if (session == SessionState.NotConfigured && BuildConfig.DEBUG) {
            Column {
                BackendNotConfiguredBanner(Modifier.windowInsetsPadding(WindowInsets.statusBars))
                // The banner already sits below the status bar, so the screens must not add that inset again.
                Box(Modifier.consumeWindowInsets(WindowInsets.statusBars)) {
                    FlyTrackNavHost(navController = navController, navigator = navigator)
                }
            }
        } else {
            FlyTrackNavHost(navController = navController, navigator = navigator)
        }
    }
}

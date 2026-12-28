package app.flytrack.feature.live

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.util.Log
import dagger.hilt.android.qualifiers.ApplicationContext
import app.flytrack.core.model.TrackedFlightDetails
import app.flytrack.data.repo.FlightRepository
import app.flytrack.di.ApplicationScope
import app.flytrack.di.DefaultDispatcher
import app.flytrack.feature.wear.NextFlightPublisher
import app.flytrack.feature.widget.NextFlightWidgetUpdater
import dagger.Binds
import dagger.Module
import dagger.hilt.InstallIn
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicBoolean
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.time.Clock
import kotlin.time.Duration.Companion.minutes

/**
 * What the rest of the app calls to keep the live notification and the widget current. The push
 * sync worker calls [refreshNow] after it wrote a sync payload into Room.
 */
interface LiveUpdates {
    /** Recomputes from Room right now; returns once the notification and the widget are updated. */
    suspend fun refreshNow()
}

/**
 * Drives the live notification and the Next flight widget (free) from Room.
 *
 * Triggers: Room changes while the process lives ([start], called at app start),
 * FCM sync messages ([refreshNow] from the sync worker), and the WorkManager tick ([tick]).
 * Every path ends in the same pure [LivePlanner].
 */
@Singleton
class LiveCoordinator @Inject constructor(
    @ApplicationContext private val context: Context,
    private val flights: FlightRepository,
    private val dismissals: LiveDismissals,
    strings: LiveStrings,
    private val notifier: LiveFlightNotifier,
    private val widget: NextFlightWidgetUpdater,
    /** P3 B9: the Wear OS Tile and complication follow the widget's flight through the Data Layer. */
    private val watch: NextFlightPublisher,
    private val scheduler: LiveScheduler,
    private val clock: Clock,
    @ApplicationScope private val scope: CoroutineScope,
    @DefaultDispatcher private val default: CoroutineDispatcher,
) : LiveUpdates {

    private val planner = LivePlanner(strings)
    private val started = AtomicBoolean(false)
    private val mutex = Mutex()
    private var widgetKey: Any? = null

    private data class Inputs(val tracked: List<TrackedFlightDetails>, val dismissed: Set<String>)

    /** Starts following Room. Idempotent; returns immediately. */
    fun start() {
        if (!started.compareAndSet(false, true)) return
        observeReconnect()
        scope.launch(default) {
            combine(
                flights.observeTrackedFlights(),
                dismissals.dismissed,
                minuteTicker(),
            ) { tracked, dismissed, _ -> Inputs(tracked, dismissed) }
                .collectLatest { apply(it, forceWidget = false) }
        }
    }

    // One callback for the application singleton. A captive portal is not a reconnect.
    private fun observeReconnect() {
        val manager = context.getSystemService(ConnectivityManager::class.java) ?: return
        try {
            val initial = manager.activeNetwork
            val validated = NetworkCapabilities.NET_CAPABILITY_VALIDATED
            val online = manager.getNetworkCapabilities(initial)?.hasCapability(validated) == true
            manager.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                private var current = initial
                private var offline = !online

                override fun onAvailable(network: Network) { current = network }

                override fun onLost(network: Network) {
                    if (current == network) {
                        current = null
                        offline = true
                    }
                }

                override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                    if (network != current) return
                    val restored = offline && capabilities.hasCapability(validated)
                    offline = !capabilities.hasCapability(validated)
                    if (restored) scope.launch(default) { tick() }
                }
            })
        } catch (e: RuntimeException) {
            Log.w(LIVE_LOG_TAG, "Network observer unavailable: ${e.javaClass.simpleName}")
        }
    }

    override suspend fun refreshNow() {
        withContext(default) { guarded("refresh") { apply(currentInputs(), forceWidget = false) } }
    }

    /**
     * The WorkManager tick: fetch the live flight's newest row (best effort, offline is fine: the
     * estimate covers it), then redraw both surfaces. The widget is always redrawn here so its
     * countdown moves on.
     */
    suspend fun tick() = withContext(default) {
        guarded("tick") {
            val before = currentInputs()
            val live = LiveFlightSelector.selectLive(before.tracked, clock.now(), { true }, before.dismissed)
            if (live != null) flights.applyServerSync(live.id)
        }
        guarded("tick") { apply(currentInputs(), forceWidget = true) }
    }

    /** Callers (the sync worker, the tick) must never fail because of the live surfaces. */
    private inline fun guarded(what: String, block: () -> Unit) {
        try {
            block()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(LIVE_LOG_TAG, "live $what failed: ${e.javaClass.simpleName}")
        }
    }

    private suspend fun currentInputs(): Inputs =
        Inputs(flights.observeTrackedFlights().first(), dismissals.dismissed.value)

    private suspend fun apply(inputs: Inputs, forceWidget: Boolean) = mutex.withLock {
        try {
            val now = clock.now()
            val plan = planner.plan(inputs.tracked, now, { true }, inputs.dismissed)
            notifier.render(plan.notification)
            val key = plan.widgetRedrawKey
            if (forceWidget || key != widgetKey) {
                widget.updateAll()
                widgetKey = key
            }
            // Writes only when what the watch draws changed; never throws.
            watch.publish(inputs.tracked, now)
            // Last: when the plan no longer needs the periodic tick, this cancels the running tick
            // worker itself (and its coroutine), so nothing may come after it.
            scheduler.apply(plan)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // Never let a notification or widget failure take the app scope down.
            Log.w(LIVE_LOG_TAG, "live update failed: ${e.javaClass.simpleName}")
        }
    }


    private fun minuteTicker(): Flow<Unit> = flow {
        while (true) {
            emit(Unit)
            delay(1.minutes)
        }
    }
}

@Module
@InstallIn(SingletonComponent::class)
abstract class LiveModule {
    @Binds
    @Singleton
    abstract fun bindLiveStrings(impl: AndroidLiveStrings): LiveStrings

    @Binds
    @Singleton
    abstract fun bindLiveUpdates(impl: LiveCoordinator): LiveUpdates
}

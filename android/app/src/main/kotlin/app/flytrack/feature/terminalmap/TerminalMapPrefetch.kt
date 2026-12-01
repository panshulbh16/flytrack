package app.flytrack.feature.terminalmap

import android.content.Context
import android.util.Log
import androidx.hilt.work.HiltWorker
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import app.flytrack.core.model.TrackedFlightDetails
import app.flytrack.data.repo.FlightRepository
import app.flytrack.di.ApplicationScope
import app.flytrack.di.DefaultDispatcher
import app.flytrack.feature.billing.ProRepository
import dagger.assisted.Assisted
import dagger.assisted.AssistedInject
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.time.Clock
import kotlin.time.Duration
import kotlin.time.Duration.Companion.days
import kotlin.time.Duration.Companion.hours
import kotlin.time.Instant

/** Which airports to download ahead of time, and whether it can wait for Wi-Fi. */
data class TerminalMapPrefetchPlan(
    /** Departure and arrival airports of upcoming tracked flights, soonest first, without duplicates. */
    val airports: List<String>,
    /** A flight leaves within [TerminalMapPrefetchPlanner.URGENT_WITHIN]: use any network, not only unmetered. */
    val urgent: Boolean,
) {
    val isEmpty: Boolean get() = airports.isEmpty()

    companion object {
        val NONE = TerminalMapPrefetchPlan(emptyList(), urgent = false)
    }
}

/**
 * Pure: the airports worth having offline. Pro only (the endpoint is Pro), active (not archived) flights that have
 * not landed yet and leave within [AHEAD]; at most [MAX_AIRPORTS] airports.
 */
object TerminalMapPrefetchPlanner {
    val AHEAD: Duration = 7.days
    val URGENT_WITHIN: Duration = 24.hours
    const val MAX_AIRPORTS = 6

    fun plan(tracked: List<TrackedFlightDetails>, isPro: Boolean, now: Instant): TerminalMapPrefetchPlan {
        if (!isPro) return TerminalMapPrefetchPlan.NONE
        val upcoming = tracked
            .filter { !it.tracking.isArchived }
            .mapNotNull { d ->
                val f = d.flight
                val dep = f.actDep ?: f.estDep ?: f.schedDep ?: return@mapNotNull null
                val arr = f.actArr ?: f.estArr ?: f.schedArr ?: (dep + 6.hours)
                if (arr < now || dep - now > AHEAD) null else dep to f
            }
            .sortedBy { it.first }
        val airports = LinkedHashSet<String>()
        for ((_, f) in upcoming) {
            listOf(f.depIata, f.arrIata).map { it.trim().uppercase() }.filter(TerminalMapContract::isValidIata).forEach { airports += it }
        }
        val urgent = upcoming.any { (dep, _) -> dep - now <= URGENT_WITHIN }
        return TerminalMapPrefetchPlan(airports.take(MAX_AIRPORTS), urgent && airports.isNotEmpty())
    }
}

/**
 * Keeps the maps of upcoming flights on the phone (Pro): follows Room (every flight sync lands there) and the Pro
 * state, and when the set of airports changes enqueues [TerminalMapPrefetchWorker] on an unmetered network
 * (any network when a flight leaves within a day). Started at app start; returns immediately.
 */
@Singleton
class TerminalMapPrefetchScheduler @Inject constructor(
    @ApplicationContext private val context: Context,
    private val flights: FlightRepository,
    private val pro: ProRepository,
    private val clock: Clock,
    @ApplicationScope private val scope: CoroutineScope,
    @DefaultDispatcher private val default: CoroutineDispatcher,
) {
    private val started = AtomicBoolean(false)

    fun start() {
        if (!started.compareAndSet(false, true)) return
        scope.launch(default) {
            try {
                combine(flights.observeTrackedFlights(), pro.observe()) { tracked, proState ->
                    TerminalMapPrefetchPlanner.plan(tracked, proState.isPro, clock.now())
                }
                    .distinctUntilChanged()
                    .collect { plan -> if (!plan.isEmpty) enqueue(plan) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                runCatching { Log.w(LOG_TAG, "prefetch scheduling stopped: ${e.javaClass.simpleName}") }
            }
        }
    }

    private fun enqueue(plan: TerminalMapPrefetchPlan) {
        val network = if (plan.urgent) NetworkType.CONNECTED else NetworkType.UNMETERED
        val request = OneTimeWorkRequestBuilder<TerminalMapPrefetchWorker>()
            .setConstraints(Constraints.Builder().setRequiredNetworkType(network).setRequiresBatteryNotLow(true).build())
            .setInputData(workDataOf(TerminalMapPrefetchWorker.KEY_AIRPORTS to plan.airports.toTypedArray()))
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 1, TimeUnit.MINUTES)
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(TerminalMapPrefetchWorker.UNIQUE_NAME, ExistingWorkPolicy.REPLACE, request)
    }
}

/**
 * Downloads the maps of [KEY_AIRPORTS] that have no fresh copy, one airport at a time (Overpass etiquette). An airport
 * the server is still building is fetched again on a WorkManager retry (at most [MAX_ATTEMPTS] runs).
 */
@HiltWorker
class TerminalMapPrefetchWorker @AssistedInject constructor(
    @Assisted context: Context,
    @Assisted params: WorkerParameters,
    private val maps: TerminalMapRepository,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val airports = inputData.getStringArray(KEY_AIRPORTS).orEmpty()
        var building = false
        for (iata in airports) {
            when (maps.prefetch(iata)) {
                is TerminalMapLoad.Building -> building = true
                // Lost Pro meanwhile: nothing else will work either.
                TerminalMapLoad.ProRequired -> return Result.success()
                // No connection after all: WorkManager waits for the network constraint again.
                TerminalMapLoad.Offline -> return if (runAttemptCount + 1 < MAX_ATTEMPTS) Result.retry() else Result.success()
                else -> Unit
            }
        }
        return if (building && runAttemptCount + 1 < MAX_ATTEMPTS) Result.retry() else Result.success()
    }

    companion object {
        const val UNIQUE_NAME = "terminal-map-prefetch"
        const val KEY_AIRPORTS = "airports"
        const val MAX_ATTEMPTS = 4
    }
}

private const val LOG_TAG = "TerminalMap"

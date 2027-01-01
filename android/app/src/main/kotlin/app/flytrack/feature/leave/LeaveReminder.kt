package app.flytrack.feature.leave

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import androidx.hilt.work.HiltWorker
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import app.flytrack.R
import app.flytrack.core.time.FlightTimeFormat
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.FlightRepository
import app.flytrack.data.repo.SessionState
import app.flytrack.feature.social.ProfileFlagsRepository
import app.flytrack.push.isNotificationPermissionGranted
import app.flytrack.push.notificationIdFor
import app.flytrack.ui.nav.openFlightIntent
import dagger.assisted.Assisted
import dagger.assisted.AssistedInject
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.time.Clock
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Instant
import kotlin.time.toJavaDuration

/** What the reminder worker does when it wakes up. */
sealed interface ReminderDecision {
    data class Notify(val plan: LeavePlan) : ReminderDecision

    /** The departure moved later (a delay): wake up again at [at]. */
    data class Reschedule(val at: Instant) : ReminderDecision
    data object Skip : ReminderDecision
}

/**
 * Re-checks the plan at fire time, so a delay announced after scheduling moves the reminder instead of
 * sending it too early, and a departed, cancelled or untracked flight sends nothing.
 */
fun reminderDecision(plan: LeavePlan?, eligible: Boolean, now: Instant, scheduledAt: Instant? = null): ReminderDecision = when {
    !eligible || plan == null -> ReminderDecision.Skip
    plan.reminderAt - now > EARLY_SLACK -> ReminderDecision.Reschedule(plan.reminderAt)
    // A departure moved earlier can still be worth a reminder at the scheduled time.
    now - maxOf(plan.leaveBy, scheduledAt ?: plan.leaveBy) > LATE_LIMIT -> ReminderDecision.Skip
    else -> ReminderDecision.Notify(plan)
}

/**
 * Waits until the stored session has been read (or [timeout] passes). The worker usually runs in a freshly
 * started process where the session is still [SessionState.Loading]; Pro state read then would be "free"
 * (no profile yet) and a Pro user's reminder would be dropped. True when the session is known.
 */
suspend fun awaitSessionKnown(session: Flow<SessionState>, timeout: Duration = SESSION_TIMEOUT): Boolean =
    withTimeoutOrNull(timeout) { session.first { it !is SessionState.Loading } } != null

private val SESSION_TIMEOUT = 15.seconds

/** WorkManager may wake a little early; within this the reminder is sent. */
private val EARLY_SLACK = 2.minutes

/** A reminder this far after "leave by" (phone was off, Doze) is no longer useful. */
private val LATE_LIMIT = 30.minutes

/** Schedules the local "time to leave" notification at `leaveBy` (contract section 5). */
interface LeaveReminderScheduler {
    fun schedule(flightId: String, at: Instant, userId: String)
    fun cancel(flightId: String, userId: String)
    fun reschedule(flightId: String, at: Instant, userId: String) = schedule(flightId, at, userId)
}

/** WorkManager: one unique job per account and flight, replaced when the time changes. Nothing reaches a server. */
@Singleton
class WorkManagerLeaveReminderScheduler @Inject constructor(
    @ApplicationContext private val context: Context,
    private val clock: Clock,
) : LeaveReminderScheduler {

    private val queue = ReminderQueue(
        replace = ::enqueue,
        remove = { id, owner ->
            WorkManager.getInstance(context).cancelUniqueWork(workName(id, owner))
        },
    )

    override fun schedule(flightId: String, at: Instant, userId: String) = queue.schedule(flightId, at, userId)
    override fun cancel(flightId: String, userId: String) = queue.cancel(flightId, userId)
    override fun reschedule(flightId: String, at: Instant, userId: String) = queue.reschedule(flightId, at, userId)

    private fun enqueue(flightId: String, at: Instant, userId: String) {
        val delay = (at - clock.now()).coerceAtLeast(kotlin.time.Duration.ZERO)
        val manager = WorkManager.getInstance(context)
        // Retire the old flight-only key when replacing it with confirmed owner work.
        manager.cancelUniqueWork(workName(flightId))
        manager.enqueueUniqueWork(
            workName(flightId, userId),
            ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<LeaveReminderWorker>()
                .setInitialDelay(delay.toJavaDuration())
                .setInputData(workDataOf(KEY_FLIGHT_ID to flightId, KEY_USER_ID to userId, KEY_AT to at.toEpochMilliseconds()))
                .addTag(WORK_TAG)
                .build(),
        )
    }

    internal companion object {
        const val KEY_FLIGHT_ID = "flight_id"
        const val KEY_USER_ID = "user_id"
        const val KEY_AT = "at"
        const val WORK_TAG = "leave-reminder"
        fun workName(flightId: String, owner: String) = "leave-reminder-v2:${owner.length}:$owner:$flightId"
        fun workName(flightId: String) = "leave-reminder:$flightId"
    }
}

@HiltWorker
class LeaveReminderWorker @AssistedInject constructor(
    @Assisted context: Context,
    @Assisted params: WorkerParameters,
    private val flights: FlightRepository,
    private val travel: TravelTimeStore,
    private val auth: AuthRepository,
    private val scheduler: LeaveReminderScheduler,
    private val clock: Clock,
    private val profileFlags: ProfileFlagsRepository,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val flightId = inputData.getString(WorkManagerLeaveReminderScheduler.KEY_FLIGHT_ID) ?: return Result.success()
        try {
            val owner = inputData.getString(WorkManagerLeaveReminderScheduler.KEY_USER_ID)
            if (owner.isNullOrBlank()) return Result.success()
            if (!awaitSessionKnown(auth.session)) return Result.retry()
            val tracked = flights.observeTrackedFlight(flightId).first()?.takeUnless { it.tracking.isArchived }
                ?: return Result.success()
            val flight = tracked.flight
            // Never deliver the previous account's job if another person tracks the same flight.
            val userId = tracked.tracking.userId
            if (!ownsReminder(auth.currentUserId, userId, owner)) return Result.success()
            // P3 B12: crew mode mutes when-to-leave reminders (crew report times are not passenger times).
            if (profileFlags.crewMode.first()) return Result.success()
            val minutes = travel.travelMinutes(userId, flightId, flight.depIata).first() ?: LeaveRules.DEFAULT_TRAVEL_MIN
            val now = clock.now()
            val scheduledAt = inputData.getLong(WorkManagerLeaveReminderScheduler.KEY_AT, 0L).takeIf { it > 0 }?.let { Instant.fromEpochMilliseconds(it) }
            // Preferences and travel reads suspend. Recheck before posting or replacing work.
            if (!ownsReminder(auth.currentUserId, userId, owner)) return Result.success()
            when (val decision = reminderDecision(leavePlan(flight, minutes, fogAtDep = false, now = now), true, now, scheduledAt)) {
                is ReminderDecision.Notify -> {
                    if (isStopped || !LeaveNotifier.notificationsEnabled(applicationContext)) return Result.success()
                    postLeaveOnce(applicationContext.noBackupFilesDir, owner, flightId, decision.plan.reminderAt.toEpochMilliseconds()) {
                        !isStopped && ownsReminder(auth.currentUserId, userId, owner) &&
                            LeaveNotifier.show(applicationContext, flightId, flight.designator, flight.depAirport?.displayCity ?: flight.depIata, decision.plan)
                    }
                }
                is ReminderDecision.Reschedule -> {
                    scheduler.reschedule(flightId, decision.at, userId)
                }
                ReminderDecision.Skip -> Unit
            }
        } catch (_: java.io.IOException) {
            return Result.retry()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            android.util.Log.w(LOG_TAG, "leave reminder failed: ${e.javaClass.simpleName}")
        }
        return Result.success()
    }

    private companion object {
        const val LOG_TAG = "FlyTrackLeave"
    }
}

/** Posts the reminder on its own channel; a tap opens the flight. */
internal object LeaveNotifier {
    const val CHANNEL_ID = "leave_reminders"

    fun notificationsEnabled(context: Context): Boolean {
        if (!isNotificationPermissionGranted(context)) return false
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        // The channel is created on first delivery. A missing channel is still eligible.
        return manager.areNotificationsEnabled() &&
            manager.getNotificationChannel(CHANNEL_ID)?.importance != NotificationManager.IMPORTANCE_NONE
    }

    fun show(context: Context, flightId: String, designator: String, depCity: String, plan: LeavePlan): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, context.getString(R.string.leave_channel_name), NotificationManager.IMPORTANCE_HIGH).apply {
                description = context.getString(R.string.leave_channel_description)
            },
        )
        val tag = "$flightId:leave"
        val id = notificationIdFor(tag)
        val leaveAt = FlightTimeFormat.time(plan.leaveBy, plan.depTz)
        val departs = FlightTimeFormat.time(plan.departure, plan.depTz)
        val title = context.getString(R.string.leave_notification_title, leaveAt, designator)
        val body = context.getString(R.string.leave_notification_body, departs, plan.travelMinutes, depCity)
        val pending = PendingIntent.getActivity(
            context,
            id,
            openFlightIntent(context, flightId),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setColor(context.getColor(R.color.midnight))
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pending)
            .setCategory(Notification.CATEGORY_REMINDER)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .build()
        try {
            manager.notify(tag, id, notification)
            return true
        } catch (_: SecurityException) {
            return false
        }
    }
}

/** Legacy work without an owner cannot prove which account created it. */
internal fun ownsReminder(session: String?, tracked: String, owner: String?): Boolean =
    !owner.isNullOrBlank() && owner == session && owner == tracked

internal class ReminderQueue(
    private val replace: (String, Instant, String) -> Unit,
    private val remove: (String, String) -> Unit,
) : LeaveReminderScheduler {
    private val scheduled = mutableMapOf<Pair<String, String>, Instant>()

    @Synchronized
    override fun schedule(flightId: String, at: Instant, userId: String) {
        if (userId.isBlank() || scheduled[flightId to userId] == at) return
        reschedule(flightId, at, userId)
    }

    // An early wake consumes the original work even when the target time has not changed.
    @Synchronized
    override fun reschedule(flightId: String, at: Instant, userId: String) {
        if (userId.isBlank()) return
        replace(flightId, at, userId)
        scheduled[flightId to userId] = at
    }

    @Synchronized
    override fun cancel(flightId: String, userId: String) {
        // WorkManager survives process death. The deduplication map does not.
        if (userId.isBlank()) return
        scheduled.remove(flightId to userId)
        remove(flightId, userId)
    }
}

/** An already running legacy job can outlive cancellation. Claim the occurrence, not the job.
 * File creation is atomic across workers and process restarts. No booking text is stored.
 */
internal fun postLeaveOnce(dir: java.io.File, owner: String, flightId: String, at: Long, post: () -> Boolean): Boolean {
    val claims = java.io.File(dir, "leave-claims")
    if (!claims.isDirectory && !claims.mkdirs() && !claims.isDirectory) throw java.io.IOException("Reminder storage unavailable")
    val event = "${WorkManagerLeaveReminderScheduler.workName(flightId, owner)}:$at"
    val digest = java.security.MessageDigest.getInstance("SHA-256").digest(event.toByteArray())
    val key = digest.joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') }
    val claim = java.io.File(claims, key)
    if (!claim.createNewFile()) return false
    var sent = false
    try {
        sent = post()
        return sent
    } finally {
        if (!sent) claim.delete()
        // Only expired occurrence markers in this app-private directory.
        val expiry = System.currentTimeMillis() - 48L * 60 * 60 * 1000
        claims.listFiles()?.forEach { if (it != claim && it.lastModified() in 1L until expiry) it.delete() }
    }
}

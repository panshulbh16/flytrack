package app.flytrack.staging

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.AtomicFile
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withTimeoutOrNull
import android.net.Uri
import com.google.android.gms.wearable.Wearable
import app.flytrack.feature.calendarimport.CalendarPickupState
import app.flytrack.feature.wear.WearNextFlight
import kotlinx.serialization.json.*

/** Read-only diagnostics: no Auth calls, resets, notification cancellation or widget updates. */
class LocalCleanupProbeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        check(context.packageName=="com.flightnudge.app.localstaging")
        check(intent.action=="app.flytrack.LOCAL_CLEANUP_PROBE")
        val nonce=requireNotNull(intent.getStringExtra("probe_id"))
        val pending=goAsync()
        CoroutineScope(Dispatchers.IO).launch {
            try {
                val entry=EntryPointAccessors.fromApplication(context.applicationContext,LocalAuthEntryPoint::class.java)
                val prefs=entry.preferences().data.first().asMap().mapKeys {it.key.name}
                val markerKeys=java.io.File(context.filesDir,"cleanup-marker-keys.json").readText()
                val seeded=Json.parseToJsonElement(markerKeys).jsonArray.map {it.jsonPrimitive.content}
                val notifications=context.getSystemService(NotificationManager::class.java).activeNotifications
                val calendar = entry.calendarImport().state.first()
                val wearItem = try {
                    withTimeoutOrNull(2500L) {
                        val uri = Uri.Builder().scheme("wear").path(WearNextFlight.PATH).build()
                        val items = Wearable.getDataClient(context).getDataItems(uri).await()
                        try {
                            if (items.count == 0) "absent"
                            else if (items.any { item -> item.data?.decodeToString()?.contains("4401") == true }) "marker"
                            else "other"
                        } finally {
                            items.release()
                        }
                    } ?: "timeout"
                } catch (e: com.google.android.gms.common.api.ApiException) {
                    "api_status_${e.statusCode}"
                }
                val snapshot=buildJsonObject {
                    put("probe_id",nonce)
                    put("calendar_default",calendar == CalendarPickupState())
                    put("calendar_seeded",!calendar.autoPickup && calendar.promoDone &&
                        calendar.lastAutoScanAt != null && calendar.lastScanAt != null &&
                        calendar.seen.singleOrNull()?.id == "delete-calendar-seen" &&
                        calendar.dismissed.singleOrNull()?.id == "delete-calendar-dismissed" &&
                        calendar.pending.singleOrNull()?.id == "delete-calendar-pending")
                    put("wear_data_item",wearItem)
                    put("remaining_account_keys",buildJsonArray {seeded.filter {it in prefs}.sorted().forEach {add(it)}})
                    put("seed_values_present",prefs["cloud_ticket_parsing_consent"]==true &&
                        prefs["flight_log_density"]=="compact" && prefs["leave_travel_minutes_DEL"]==77 &&
                        prefs["local_cleanup_future_account_key"]==true &&
                        (prefs["settings_default_muted_alerts"] as? Set<*>)?.contains("gate_change")==true &&
                        prefs["last_registered_fcm_token"]=="LOCAL_CLEANUP_TOKEN" &&
                        prefs["last_registered_fcm_user_id"]==entry.authRepository().currentUserId &&
                        (prefs["save_card_dismissed_at"] as? Long)?.let {it>0}==true)
                    put("appearance",prefs["appearance"]?.toString())
                    put("tour_seen",prefs["first_run_tour_seen"]==true)
                    put("permission_asked",prefs["notification_permission_asked"]==true)
                    put("pending_merge_present",entry.pendingMerges().load()!=null)
                    put("dismissal_count",entry.dismissals().dismissed.value.size)
                    put("notifications",buildJsonArray { notifications.forEach {n->add(buildJsonObject {
                        put("id",n.id);put("tag",n.tag);put("ongoing",n.isOngoing)
                    })}})
                }
                val file=AtomicFile(java.io.File(context.filesDir,"local-cleanup-probe.json"))
                val stream=file.startWrite()
                try {stream.write(snapshot.toString().toByteArray());file.finishWrite(stream)}
                catch(e:Exception){file.failWrite(stream);throw e}
            } finally {pending.finish()}
        }
    }
}

package app.flytrack.staging

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.appwidget.AppWidgetHost
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.os.Bundle
import androidx.datastore.preferences.core.*
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.flytrack.BuildConfig
import app.flytrack.MainActivity
import app.flytrack.R
import app.flytrack.feature.account.PendingMerge
import app.flytrack.feature.calendarimport.CalendarPickupState
import app.flytrack.feature.calendarimport.PendingFind
import app.flytrack.feature.calendarimport.PickupEntry
import kotlinx.datetime.LocalDate
import app.flytrack.feature.widget.NextFlightWidgetReceiver
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LocalDeletionSurfacesTest {
    @Test fun seedCleanupSurfaces()=runBlocking {
        val context=InstrumentationRegistry.getInstrumentation().targetContext
        check(context.packageName=="com.flightnudge.app.localstaging")
        check(BuildConfig.SUPABASE_URL=="http://127.0.0.1:54391")
        val scenario=ActivityScenario.launch(MainActivity::class.java)
        try {
            val entry=EntryPointAccessors.fromApplication(context.applicationContext,LocalAuthEntryPoint::class.java)
            assertEquals(app.flytrack.core.result.AuthResult.Success,entry.authRepository().ensureSignedIn())
            assertEquals(app.flytrack.core.result.ActionResult.Success,entry.flights().refresh())
            val user=requireNotNull(entry.authRepository().currentUserId)
            val now=System.currentTimeMillis()
            entry.preferences().edit {p->
                p[stringPreferencesKey("appearance")]="DARK"
                p[booleanPreferencesKey("first_run_tour_seen")]=true
                p[booleanPreferencesKey("notification_permission_asked")]=true
                p[booleanPreferencesKey("cloud_ticket_parsing_consent")]=true
                p[stringPreferencesKey("flight_log_density")]="compact"
                p[longPreferencesKey("save_card_dismissed_at")]=now
                p[stringPreferencesKey("last_registered_fcm_token")]="LOCAL_CLEANUP_TOKEN"
                p[stringPreferencesKey("last_registered_fcm_user_id")]=user
                p[intPreferencesKey("leave_travel_minutes_DEL")]=77
                p[stringSetPreferencesKey("settings_default_muted_alerts")]=setOf("gate_change")
                p[booleanPreferencesKey("local_cleanup_future_account_key")]=true
            }
            val keys=listOf("cloud_ticket_parsing_consent","flight_log_density","save_card_dismissed_at",
                "last_registered_fcm_token","last_registered_fcm_user_id","leave_travel_minutes_DEL",
                "settings_default_muted_alerts","local_cleanup_future_account_key")
            assertTrue(entry.preferences().data.first().asMap().keys.map {it.name}.containsAll(keys))
            java.io.File(context.filesDir,"cleanup-marker-keys.json").writeText(buildJsonArray {keys.forEach {add(it)}}.toString())
            val date = LocalDate.parse(java.time.LocalDate.now().plusDays(1).toString())
            val calendar = CalendarPickupState(
                autoPickup = false,
                lastAutoScanAt = now,
                lastScanAt = now,
                promoDone = true,
                seen = listOf(PickupEntry("delete-calendar-seen", "seen-marker", date)),
                dismissed = listOf(PickupEntry("delete-calendar-dismissed", "dismissed-marker", date)),
                pending = listOf(PendingFind("delete-calendar-pending", "pending-marker", "6E 4401", "6E", "4401", date = date)),
            )
            entry.calendarImport().update(date) { calendar }
            assertEquals(calendar, entry.calendarImport().state.first())
            entry.pendingMerges().save(PendingMerge("LOCAL_CLEANUP_PENDING_MERGE",now+86400000,1,true))
            entry.dismissals().dismiss("local-cleanup-dismissed")
            val db=entry.database().openHelper.writableDatabase
            db.execSQL("UPDATE flights SET sched_dep=?,sched_arr=?,flight_number='4401' WHERE id='44444444-0000-0000-0000-000000000001'",arrayOf(now+3600000,now+10800000))
            db.execSQL("UPDATE profiles SET plan='pro' WHERE id=?",arrayOf(user))
            val host=AppWidgetHost(context,6255)
            val manager=AppWidgetManager.getInstance(context)
            val provider=ComponentName(context,NextFlightWidgetReceiver::class.java)
            val ids=listOf(120,60).map {height->
                val id=host.allocateAppWidgetId()
                val width=if(height==120)200 else 160
                val options=Bundle().apply {
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH,width)
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH,width)
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT,height)
                    putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT,height)
                }
                assertTrue("Bind permission must be granted only to local staging",manager.bindAppWidgetIdIfAllowed(id,provider,options))
                id
            }
            java.io.File(context.filesDir,"cleanup-widget-ids").writeText(ids.joinToString(","))
            entry.widgetUpdater().updateAll()
            entry.live().refreshNow()
            val notifications=context.getSystemService(NotificationManager::class.java)
            notifications.createNotificationChannel(NotificationChannel("local_cleanup", "Local cleanup test",NotificationManager.IMPORTANCE_LOW))
            for(id in listOf(96001,96002))notifications.notify(id,Notification.Builder(context,"local_cleanup")
                .setSmallIcon(R.drawable.ic_notification).setContentTitle("Local account cleanup marker")
                .setContentText("Synthetic old account notification").setOngoing(id==96002).build())
            val deadline=System.currentTimeMillis()+10000
            while(System.currentTimeMillis()<deadline &&
                !notifications.activeNotifications.any {it.id==96002&&it.isOngoing})delay(100)
            assertTrue(notifications.areNotificationsEnabled())
            assertTrue(notifications.activeNotifications.any {it.id==96001})
            assertTrue(notifications.activeNotifications.any {it.id==96002&&it.isOngoing})
            assertNotNull(entry.pendingMerges().load())
            assertEquals(setOf("local-cleanup-dismissed"),entry.dismissals().dismissed.value)
        } finally {scenario.close()}
    }
}

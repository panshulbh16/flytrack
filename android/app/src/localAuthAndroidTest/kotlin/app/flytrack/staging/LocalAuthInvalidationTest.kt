package app.flytrack.staging

import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.flytrack.BuildConfig
import app.flytrack.MainActivity
import app.flytrack.core.result.AuthResult
import app.flytrack.data.local.FlyTrackDatabase
import dagger.hilt.android.EntryPointAccessors
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.net.HttpURLConnection
import java.net.URI

/** Real out-of-band GoTrue invalidation; REST503 cannot erase markers and hide a cache leak. */
@RunWith(AndroidJUnit4::class)
class LocalAuthInvalidationTest {
    /** Seed real singleton Room data, then let the host drive the normal UI without instrumentation. */
    @Test
    fun seedInAppDeletion() = runBlocking {
        val context=InstrumentationRegistry.getInstrumentation().targetContext
        check(context.packageName=="com.flightnudge.app.localstaging")
        check(BuildConfig.SUPABASE_URL=="http://127.0.0.1:54391")
        val scenario=ActivityScenario.launch(MainActivity::class.java)
        try {
            val entry=EntryPointAccessors.fromApplication(context.applicationContext,LocalAuthEntryPoint::class.java)
            assertEquals(AuthResult.Success,entry.authRepository().ensureSignedIn())
            val user=requireNotNull(entry.authRepository().currentUserId)
            val db=entry.database().openHelper.writableDatabase
            db.execSQL("INSERT INTO flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status,has_pro_insight) VALUES('delete-marker','AI','101','2026-12-11','DEL','BOM','scheduled',0)")
            db.execSQL("INSERT INTO user_flights(id,user_id,flight_id,pnr,note,source,notify_prefs) VALUES('delete-marker',?,'delete-marker','LOCAL1','Delete marker','manual','{}')",arrayOf(user))
            db.execSQL("INSERT INTO gmail_seen_messages(message_id) VALUES('delete-marker')")
            java.io.File(context.cacheDir,"shared_cards").mkdirs()
            java.io.File(context.cacheDir,"shared_cards/delete-marker").writeText("local marker")
            java.io.File(context.filesDir,"in-app-delete-seed.json").writeText("{\"user\":\"$user\"}")
        } finally {scenario.close()}
    }

    @Test
    fun invalidatedSessionRecoversWithoutPreviousAccountData() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val kind = requireNotNull(InstrumentationRegistry.getArguments().getString("invalidationCase"))
        check(kind in setOf("revoke", "delete"))
        check(context.packageName == "com.flightnudge.app.localstaging")
        check(BuildConfig.SUPABASE_URL == "http://127.0.0.1:54391")
        val health = URI(BuildConfig.SUPABASE_URL + "/auth/v1/health").toURL().openConnection() as HttpURLConnection
        try {
            health.connectTimeout=5000;health.readTimeout=5000
            check(health.responseCode==200)
            check(Json.parseToJsonElement(health.inputStream.bufferedReader().readText()).jsonObject["version"]?.jsonPrimitive?.content=="v2.199.0")
        } finally {health.disconnect()}
        val scenario = ActivityScenario.launch(MainActivity::class.java)
        try {
            val entry = EntryPointAccessors.fromApplication(context.applicationContext, LocalAuthEntryPoint::class.java)
            val repository = entry.authRepository()
            val client = requireNotNull(entry.clientProvider().client)
            val db = entry.database()
            assertEquals(AuthResult.Success, repository.ensureSignedIn())
            val old = requireNotNull(client.auth.currentSessionOrNull())
            val oldUser = requireNotNull(repository.currentUserId)
            val sqlite = db.openHelper.writableDatabase
            sqlite.execSQL("INSERT INTO flights(id,carrier_iata,flight_number,flight_date,dep_iata,arr_iata,status,has_pro_insight) VALUES('local-stale-flight','AI','101','2026-12-11','DEL','BOM','scheduled',0)")
            sqlite.execSQL("INSERT INTO user_flights(id,user_id,flight_id,pnr,note,source,notify_prefs) VALUES('local-stale-tracker',?,'local-stale-flight','LOCAL1','Old account marker','manual','{}')",arrayOf(oldUser))
            sqlite.execSQL("INSERT OR REPLACE INTO profiles(id,display_name,plan) VALUES(?,'LOCAL_INVALIDATED_OWNER','free')",arrayOf(oldUser))
            sqlite.execSQL("INSERT INTO gmail_seen_messages(message_id) VALUES('local-stale-message')")
            assertEquals(4, markers(db))
            val signal = java.io.File(context.filesDir,"auth-invalidation-signal.json")
            if (kind == "revoke") {
                // Raw server logout intentionally leaves the SDK's local session untouched.
                val revoke = URI(BuildConfig.SUPABASE_URL+"/auth/v1/logout?scope=global").toURL().openConnection() as HttpURLConnection
                try {
                    revoke.requestMethod="POST";revoke.connectTimeout=5000;revoke.readTimeout=5000
                    revoke.setRequestProperty("Authorization","Bearer "+old.accessToken)
                    revoke.setRequestProperty("apikey",BuildConfig.SUPABASE_ANON_KEY)
                    assertEquals(204,revoke.responseCode)
                } finally {revoke.disconnect()}
            } else {
                signal.writeText(buildJsonObject {put("action","delete");put("user",oldUser)}.toString())
                val ack=java.io.File(context.filesDir,"auth-invalidation-deleted")
                val deadline=System.currentTimeMillis()+15000
                while(!ack.exists()&&System.currentTimeMillis()<deadline)delay(250)
                check(ack.exists()){"Local real Auth admin deletion was not acknowledged"}
            }
            val deadline=System.currentTimeMillis()+90000
            while(System.currentTimeMillis()<deadline) {
                val id=repository.currentUserId
                if(client.auth.sessionStatus.value is SessionStatus.NotAuthenticated || (id!=null&&id!=oldUser))break
                delay(250)
            }
            val detectedUser=repository.currentUserId
            assertTrue("SDK must detect server invalidation", client.auth.sessionStatus.value is SessionStatus.NotAuthenticated || (detectedUser!=null&&detectedUser!=oldUser))
            // Same operation used by normal repository requests/bootstrap after definite sign-out.
            assertEquals(AuthResult.Success,repository.ensureSignedIn())
            val replacement=requireNotNull(repository.currentUserId)
            assertTrue("Recovery must create a distinct anonymous guest",replacement!=oldUser)
            assertTrue(client.auth.currentSessionOrNull()?.user?.isAnonymous==true)
            val remaining=markers(db)
            java.io.File(context.filesDir,"auth-invalidation-result.json").writeText(buildJsonObject {
                put("case",kind);put("old_user",oldUser);put("new_user",replacement)
                put("cached_markers_before",4);put("cached_markers_after",remaining)
                put("pid",android.os.Process.myPid())
            }.toString())
            assertEquals("Old-account cache must be cleared before a replacement guest can use the app",0,remaining)
        } finally {scenario.close()}
    }

    private fun markers(db:FlyTrackDatabase):Int {
        var total=0
        for(query in listOf("SELECT count(*) FROM flights WHERE id='local-stale-flight'",
            "SELECT count(*) FROM user_flights WHERE id='local-stale-tracker'",
            "SELECT count(*) FROM profiles WHERE display_name='LOCAL_INVALIDATED_OWNER'",
            "SELECT count(*) FROM gmail_seen_messages WHERE message_id='local-stale-message'")) {
            db.openHelper.readableDatabase.query(query).use {it.moveToFirst();total+=it.getInt(0)}
        }
        return total
    }
}

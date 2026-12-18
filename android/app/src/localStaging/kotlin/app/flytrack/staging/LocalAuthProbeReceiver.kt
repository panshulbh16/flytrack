package app.flytrack.staging

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import android.util.AtomicFile
import android.util.Base64
import app.flytrack.BuildConfig
import app.flytrack.data.repo.SessionState
import dagger.hilt.android.EntryPointAccessors
import io.github.jan.supabase.auth.auth
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put

/** Only localStaging; a DUMP-authorized shell can read singleton state without triggering Auth work.
 * Never deliver this receiver during held Doze or between force-stop and intended cold start.
 */
class LocalAuthProbeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        check(context.packageName == "com.flightnudge.app.localstaging")
        check(BuildConfig.SUPABASE_URL == "http://127.0.0.1:54391")
        check(intent.action == "app.flytrack.LOCAL_AUTH_PROBE")
        val entry = EntryPointAccessors.fromApplication(context.applicationContext, LocalAuthEntryPoint::class.java)
        val repository = entry.authRepository()
        val auth = requireNotNull(entry.clientProvider().client).auth
        val session = auth.currentSessionOrNull()
        val account = repository.session.value
        val power = context.getSystemService(PowerManager::class.java)
        val result = buildJsonObject {
            put("probe_id", requireNotNull(intent.getStringExtra("probe_id")))
            put("pid", android.os.Process.myPid())
            put("time_unix_ms", System.currentTimeMillis())
            put("auth_status", auth.sessionStatus.value.javaClass.simpleName)
            put("repository_state", account.javaClass.simpleName)
            repository.currentUserId?.let { put("repository_user", it) }
            if (account is SessionState.SignedIn) put("repository_anonymous", account.isAnonymous)
            put("ignoring_battery_optimizations", power.isIgnoringBatteryOptimizations(context.packageName))
            put("device_idle", power.isDeviceIdleMode)
            if (session != null) {
                val encoded = session.accessToken.split('.')[1]
                val claims = Json.parseToJsonElement(String(Base64.decode(encoded, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING))).jsonObject
                for (key in listOf("sub", "session_id", "iat", "exp")) claims[key]?.let { put(key,it) }
            }
        }
        val target = AtomicFile(java.io.File(context.filesDir, "local-auth-probe.json"))
        val stream = target.startWrite()
        try {
            stream.write(result.toString().toByteArray())
            target.finishWrite(stream)
        } catch (failure: Exception) {
            target.failWrite(stream)
            throw failure
        }
    }
}

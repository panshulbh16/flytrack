package app.flytrack.feature.share

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.flytrack.BuildConfig
import app.flytrack.R
import app.flytrack.feature.flights.presentation.toCardUiModel
import app.flytrack.feature.flights.ui.FlightCard
import app.flytrack.feature.friends.LinkedFlight
import app.flytrack.feature.friends.parseLinkedFlight
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlin.time.Clock
import kotlin.time.TimeSource

/** No signed-in session, disk cache, redirects or personal tracking writes for a bearer link. */
private suspend fun fetchLinkedFlight(token: String): LinkedFlight? = withContext(Dispatchers.IO) {
    val start = TimeSource.Monotonic.markNow()
    val root = BuildConfig.SUPABASE_URL.trimEnd('/')
    if (!root.startsWith("https://")) throw IOException("Missing share endpoint")
    val connection = URL("$root/functions/v1/shared-flight?t=$token").openConnection() as HttpURLConnection
    try {
        connection.useCaches = false
        connection.instanceFollowRedirects = false
        connection.connectTimeout = 10_000
        connection.readTimeout = 10_000
        if (BuildConfig.SUPABASE_ANON_KEY.isNotEmpty()) connection.setRequestProperty("apikey", BuildConfig.SUPABASE_ANON_KEY)
        when (connection.responseCode) {
            200 -> parseLinkedFlight(connection.inputStream.bufferedReader().use { it.readText() }, start)
            404, 410 -> null
            else -> throw IOException("Shared flight unavailable")
        }
    } finally {
        connection.disconnect()
    }
}

/** A fresh dialog per link, independent of the signed-in navigator. */
@Composable
internal fun SharedFlightDialog(token: String?, onDismiss: () -> Unit) {
    val owner = LocalLifecycleOwner.current
    var current by remember { mutableStateOf<LinkedFlight?>(null) }
    var ended by remember { mutableStateOf(token == null) }
    var failed by remember { mutableStateOf(false) }
    var retry by remember { mutableIntStateOf(0) }
    LaunchedEffect(owner, retry, ended) {
        if (token == null || ended) return@LaunchedEffect
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            failed = false
            try {
                while (!ended) {
                    val response = fetchLinkedFlight(token)
                    if (response == null) { ended = true; break }
                    current = response
                    delay(30_000)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                failed = true
            } finally {
                current = null
            }
        }
    }
    LaunchedEffect(current) {
        val result = current ?: return@LaunchedEffect
        delay(-result.deadline.elapsedNow())
        if (current === result) { current = null; ended = true }
    }
    Dialog(onDismissRequest = onDismiss) {
        Surface(shape = MaterialTheme.shapes.extraLarge) {
            Column(
                Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(stringResource(R.string.shared_flight_title), style = MaterialTheme.typography.titleLarge)
                val result = current
                when {
                    ended -> Text(stringResource(R.string.shared_flight_ended))
                    failed -> {
                        Text(stringResource(R.string.friends_message_offline))
                        TextButton(onClick = { retry++ }) { Text(stringResource(R.string.action_retry)) }
                    }
                    result != null && !result.deadline.hasPassedNow() -> FlightCard(result.flight.toCardUiModel(Clock.System.now()))
                    else -> CircularProgressIndicator()
                }
                TextButton(onClick = onDismiss, modifier = Modifier.align(Alignment.End)) { Text(stringResource(android.R.string.ok)) }
            }
        }
    }
}

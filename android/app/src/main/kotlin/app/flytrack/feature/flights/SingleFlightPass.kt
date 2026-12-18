package app.flytrack.feature.flights

import android.app.Activity
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalContext
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import app.flytrack.data.repo.AuthRepository
import app.flytrack.feature.billing.BillingGateway
import app.flytrack.feature.billing.ActivityPurchaseHost
import app.flytrack.feature.billing.PurchaseOutcome
import app.flytrack.feature.friends.RemoteResult
import app.flytrack.feature.friends.Wave2Caller
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put


@HiltViewModel
class SingleFlightPassModel @Inject constructor(
    private val caller: Wave2Caller,
    private val billing: BillingGateway,
    private val auth: AuthRepository,
) : ViewModel() {
    val label = MutableStateFlow("")
    private var owner: String? = null
    private var claim = false
    private var pending = false
    private var price: String? = null
    private var busy = false

    fun check(id: String, activity: Activity?, unlocked: (String?) -> Unit) {
        if (busy) return
        busy = true
        viewModelScope.launch {
            try {
                val result = caller.call { api, uid ->
                    if (activity != null && uid != owner) return@call uid to "unavailable"
                    uid to api.rpc("single_flight_pass", buildJsonObject {
                        put("p_flight", id)
                        put("p_claim", activity != null && claim)
                    }).jsonPrimitive.content
                }
                if (result !is RemoteResult.Ok) {
                    if (activity != null) label.value = "Check flight pass"
                    return@launch
                }
                val (uid, status) = result.value
                if (owner != uid) { price = null; pending = false }
                owner = uid
                claim = status == "available"
                unlocked(if (status == "unlocked") uid else null)
                label.value = when (status) {
                    "available" -> "Use pass on this flight"
                    "unlocked" -> "Single Flight Pass active"
                    "purchase" -> offer(uid, activity)
                    else -> ""
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                price = null
                label.value = if (activity == null) "" else "Check flight pass"
            } finally { busy = false }
        }
    }

    private suspend fun offer(uid: String, activity: Activity?): String {
        if (pending) {
            if (activity != null) billing.syncPurchases()
            return "Check pending pass"
        }
        if (!billing.isAvailable) return ""
        billing.start()
        val quoted = billing.singleFlightPrice()?.formatted ?: return ""
        val displayed = price
        price = quoted
        if (activity == null || displayed != quoted) return "Pro for this flight · $quoted"
        if (auth.currentUserId != uid) return ""
        return when (billing.purchaseSingleFlight(ActivityPurchaseHost(activity), uid, quoted)) {
            PurchaseOutcome.Purchased -> {
                claim = true
                "Use pass on this flight"
            }
            PurchaseOutcome.Pending, PurchaseOutcome.AlreadyOwned -> {
                pending = true
                "Check pending pass"
            }
            else -> "Pro for this flight · $quoted"
        }
    }
}

@Composable
internal fun SingleFlightPass(id: String, detail: FlightDetailViewModel) {
    val vm = hiltViewModel<SingleFlightPassModel>(key = "pass:$id")
    val activity = LocalContext.current as? Activity
    val label by vm.label.collectAsStateWithLifecycle()
    LaunchedEffect(id) { vm.check(id, null, detail::setPassOwner) }
    if (label.isNotEmpty()) TextButton(
        enabled = activity != null && label != "Single Flight Pass active",
        onClick = { vm.check(id, activity, detail::setPassOwner) },
    ) { Text(label) }
}

package app.flytrack.feature.billing

import app.flytrack.BuildConfig
import app.flytrack.core.result.ActionResult
import app.flytrack.data.repo.AuthRepository
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import javax.inject.Inject

/** Local staging allows server-side web restores but never starts Play checkout. */
class NoopBilling @Inject constructor(
    private val receipts: PlayReceipts,
    private val auth: AuthRepository,
) : BillingGateway {
    override val isAvailable: Boolean = BuildConfig.BUILD_TYPE == "localStaging"
    override val storeEntitlement: StateFlow<StoreEntitlement?> = MutableStateFlow<StoreEntitlement?>(null).asStateFlow()
    override fun start() = Unit
    override suspend fun loadOffer(): OfferResult = OfferResult.NotAvailable
    override suspend fun purchase(host: PurchaseHost, plan: PlanKind): PurchaseOutcome = PurchaseOutcome.NotAvailable
    override suspend fun restore(): RestoreOutcome {
        if (!isAvailable) return RestoreOutcome.NotAvailable
        val owner = auth.currentUserId ?: return RestoreOutcome.NotAvailable
        val status = receipts.status()
        return when {
            auth.currentUserId != owner -> RestoreOutcome.Failed("account changed")
            status.result == ActionResult.Offline -> RestoreOutcome.Offline
            status.result != ActionResult.Success -> RestoreOutcome.Failed("server status")
            else -> RestoreOutcome.Restored(status.hasPro)
        }
    }
    override suspend fun syncPurchases() = Unit
}

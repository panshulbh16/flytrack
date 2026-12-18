package app.flytrack.feature.billing

import app.flytrack.core.result.ActionResult
import java.security.MessageDigest

/** Server response for a status request or a receipt. Status alone never authorizes settlement. */
data class PlayReceiptResult(
    val result: ActionResult,
    val ready: Boolean = false,
    val verified: Boolean = false,
    val hasPro: Boolean = false,
)

interface PlayReceipts {
    suspend fun status(): PlayReceiptResult
    suspend fun verify(productId: String, purchaseToken: String): PlayReceiptResult
}

internal fun playAccountId(userId: String): String =
    MessageDigest.getInstance("SHA-256").digest(userId.toByteArray(Charsets.UTF_8))
        .joinToString("") { "%02x".format(it) }

internal enum class Settlement { CONSUME, ACKNOWLEDGE, ALREADY_ACKNOWLEDGED }

/** A late callback, an older server response or a different account must never settle a payment. */
internal fun settlement(
    productId: String,
    purchaser: String?,
    currentUser: String?,
    acknowledged: Boolean,
    receipt: PlayReceiptResult,
): Settlement? {
    if (currentUser == null || purchaser != playAccountId(currentUser)) return null
    if (receipt.result != ActionResult.Success || !receipt.verified) return null
    return when (productId) {
        BillingContract.PRODUCT_SINGLE_FLIGHT -> Settlement.CONSUME
        BillingContract.PRODUCT_MONTHLY, BillingContract.PRODUCT_ANNUAL -> when {
            !receipt.hasPro -> null
            acknowledged -> Settlement.ALREADY_ACKNOWLEDGED
            else -> Settlement.ACKNOWLEDGE
        }
        else -> null
    }
}

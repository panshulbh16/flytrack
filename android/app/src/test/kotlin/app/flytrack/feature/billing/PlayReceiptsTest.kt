package app.flytrack.feature.billing

import app.flytrack.core.result.ActionResult
import app.flytrack.data.remote.BackendEntitlementSync
import app.flytrack.data.remote.FlyTrackJson
import app.flytrack.testing.FakeBackendApi
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlayReceiptsTest {
    private val owner = "aa849f96-2f41-4533-8b11-e245a829021b"
    private val account = "f9f401ba3710724d1ca5c9efd3cd597558aa840bd6755570e24ceb4b04882050"
    private val success = PlayReceiptResult(ActionResult.Success, ready = true, verified = true, hasPro = true)
    private val profile = """"plan":"pro","pro_until":null,"trial_flight_id":null,"via_family":null"""

    @Test fun sendOnlyTheGoogleReceiptAndRequireExplicitVerification() = runTest {
        val api = FakeBackendApi()
        val gateway = BackendEntitlementSync(api, FlyTrackJson)
        api.functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = { body ->
            val expected = """{"platform":"google","productId":"flightnudge_pro_monthly","purchaseToken":"receipt"}"""
            assertEquals(Json.parseToJsonElement(expected), Json.parseToJsonElement(body))
            """{$profile,"verified":true,"googleBillingReady":true}"""
        }
        assertEquals(success, gateway.verify(BillingContract.PRODUCT_MONTHLY, "receipt"))
    }

    @Test fun staleBackendAndStringFlagsCannotEnableCheckoutOrSettlement() = runTest {
        val api = FakeBackendApi()
        val gateway = BackendEntitlementSync(api, FlyTrackJson)
        for (reply in listOf("""{$profile}""", """{$profile,"verified":"true","googleBillingReady":"true"}""", "{}")) {
            api.functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = { reply }
            assertFalse(gateway.status().ready)
            assertFalse(gateway.verify(BillingContract.PRODUCT_MONTHLY, "receipt").verified)
        }
        api.functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = { """{$profile,"verified":true,"googleBillingReady":true}""" }
        val status = gateway.status()
        assertTrue(status.ready)
        assertFalse(status.verified)
    }

    @Test fun anotherAccountOrUnverifiedReceiptCannotAcknowledgeOrConsume() {
        assertEquals(account, playAccountId(owner))
        for (id in listOf(BillingContract.PRODUCT_MONTHLY, BillingContract.PRODUCT_SINGLE_FLIGHT)) {
            assertNull(settlement(id, account, "different", false, success))
            assertNull(settlement(id, account, null, false, success))
            assertNull(settlement(id, null, owner, false, success))
            assertNull(settlement(id, account, owner, false, success.copy(verified = false)))
            assertNull(settlement(id, account, owner, false, success.copy(result = ActionResult.Offline)))
        }
    }

    @Test fun onlyVerifiedSingleFlightIsConsumedAndCannotGrantSubscription() {
        val free = success.copy(hasPro = false)
        assertEquals(Settlement.CONSUME, settlement(BillingContract.PRODUCT_SINGLE_FLIGHT, account, owner, false, free))
        assertNull(settlement(BillingContract.PRODUCT_TRIP_PASS, account, owner, false, success))
        for (id in listOf(BillingContract.PRODUCT_MONTHLY, BillingContract.PRODUCT_ANNUAL)) {
            assertNull(settlement(id, account, owner, false, free))
            assertEquals(Settlement.ACKNOWLEDGE, settlement(id, account, owner, false, success))
            assertEquals(Settlement.ALREADY_ACKNOWLEDGED, settlement(id, account, owner, true, success))
        }
    }
}

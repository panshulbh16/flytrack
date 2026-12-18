package app.flytrack.feature.billing

import app.flytrack.core.result.ActionResult
import app.flytrack.data.remote.BackendEntitlementSync
import app.flytrack.data.remote.BackendException
import app.flytrack.data.remote.FlyTrackJson
import app.flytrack.testing.FakeAuthRepository
import app.flytrack.testing.FakeBackendApi
import app.flytrack.feature.social.FamilyGrant
import app.flytrack.feature.social.InMemorySocialStore
import app.flytrack.testing.TestData
import app.flytrack.testing.FakeClock
import app.flytrack.testing.FakeProfileRepository
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class EntitlementSyncContractTest {
    /** The use case can consume another provider without any transport or serializer dependency. */
    @Test fun replacementAndBackendAdaptersHonorTheSameSuccessContract() = runTest {
        val api = FakeBackendApi().apply {
            functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = { body ->
                assertEquals("{}", body)
                """{"plan":"free","pro_until":null,"trial_flight_id":null,"via_family":null}"""
            }
        }
        val adapters = listOf(
            EntitlementSyncing { EntitlementSyncResult(ActionResult.Success) },
            BackendEntitlementSync(api, FlyTrackJson),
        )
        for (adapter in adapters) {
            val profiles = FakeProfileRepository()
            val repo = ProRepository(FakeBillingGateway(), profiles, FakeAuthRepository(), adapter, FakeClock(), UnconfinedTestDispatcher())
            assertEquals(ActionResult.Success, repo.syncEntitlement())
            assertEquals(1, profiles.refreshCalls)
        }
    }

    @Test fun adapterNormalizesFamilyNameWithoutExposingTheWireModel() = runTest {
        val api = FakeBackendApi().apply {
            functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = {
                """{"plan":"pro","pro_until":null,"trial_flight_id":null,"via_family":{"owner_name":"  Asha  "}}"""
            }
        }
        assertEquals(
            EntitlementSyncResult(ActionResult.Success, SyncedFamilyEntitlement("Asha")),
            BackendEntitlementSync(api, FlyTrackJson).syncEntitlement(),
        )
    }

    @Test fun adapterNormalizesTransportAndMalformedResponseErrors() = runTest {
        val api = FakeBackendApi()
        val adapter = BackendEntitlementSync(api, FlyTrackJson)
        api.functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = { throw BackendException.Http(500, "boom", "boom") }
        assertTrue(adapter.syncEntitlement().result is ActionResult.Failed)
        api.functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = { "not json" }
        assertTrue(adapter.syncEntitlement().result is ActionResult.Failed)
    }


    @Test fun validFreePersonalAndFamilyResponsesMatchTheServerSchema() = runTest {
        val valid = listOf(
            """{"plan":"free","pro_until":null,"trial_flight_id":null,"via_family":null}""" to null,
            """{"plan":"pro","pro_until":"2027-12-11T10:00:00Z","trial_flight_id":null,"via_family":null}""" to null,
            """{"plan":"pro","pro_until":null,"trial_flight_id":"11111111-1111-4111-8111-111111111111","via_family":{"owner_name":null}}""" to SyncedFamilyEntitlement(null),
        )
        for ((body, family) in valid) {
            val api = FakeBackendApi().apply { functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = { body } }
            assertEquals(EntitlementSyncResult(ActionResult.Success, family), BackendEntitlementSync(api, FlyTrackJson).syncEntitlement())
        }
    }

    @Test fun malformedSuccessResponsesNeverClearOrReplaceAnExistingFamilyGrant() = runTest {
        val invalid = listOf(
            "{}",
            """{"plan":{"unexpected":1}}""",
            """{"plan":"free","pro_until":null,"trial_flight_id":null,"via_family":{"owner_name":"Invalid family"}}""",
            """{"plan":"other","pro_until":null,"trial_flight_id":null,"via_family":null}""",
            """{"plan":null,"pro_until":null,"trial_flight_id":null,"via_family":null}""",
            """{"plan":"pro","pro_until":123,"trial_flight_id":null,"via_family":null}""",
            """{"plan":"pro","pro_until":"not-a-date","trial_flight_id":null,"via_family":null}""",
            """{"plan":"free","pro_until":"2027-12-11T10:00:00Z","trial_flight_id":null,"via_family":null}""",
            """{"plan":"pro","pro_until":null,"trial_flight_id":{},"via_family":null}""",
            """{"plan":"pro","pro_until":null,"trial_flight_id":"not-a-uuid","via_family":null}""",
            """{"plan":"pro","pro_until":null,"trial_flight_id":null}""",
            """{"plan":"pro","pro_until":null,"trial_flight_id":null,"via_family":{"owner_name":5}}""",
            """{"plan":"pro","pro_until":null,"trial_flight_id":null,"via_family":{}}""",
            "[]",
        )
        for (body in invalid) {
            val social = InMemorySocialStore()
            val original = FamilyGrant(TestData.USER_ID, "Existing family")
            social.setFamilyGrant(TestData.USER_ID, original)
            val api = FakeBackendApi().apply { functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = { body } }
            val repo = ProRepository(FakeBillingGateway(), FakeProfileRepository(), FakeAuthRepository(), BackendEntitlementSync(api, FlyTrackJson), FakeClock(), UnconfinedTestDispatcher(testScheduler), social)
            assertTrue("must reject $body", repo.syncEntitlement() is ActionResult.Failed)
            assertEquals("must preserve cache for $body", original, social.families.value[TestData.USER_ID])
        }
    }

    @Test fun cancellationIsNeverConvertedToAProviderFailure() = runTest {
        val api = FakeBackendApi().apply {
            functionHandlers[BillingContract.FUNCTION_SYNC_ENTITLEMENT] = { throw CancellationException("cancelled") }
        }
        try {
            BackendEntitlementSync(api, FlyTrackJson).syncEntitlement()
            throw AssertionError("Cancellation must propagate")
        } catch (expected: CancellationException) {
            assertEquals("cancelled", expected.message)
        }
    }
}

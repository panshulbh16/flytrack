package app.flytrack.feature.airtime

import app.flytrack.core.result.AuthResult
import app.flytrack.data.remote.BackendException
import app.flytrack.data.remote.TravelApi
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.repo.SessionState
import app.flytrack.di.IoDispatcher
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException
import javax.inject.Inject

sealed interface AirTimeResult {
    data class Loaded(val airTime: AirTime) : AirTimeResult
    data object Offline : AirTimeResult
    data object NotConfigured : AirTimeResult

    /** [message] is technical English: log it, do not show it. */
    data class Failed(val message: String?) : AirTimeResult
}

sealed interface PastFlightsResult {
    data class Loaded(val page: PastFlightsPage) : PastFlightsResult
    data object Offline : PastFlightsResult
    data object NotConfigured : PastFlightsResult
    data class Failed(val message: String?) : PastFlightsResult
}

/** The two Air Time reads. The server decides the numbers, the year list and the 12-month cut. Never throws. */
interface AirTimeRepository {
    /** The signed-in user's id; a change means everything kept in memory belongs to someone else. */
    val userId: Flow<String?>

    /** `my_passport(p_year)` with the Air Time additions. [year] null = the overview chip. */
    suspend fun airTime(year: Int?, fallbackYear: Int): AirTimeResult

    /** One page of `my_past_flights`. */
    suspend fun pastFlights(request: PastFlightsRequest): PastFlightsResult
}

class SupabaseAirTimeRepository @Inject constructor(
    private val api: TravelApi,
    private val auth: AuthRepository,
    @IoDispatcher private val io: CoroutineDispatcher,
) : AirTimeRepository {

    override val userId: Flow<String?> = auth.session.map { (it as? SessionState.SignedIn)?.userId }.distinctUntilChanged()

    override suspend fun airTime(year: Int?, fallbackYear: Int): AirTimeResult = withContext(io) {
        signInProblem()?.let { return@withContext it.asAirTime() }
        try {
            AirTimeResult.Loaded(parseAirTime(api.myPassport(year), year ?: fallbackYear))
        } catch (e: BackendException) {
            e.toProblem().asAirTime()
        } catch (e: SerializationException) {
            AirTimeResult.Failed(e.message)
        }
    }

    override suspend fun pastFlights(request: PastFlightsRequest): PastFlightsResult = withContext(io) {
        signInProblem()?.let { return@withContext it.asPastFlights() }
        try {
            val json = api.myPastFlights(
                year = request.year,
                sort = request.sort.wire,
                query = request.query,
                limit = request.limit,
                offset = request.offset,
            )
            PastFlightsResult.Loaded(parsePastFlights(json))
        } catch (e: BackendException) {
            e.toProblem().asPastFlights()
        } catch (e: SerializationException) {
            PastFlightsResult.Failed(e.message)
        }
    }

    private sealed interface Problem {
        data object Offline : Problem
        data object NotConfigured : Problem
        data class Failed(val message: String?) : Problem
    }

    private suspend fun signInProblem(): Problem? = when (val signedIn = auth.ensureSignedIn()) {
        AuthResult.Success, AuthResult.GoogleAccountInUse -> null
        AuthResult.NotConfigured -> Problem.NotConfigured
        AuthResult.Offline -> Problem.Offline
        is AuthResult.Failed -> Problem.Failed(signedIn.message)
    }

    private fun BackendException.toProblem(): Problem = when (this) {
        is BackendException.NotConfigured -> Problem.NotConfigured
        is BackendException.Network -> Problem.Offline
        is BackendException.Malformed -> Problem.Failed(message)
        is BackendException.Http -> Problem.Failed(message)
    }

    private fun Problem.asAirTime(): AirTimeResult = when (this) {
        Problem.Offline -> AirTimeResult.Offline
        Problem.NotConfigured -> AirTimeResult.NotConfigured
        is Problem.Failed -> AirTimeResult.Failed(message)
    }

    private fun Problem.asPastFlights(): PastFlightsResult = when (this) {
        Problem.Offline -> PastFlightsResult.Offline
        Problem.NotConfigured -> PastFlightsResult.NotConfigured
        is Problem.Failed -> PastFlightsResult.Failed(message)
    }
}

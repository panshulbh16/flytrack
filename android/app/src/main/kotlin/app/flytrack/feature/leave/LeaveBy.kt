package app.flytrack.feature.leave

import app.flytrack.core.estimate.GeoPoint
import app.flytrack.core.estimate.GreatCircle
import app.flytrack.core.model.Airport
import app.flytrack.core.model.Flight
import app.flytrack.core.model.FlightStatus
import app.flytrack.core.model.hasDeparted
import app.flytrack.core.time.zoneOf
import app.flytrack.feature.airporthealth.AirportHealth
import app.flytrack.feature.airporthealth.HealthHeadline
import app.flytrack.feature.airporthealth.HealthLevel
import app.flytrack.feature.airporthealth.typedHeadline
import app.flytrack.feature.checkin.isInternationalForCheckin
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.time.ZonedDateTime
import kotlin.math.ceil
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Instant

/** The numbers of "When to leave" (P2 wave 2, section 5). Identical in the iOS app. */
object LeaveRules {
    /** Planning allowance for all flights. The airline may advise arriving earlier. */
    const val AIRPORT_MIN = 100

    /** Fallback when no distance-based drive estimate is available. */
    const val DEFAULT_TRAVEL_MIN = 60
    const val MIN_TRAVEL_MIN = 0
    const val MAX_TRAVEL_MIN = 600

    /** The local notification fires this long before [leaveBy]. */
    const val REMINDER_BEFORE_MIN = 0

    /** Peak hours, departure airport local time, half-open: [05:00, 09:00) and [17:00, 21:00). */
    val PEAK_HOURS: List<IntRange> = listOf(5 until 9, 17 until 21)
}

/** All flights use the same allowance, including peak hours and disrupted conditions. */
@Suppress("UNUSED_PARAMETER")
fun leaveBufferMinutes(international: Boolean, fogAtDep: Boolean, peak: Boolean): Int = LeaveRules.AIRPORT_MIN

/**
 * On-device approximation only, without a routing or traffic service. Allow 30% for indirect roads
 * and assume 30 km/h. Round up to five minutes. Don't extrapolate beyond a local drive.
 */
fun estimatedDriveMinutes(origin: GeoPoint, airport: Airport?): Int? {
    if (airport == null) return null
    val destination = GeoPoint(airport.lat, airport.lon)
    if (!origin.isValidCoordinate() || !destination.isValidCoordinate()) return null
    val minutes = GreatCircle.distanceKm(origin, destination) * 1.3 / 30.0 * 60.0
    if (!minutes.isFinite() || minutes > LeaveRules.MAX_TRAVEL_MIN) return null
    return (ceil(minutes / 5.0).toInt() * 5).coerceAtLeast(5)
}

private fun GeoPoint.isValidCoordinate() =
    lat in -90.0..90.0 && lon in -180.0..180.0 && (lat != 0.0 || lon != 0.0)

/** `leaveBy = depTime − buffer − travelMinutes` (contract section 5). A negative travel time counts as 0. */
fun leaveBy(depTime: Instant, international: Boolean, travelMinutes: Int, fogAtDep: Boolean, peak: Boolean): Instant =
    depTime - (leaveBufferMinutes(international, fogAtDep, peak) + travelMinutes.coerceAtLeast(0)).minutes

/** Departure in [LeaveRules.PEAK_HOURS] at the departure airport ([depTz]; unknown = India). */
fun isPeakHour(depTime: Instant, depTz: String?): Boolean {
    val hour = ZonedDateTime.ofInstant(java.time.Instant.ofEpochSecond(depTime.epochSeconds), zoneOf(depTz)).hour
    return LeaveRules.PEAK_HOURS.any { hour in it }
}

/** Airport Health slows the way to the gate: fog (detail or headline), or level `disrupted` or `severe`. */
fun AirportHealth.slowsDeparture(): Boolean =
    level >= HealthLevel.DISRUPTED || detail?.weather?.fog == true || typedHeadline() is HealthHeadline.Fog

/** Travel minutes as stored: within [LeaveRules.MIN_TRAVEL_MIN]..[LeaveRules.MAX_TRAVEL_MIN]. */
fun clampTravelMinutes(minutes: Int): Int = minutes.coerceIn(LeaveRules.MIN_TRAVEL_MIN, LeaveRules.MAX_TRAVEL_MIN)

/** What the card shows for one flight. */
data class LeavePlan(
    val leaveBy: Instant,
    /** The departure the plan counts from: estimated, else scheduled. */
    val departure: Instant,
    val depTz: String?,
    val travelMinutes: Int,
    val bufferMinutes: Int,
    val international: Boolean,
    val fog: Boolean,
    val peak: Boolean,
) {
    /** When the "time to leave" notification fires. */
    val reminderAt: Instant get() = leaveBy - LeaveRules.REMINDER_BEFORE_MIN.minutes
}

/**
 * The plan for [flight], or null when there is nothing to plan: no departure time, the flight has left,
 * was cancelled or diverted, or its departure is already past.
 */
fun leavePlan(flight: Flight, travelMinutes: Int, fogAtDep: Boolean, now: Instant): LeavePlan? {
    if (flight.status == FlightStatus.CANCELLED || flight.status == FlightStatus.DIVERTED || flight.hasDeparted) return null
    val departure = flight.estDep ?: flight.schedDep ?: return null
    if (departure <= now) return null
    val international = flight.isInternationalForCheckin
    val peak = isPeakHour(departure, flight.depAirport?.tz)
    val travel = clampTravelMinutes(travelMinutes)
    return LeavePlan(
        leaveBy = leaveBy(departure, international, travel, fogAtDep, peak),
        departure = departure,
        depTz = flight.depAirport?.tz,
        travelMinutes = travel,
        bufferMinutes = leaveBufferMinutes(international, fogAtDep, peak),
        international = international,
        fog = fogAtDep,
        peak = peak,
    )
}

/**
 * Google Maps directions to the departure airport (the terminal when known). A universal link: it opens
 * the Maps app when installed, the browser otherwise. Without an airport name the coordinates are used.
 */
fun directionsUrl(airport: Airport?, iata: String, terminal: String?): String {
    val destination = when {
        airport != null && airport.name.isNotBlank() -> buildString {
            append(airport.name)
            terminal?.trim()?.takeIf { it.isNotEmpty() }?.let { append(" Terminal ").append(it) }
            airport.city?.takeIf { it.isNotBlank() }?.let { append(", ").append(it) }
        }
        airport != null -> "${airport.lat},${airport.lon}"
        else -> "$iata airport"
    }
    return "https://www.google.com/maps/dir/?api=1&travelmode=driving&destination=" + URLEncoder.encode(destination, StandardCharsets.UTF_8)
}

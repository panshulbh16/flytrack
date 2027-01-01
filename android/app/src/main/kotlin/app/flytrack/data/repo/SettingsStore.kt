package app.flytrack.data.repo

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import java.io.IOException
import javax.inject.Inject

/** Small on-device preferences (DataStore). Nothing here is synced to the backend. */
interface SettingsStore {
    /**
     * The user allowed sending extracted ticket TEXT to the `parse-ticket` Edge Function when the
     * on-device parser fails. Off by default; never send anything without it.
     */
    val cloudTicketParsingConsent: Flow<Boolean>
    suspend fun setCloudTicketParsingConsent(granted: Boolean)

    /** The POST_NOTIFICATIONS rationale/request was already shown once, so it is not shown at every start. */
    val notificationPermissionAsked: Flow<Boolean>
    suspend fun setNotificationPermissionAsked(asked: Boolean)

    /** Atomic one-use reservation. Unavailable storage is never consent. */
    suspend fun reserveFirstOffer(): Boolean = false
    suspend fun consumeFirstOffer(): Boolean = false

    /** The FCM token and user id last accepted by `register_device`; null before the first registration. */
    val lastDeviceRegistration: Flow<DeviceRegistration?>
    suspend fun setLastDeviceRegistration(registration: DeviceRegistration?)

    /** Light, dark, or follow the phone (the default). */
    val appearance: Flow<Appearance>
    suspend fun setAppearance(appearance: Appearance)

    /** The Gmail address the user connected for ticket import; null when Gmail is not connected. */
    val gmailAccountEmail: Flow<String?>
    suspend fun setGmailAccountEmail(email: String?)

    /** Check Gmail for new bookings in the background. On by default once Gmail is connected. */
    val gmailAutoCheck: Flow<Boolean>
    suspend fun setGmailAutoCheck(enabled: Boolean)

    /** Start time (epoch seconds) of the last scan that completed; null until one has. */
    val gmailLastCheckEpochSeconds: Flow<Long?>
    suspend fun setGmailLastCheckEpochSeconds(value: Long?)

    /** Gmail access was lost (revoked, scope missing); background checks stop until reconnected. */
    val gmailNeedsReconnect: Flow<Boolean>
    suspend fun setGmailNeedsReconnect(value: Boolean)

    /** When the app-open check last ran (epoch seconds), for its once-an-hour throttle. */
    val gmailLastAppOpenCheckEpochSeconds: Flow<Long?>
    suspend fun setGmailLastAppOpenCheckEpochSeconds(value: Long?)

    /**
     * The first-run tour was closed (or skipped silently because the user already had flights).
     * Local only: never synced, and not cleared on sign-out.
     */
    val firstRunTourSeen: Flow<Boolean>
    suspend fun setFirstRunTourSeen(seen: Boolean)

    /**
     * Air Time flight log row density (launch core D1): the stored wire value, `comfortable` or `compact`;
     * null until the user chose one. Read it through `effectiveDensity`, which also handles unknown values.
     */
    val flightLogDensity: Flow<String?>
    suspend fun setFlightLogDensity(value: String?)

    /**
     * When the guest last tapped "Not now" on the "Save your account" card (epoch millis); null until then.
     * The card comes back 14 days later (accounts spec A.4.5).
     */
    val saveCardDismissedAtMillis: Flow<Long?>
    suspend fun setSaveCardDismissedAtMillis(value: Long?)

    /**
     * Account deletion (launch core B.5): removes every preference that belongs to the user, including the ones
     * other stores keep in the same file (alert defaults, travel times, family and crew flags, flight log
     * density). Only what belongs to the phone stays: appearance, the first-run tour, the notification
     * permission question and the push registration of the session that is signed in now.
     */
    suspend fun clearUserPreferences()
}

data class DeviceRegistration(val fcmToken: String, val userId: String)

enum class Appearance { SYSTEM, LIGHT, DARK }

class DataStoreSettingsStore @Inject constructor(
    private val dataStore: DataStore<Preferences>,
) : SettingsStore {

    // A corrupt or unreadable file must not crash the app: fall back to defaults.
    private val preferences: Flow<Preferences> = dataStore.data.catch { e ->
        if (e is IOException) emit(emptyPreferences()) else throw e
    }

    override val cloudTicketParsingConsent: Flow<Boolean> =
        preferences.map { it[CLOUD_TICKET_CONSENT] ?: false }.distinctUntilChanged()

    override suspend fun setCloudTicketParsingConsent(granted: Boolean) {
        dataStore.edit { it[CLOUD_TICKET_CONSENT] = granted }
    }

    override val notificationPermissionAsked: Flow<Boolean> =
        preferences.map { it[NOTIFICATION_PERMISSION_ASKED] ?: false }.distinctUntilChanged()

    override suspend fun setNotificationPermissionAsked(asked: Boolean) {
        dataStore.edit { it[NOTIFICATION_PERMISSION_ASKED] = asked }
    }

    override suspend fun reserveFirstOffer(): Boolean {
        var reserved = false
        dataStore.edit {
            if (it[FIRST_RUN_TOUR_SEEN] == true && it[NOTIFICATION_PERMISSION_ASKED] != true &&
                it[FIRST_OFFER_SEEN] != true) {
                it[FIRST_OFFER_SEEN] = true
                reserved = true
            }
        }
        return reserved
    }

    override suspend fun consumeFirstOffer(): Boolean {
        var consumed = false
        dataStore.edit {
            if (it[FIRST_OFFER_SEEN] == true && it[NOTIFICATION_PERMISSION_ASKED] != true) {
                it[NOTIFICATION_PERMISSION_ASKED] = true
                consumed = true
            }
        }
        return consumed
    }

    override val lastDeviceRegistration: Flow<DeviceRegistration?> = preferences.map { prefs ->
        val token = prefs[FCM_TOKEN]
        val userId = prefs[FCM_USER_ID]
        if (token != null && userId != null) DeviceRegistration(token, userId) else null
    }.distinctUntilChanged()

    override suspend fun setLastDeviceRegistration(registration: DeviceRegistration?) {
        dataStore.edit { prefs ->
            if (registration == null) {
                prefs.remove(FCM_TOKEN)
                prefs.remove(FCM_USER_ID)
            } else {
                prefs[FCM_TOKEN] = registration.fcmToken
                prefs[FCM_USER_ID] = registration.userId
            }
        }
    }

    // An unknown stored name (from a future version) falls back to following the phone.
    override val appearance: Flow<Appearance> = preferences.map { prefs ->
        Appearance.entries.firstOrNull { it.name == prefs[APPEARANCE] } ?: Appearance.SYSTEM
    }.distinctUntilChanged()

    override suspend fun setAppearance(appearance: Appearance) {
        dataStore.edit { it[APPEARANCE] = appearance.name }
    }

    override val gmailAccountEmail: Flow<String?> =
        preferences.map { it[GMAIL_ACCOUNT_EMAIL] }.distinctUntilChanged()

    override suspend fun setGmailAccountEmail(email: String?) = put(GMAIL_ACCOUNT_EMAIL, email)

    override val gmailAutoCheck: Flow<Boolean> =
        preferences.map { it[GMAIL_AUTO_CHECK] ?: true }.distinctUntilChanged()

    override suspend fun setGmailAutoCheck(enabled: Boolean) = put(GMAIL_AUTO_CHECK, enabled)

    override val gmailLastCheckEpochSeconds: Flow<Long?> =
        preferences.map { it[GMAIL_LAST_CHECK] }.distinctUntilChanged()

    override suspend fun setGmailLastCheckEpochSeconds(value: Long?) = put(GMAIL_LAST_CHECK, value)

    override val gmailNeedsReconnect: Flow<Boolean> =
        preferences.map { it[GMAIL_NEEDS_RECONNECT] ?: false }.distinctUntilChanged()

    override suspend fun setGmailNeedsReconnect(value: Boolean) = put(GMAIL_NEEDS_RECONNECT, value)

    override val gmailLastAppOpenCheckEpochSeconds: Flow<Long?> =
        preferences.map { it[GMAIL_LAST_APP_OPEN_CHECK] }.distinctUntilChanged()

    override suspend fun setGmailLastAppOpenCheckEpochSeconds(value: Long?) = put(GMAIL_LAST_APP_OPEN_CHECK, value)

    override val firstRunTourSeen: Flow<Boolean> =
        preferences.map { it[FIRST_RUN_TOUR_SEEN] ?: false }.distinctUntilChanged()

    override suspend fun setFirstRunTourSeen(seen: Boolean) = put(FIRST_RUN_TOUR_SEEN, seen)

    override val flightLogDensity: Flow<String?> =
        preferences.map { it[FLIGHT_LOG_DENSITY] }.distinctUntilChanged()

    override suspend fun setFlightLogDensity(value: String?) = put(FLIGHT_LOG_DENSITY, value)

    override val saveCardDismissedAtMillis: Flow<Long?> =
        preferences.map { it[SAVE_CARD_DISMISSED_AT] }.distinctUntilChanged()

    override suspend fun setSaveCardDismissedAtMillis(value: Long?) = put(SAVE_CARD_DISMISSED_AT, value)

    override suspend fun clearUserPreferences() {
        dataStore.edit { prefs ->
            val keep = DEVICE_KEYS.map { it.name }.toSet()
            prefs.asMap().keys.filterNot { it.name in keep }.forEach { prefs.remove(it) }
        }
    }

    /** Writes [value], or removes the key when it is null. */
    private suspend fun <T : Any> put(key: Preferences.Key<T>, value: T?) {
        dataStore.edit { prefs ->
            if (value == null) {
                prefs.remove(key)
            } else {
                prefs[key] = value
            }
        }
    }

    private companion object {
        val APPEARANCE = stringPreferencesKey("appearance")
        val GMAIL_ACCOUNT_EMAIL = stringPreferencesKey("gmail_account_email")
        val GMAIL_AUTO_CHECK = booleanPreferencesKey("gmail_auto_check")
        val GMAIL_LAST_CHECK = longPreferencesKey("gmail_last_check_epoch_seconds")
        val GMAIL_NEEDS_RECONNECT = booleanPreferencesKey("gmail_needs_reconnect")
        val GMAIL_LAST_APP_OPEN_CHECK = longPreferencesKey("gmail_last_app_open_check_epoch_seconds")
        val CLOUD_TICKET_CONSENT = booleanPreferencesKey("cloud_ticket_parsing_consent")
        val FIRST_OFFER_SEEN = booleanPreferencesKey("first_alert_offer_seen")
        val NOTIFICATION_PERMISSION_ASKED = booleanPreferencesKey("notification_permission_asked")
        val FCM_TOKEN = stringPreferencesKey("last_registered_fcm_token")
        val FCM_USER_ID = stringPreferencesKey("last_registered_fcm_user_id")
        val FIRST_RUN_TOUR_SEEN = booleanPreferencesKey("first_run_tour_seen")
        val FLIGHT_LOG_DENSITY = stringPreferencesKey("flight_log_density")
        val SAVE_CARD_DISMISSED_AT = longPreferencesKey("save_card_dismissed_at")

        /**
         * What survives [clearUserPreferences]: facts about this phone, not about the account. The push
         * registration is dropped by the sign-out wipe (LocalUserData) that account deletion runs right after
         * this; keeping it here means a guest session that registered first is never made to forget its own.
         */
        val DEVICE_KEYS: List<Preferences.Key<*>> =
            listOf(APPEARANCE, FIRST_RUN_TOUR_SEEN, FIRST_OFFER_SEEN, NOTIFICATION_PERMISSION_ASKED, FCM_TOKEN, FCM_USER_ID)
    }
}

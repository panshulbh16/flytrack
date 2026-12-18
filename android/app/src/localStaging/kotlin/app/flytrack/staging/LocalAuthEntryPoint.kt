package app.flytrack.staging

import app.flytrack.data.remote.SupabaseClientProvider
import app.flytrack.data.repo.AuthRepository
import app.flytrack.data.local.FlyTrackDatabase
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.components.SingletonComponent

/** Only in the isolated local APK: instrumentation invokes the application's real singleton objects. */
@EntryPoint
@InstallIn(SingletonComponent::class)
interface LocalAuthEntryPoint {
    fun exchangeProfile(): LocalExchangeProfile
    fun authRepository(): AuthRepository
    fun clientProvider(): SupabaseClientProvider
    fun flights(): app.flytrack.data.repo.FlightRepository
    fun calendarImport(): app.flytrack.feature.calendarimport.CalendarImportStore
    fun settings(): app.flytrack.data.repo.SettingsStore
    fun preferences(): androidx.datastore.core.DataStore<androidx.datastore.preferences.core.Preferences>
    fun pendingMerges(): app.flytrack.feature.account.PendingMergeStore
    fun dismissals(): app.flytrack.feature.live.LiveDismissals
    fun live(): app.flytrack.feature.live.LiveUpdates
    fun widgetUpdater(): app.flytrack.feature.widget.NextFlightWidgetUpdater
    fun database(): FlyTrackDatabase
}

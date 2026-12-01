package app.flytrack.feature.calendarimport

import android.content.Context
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.preferencesDataStoreFile
import app.flytrack.data.repo.SupabaseTrackingQuotaRepository
import app.flytrack.data.repo.TrackingQuotaRepository
import app.flytrack.di.IoDispatcher
import dagger.Binds
import dagger.Module
import dagger.Provides
import dagger.hilt.InstallIn
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import javax.inject.Singleton

/** Bindings of the calendar import ("Find my flights"): device calendar, logbook, auto-pickup store. */
@Module
@InstallIn(SingletonComponent::class)
abstract class CalendarImportModule {

    @Binds
    abstract fun bindDeviceCalendar(impl: AndroidDeviceCalendar): DeviceCalendar

    @Binds
    abstract fun bindLogbookApi(impl: SupabaseLogbookApi): LogbookApi

    @Binds
    abstract fun bindLogbookRepository(impl: SupabaseLogbookRepository): LogbookRepository

    @Binds
    abstract fun bindTrackingQuotaRepository(impl: SupabaseTrackingQuotaRepository): TrackingQuotaRepository

    companion object {
        /** Its own DataStore file, `calendar_import`: wiped on sign-out without touching the shared settings. */
        @Provides
        @Singleton
        fun provideCalendarImportStore(
            @ApplicationContext context: Context,
            @IoDispatcher io: CoroutineDispatcher,
        ): CalendarImportStore = DataStoreCalendarImportStore(
            PreferenceDataStoreFactory.create(
                scope = CoroutineScope(io + SupervisorJob()),
                produceFile = { context.preferencesDataStoreFile("calendar_import") },
            ),
        )
    }
}

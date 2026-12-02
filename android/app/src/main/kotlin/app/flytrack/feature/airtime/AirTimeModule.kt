package app.flytrack.feature.airtime

import dagger.Binds
import dagger.Module
import dagger.hilt.InstallIn
import dagger.hilt.components.SingletonComponent

/** Bindings of the Air Time feature. It reads through the same backend door as the old stats screen (`TravelApi`). */
@Module
@InstallIn(SingletonComponent::class)
abstract class AirTimeModule {
    @Binds
    abstract fun bindAirTimeRepository(impl: SupabaseAirTimeRepository): AirTimeRepository
}

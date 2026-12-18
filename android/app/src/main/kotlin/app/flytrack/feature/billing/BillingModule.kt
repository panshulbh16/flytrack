package app.flytrack.feature.billing

import app.flytrack.data.remote.BackendEntitlementSync
import app.flytrack.BuildConfig
import dagger.Module
import dagger.Provides
import dagger.hilt.InstallIn
import dagger.hilt.components.SingletonComponent
import javax.inject.Provider
import javax.inject.Singleton

@Module
@InstallIn(SingletonComponent::class)
object BillingModule {
    @Provides
    @Singleton
    fun provideEntitlementSync(adapter: BackendEntitlementSync): EntitlementSyncing = adapter

    @Provides
    fun providePlayReceipts(adapter: BackendEntitlementSync): PlayReceipts = adapter

    @Provides
    @Singleton
    fun provideBillingGateway(
        play: Provider<PlayBilling>,
        noop: NoopBilling,
    ): BillingGateway = if (BuildConfig.PLAY_BILLING_ENABLED) play.get() else noop
}

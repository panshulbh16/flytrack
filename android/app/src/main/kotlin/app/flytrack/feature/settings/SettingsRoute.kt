package app.flytrack.feature.settings

import android.Manifest
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import app.flytrack.feature.account.SaveAccountHost
import app.flytrack.feature.account.SaveAccountViewModel
import app.flytrack.feature.account.showsPendingMergeRow
import app.flytrack.feature.account.rememberContinueWithGoogle
import app.flytrack.feature.account.signOutAllowed
import app.flytrack.feature.billing.ui.LocalCrewMode
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.feature.calendarimport.CalendarImportStore
import app.flytrack.feature.friends.ForwardingSettingsRow
import app.flytrack.feature.friends.FriendsSettingsRow
import app.flytrack.feature.social.SocialSettingsPart
import java.time.format.DateTimeFormatter
import java.util.Locale
import androidx.compose.foundation.clickable
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.TextButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.BuildConfig
import app.flytrack.R
import app.flytrack.ui.components.DestructiveConfirmDialog
import app.flytrack.core.push.PushContract
import app.flytrack.data.repo.Appearance
import app.flytrack.feature.billing.ui.ProSettingsSection
import app.flytrack.feature.calendar.CalendarSettingsSection
import app.flytrack.feature.calendarimport.CalendarImportSettingsSection
import app.flytrack.feature.gift.GiftSettingsRows
import app.flytrack.feature.radar.PlanesNearMeRow
import app.flytrack.feature.tripit.TripItSettingsSection
import app.flytrack.feature.social.SocialSettingsSection
import app.flytrack.feature.flights.presentation.AlertGroup
import app.flytrack.feature.flights.presentation.AlertToggleUiModel
import app.flytrack.push.ChannelHealth
import app.flytrack.push.PushAvailability
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.nav.LocalAppNavigator
import app.flytrack.ui.theme.FlyTrackTheme
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent

/**
 * Entry point of Settings. [page] null = the short top level (profile, six subcategories, version); otherwise one
 * subcategory screen (docs/UI_LIVELY_SPEC.md 7.3). Every option of the old single list lives in exactly one page.
 */
@Composable
fun SettingsRoute(onBack: () -> Unit, page: SettingsPageKind? = null, viewModel: SettingsViewModel = hiltViewModel()) {
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    val appearance by viewModel.appearance.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val entryPoint = remember(context) { EntryPointAccessors.fromApplication(context.applicationContext, SettingsEntryPoint::class.java) }
    // Save your account (accounts spec A.8): the same shared machine as the card on My flights.
    val save: SaveAccountViewModel = hiltViewModel()
    val saveState by save.state.collectAsStateWithLifecycle()
    val pendingMerge by save.pendingMerge.collectAsStateWithLifecycle()
    val continueWithGoogle = rememberContinueWithGoogle(save)
    val snackbars = remember { SnackbarHostState() }
    SaveAccountHost(save, sheetRequested = false, onSheetClosed = {}, snackbars = snackbars)
    val navigator = LocalAppNavigator.current
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { viewModel.refreshHealth() }

    // Top-level summaries: only what the phone already holds (no network calls from here).
    val quiet by entryPoint.alertPrefs().prefs.collectAsStateWithLifecycle()
    val pickup by entryPoint.calendarImportStore().state.collectAsStateWithLifecycle(initialValue = null)
    val calendarGranted = remember(context) {
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED
    }
    val summary = SettingsTopSummary(
        isPro = LocalProState.current.isPro,
        quietFrom = quiet?.takeIf { it.quietHoursEnabled }?.quietStart?.let { QUIET_FORMAT.format(it) },
        quietUntil = quiet?.takeIf { it.quietHoursEnabled }?.quietEnd?.let { QUIET_FORMAT.format(it) },
        calendarAutoCheck = calendarGranted && pickup?.autoPickup == true,
        crewMode = LocalCrewMode.current,
    )

    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    val window = androidx.compose.ui.platform.LocalWindowInfo.current
    val launches = remember { SettingsLaunch() }
    var failed by remember { mutableStateOf(false) }
    LifecycleEventEffect(Lifecycle.Event.ON_PAUSE) { launches.pause() }
    fun launch(action: () -> Unit) {
        failed = !launches.open(lifecycle.currentState == Lifecycle.State.RESUMED && window.isWindowFocused, action)
    }
    SettingsScreen(
        settingsFailed = failed,
        retryHealth = viewModel::refreshHealth,
        state = state,
        onBack = onBack,
        onContinueWithGoogle = continueWithGoogle,
        saveBusy = saveState.isBusy,
        // Re-checked on every recomposition; a ticket expires after 7 days, so minute precision is plenty.
        pendingMergeVisible = showsPendingMergeRow(state.account, pendingMerge, System.currentTimeMillis()),
        onResumeMerge = save::resumePendingMerge,
        snackbars = snackbars,
        onSignOut = viewModel::signOut,
        onDeleteAccount = navigator::openDeleteAccount,
        onAlertGroup = viewModel::setAlertGroup,
        onCloudConsent = viewModel::setCloudConsent,
        onOpenNotifications = { launch(viewModel::openNotificationSettings) },
        onOpenCriticalChannel = { launch { viewModel.openChannelSettings(PushContract.CHANNEL_CRITICAL) } },
        onOpenUpdatesChannel = { launch { viewModel.openChannelSettings(PushContract.CHANNEL_UPDATES) } },
        onOpenBattery = { launch(viewModel::openBatterySettings) },
        onMessageShown = viewModel::messageShown,
        appearance = appearance,
        onAppearance = viewModel::setAppearance,
        onGmailAutoCheck = viewModel::setGmailAutoCheck,
        onReconnectGmail = navigator::openGmailImport,
        onDisconnectGmail = viewModel::disconnectGmail,
        page = page,
        onOpenPage = { navigator.openSettingsPage(it.route) },
        summary = summary,
        proSection = { ProSettingsSection() },
        giftSection = { GiftSettingsRows() },
        alertExtrasSection = { AlertPrefsSection() },
        importsSection = {
            // Calendar import v2: auto-pickup, last check, "Scan again"; then the calendar feed.
            SettingsGroup(null) { CalendarImportSettingsSection() }
            SettingsGroup(null) { CalendarSettingsSection() }
            // P2 wave 2: Import by email (Pro).
            SettingsGroup(null) { ForwardingSettingsRow() }
            // P4: TripIt sync.
            SettingsGroup(null) { TripItSettingsSection() }
        },
        privacySection = {
            SettingsGroup(null) {
                FriendsSettingsRow()
                // P3: Family sharing and Passport sharing.
                SocialSettingsSection(part = SocialSettingsPart.SHARING)
            }
        },
        travelSection = {
            SettingsGroup(null) { SocialSettingsSection(part = SocialSettingsPart.CREW) }
            SettingsGroup(null) { PlanesNearMeRow() }
        },
    )
}

private val QUIET_FORMAT: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm", Locale.ENGLISH)

@EntryPoint
@InstallIn(SingletonComponent::class)
interface SettingsEntryPoint {
    fun alertPrefs(): AlertPrefsRepository
    fun calendarImportStore(): CalendarImportStore
}

@Composable
fun SettingsScreen(
    settingsFailed: Boolean = false,
    retryHealth: () -> Unit = {},
    state: SettingsUiState,
    onBack: () -> Unit,
    onSignOut: () -> Unit,
    onAlertGroup: (AlertGroup, Boolean) -> Unit,
    /** Opens the Delete account screen (launch core B.5). */
    onDeleteAccount: () -> Unit = {},
    onCloudConsent: (Boolean) -> Unit,
    onOpenNotifications: () -> Unit,
    onOpenCriticalChannel: () -> Unit,
    onOpenUpdatesChannel: () -> Unit,
    onOpenBattery: () -> Unit,
    onMessageShown: () -> Unit,
    appearance: Appearance,
    onAppearance: (Appearance) -> Unit,
    onGmailAutoCheck: (Boolean) -> Unit,
    onReconnectGmail: () -> Unit,
    onDisconnectGmail: () -> Unit,
    /** null = the top level. */
    page: SettingsPageKind? = null,
    onOpenPage: (SettingsPageKind) -> Unit = {},
    summary: SettingsTopSummary = SettingsTopSummary(),
    /** FlightNudge Pro block (plan, Go Pro, restore); stateful, so previews leave it empty. */
    proSection: @Composable () -> Unit = {},
    /** Redeem a gift code, My gifts, Gift Pro (P4). */
    giftSection: @Composable () -> Unit = {},
    /** Quiet hours (P2); stateful, so previews leave it empty. */
    alertExtrasSection: @Composable () -> Unit = {},
    /** Calendar import, calendar feed, import by email, TripIt. */
    importsSection: @Composable () -> Unit = {},
    /** Friends, family and Air Time sharing. */
    privacySection: @Composable () -> Unit = {},
    /** Crew mode, planes near me. */
    travelSection: @Composable () -> Unit = {},
    /** "Continue with Google" for a guest (Save your account, accounts spec A.8). */
    onContinueWithGoogle: () -> Unit = {},
    /** The save or merge flow is running: its buttons are disabled. */
    saveBusy: Boolean = false,
    /** A guest merge ticket is waiting: "Bring over flights from this phone". */
    pendingMergeVisible: Boolean = false,
    onResumeMerge: () -> Unit = {},
    /** Shared with the save flow, so its messages show here too. */
    snackbars: SnackbarHostState = remember { SnackbarHostState() },
) {
    val message = state.message?.let { settingsMessage(it) }
    LaunchedEffect(state.message) {
        val text = message ?: return@LaunchedEffect
        snackbars.showSnackbar(text)
        onMessageShown()
    }

    Scaffold(
        topBar = {
            FlyTrackTopBar(
                title = stringResource(page?.titleRes() ?: R.string.settings_title),
                onBack = onBack,
                large = page == null,
            )
        },
        snackbarHost = { SnackbarHost(snackbars) },
    ) { padding ->
        Column(
            Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp),
        ) {
            Spacer(Modifier.height(8.dp))
            when (page) {
                null -> SettingsTopLevel(state, summary, appearance, onOpenPage)
                SettingsPageKind.ACCOUNT -> {
                    SettingsGroup(stringResource(R.string.settings_section_account)) {
                        AccountSection(
                            state = state,
                            onContinueWithGoogle = onContinueWithGoogle,
                            saveBusy = saveBusy,
                            pendingMergeVisible = pendingMergeVisible,
                            onResumeMerge = onResumeMerge,
                            onSignOut = onSignOut,
                            onDeleteAccount = onDeleteAccount,
                        )
                    }
                    SettingsGroup(null) { proSection() }
                    SettingsGroup(null) { giftSection() }
                }
                SettingsPageKind.ALERTS -> {
                    SettingsGroup(stringResource(R.string.settings_section_notifications)) {
                        NotificationSection(state, settingsFailed, retryHealth, onOpenNotifications, onOpenCriticalChannel, onOpenUpdatesChannel, onOpenBattery)
                    }
                    SettingsGroup(stringResource(R.string.settings_section_alerts)) {
                        Text(
                            text = stringResource(R.string.settings_alerts_message),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(top = 4.dp, bottom = 4.dp),
                        )
                        AlertSwitchesByJourney(state.alerts) { toggle -> AlertSwitch(toggle, onAlertGroup) }
                    }
                    SettingsGroup(null) { alertExtrasSection() }
                }
                SettingsPageKind.IMPORTS -> {
                    importsSection()
                    val gmail = state.gmail
                    // Hidden while the release switch is off, and until Gmail is connected.
                    if (BuildConfig.GMAIL_IMPORT_ENABLED && gmail != null) {
                        SettingsGroup(stringResource(R.string.settings_section_gmail)) {
                            GmailSection(gmail, onGmailAutoCheck, onReconnectGmail, onDisconnectGmail)
                        }
                    }
                    SettingsGroup(stringResource(R.string.settings_section_tickets)) {
                        LabeledSwitch(
                            title = stringResource(R.string.settings_cloud_title),
                            message = stringResource(R.string.settings_cloud_message),
                            checked = state.cloudConsent,
                            onChange = onCloudConsent,
                        )
                    }
                }
                SettingsPageKind.PRIVACY -> privacySection()
                SettingsPageKind.TRAVEL -> travelSection()
                SettingsPageKind.APPEARANCE -> {
                    SettingsGroup(stringResource(R.string.settings_section_appearance)) {
                        Spacer(Modifier.height(8.dp))
                        AppearancePicker(appearance, onAppearance)
                        Text(
                            text = stringResource(R.string.settings_appearance_message),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(top = 8.dp),
                        )
                        Spacer(Modifier.height(8.dp))
                    }
                }
            }
            Spacer(Modifier.height(24.dp))
        }
    }
}

@Composable
private fun AppearancePicker(selected: Appearance, onSelect: (Appearance) -> Unit) {
    val options = listOf(
        Appearance.SYSTEM to R.string.settings_appearance_system,
        Appearance.LIGHT to R.string.settings_appearance_light,
        Appearance.DARK to R.string.settings_appearance_dark,
    )
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        options.forEachIndexed { index, (value, label) ->
            SegmentedButton(
                selected = selected == value,
                onClick = { onSelect(value) },
                shape = SegmentedButtonDefaults.itemShape(index, options.size),
            ) { Text(stringResource(label)) }
        }
    }
}

@Composable
private fun AccountSection(
    state: SettingsUiState,
    onContinueWithGoogle: () -> Unit,
    saveBusy: Boolean,
    pendingMergeVisible: Boolean,
    onResumeMerge: () -> Unit,
    onSignOut: () -> Unit,
    onDeleteAccount: () -> Unit,
) {
    Text(
        text = accountText(state.account),
        style = MaterialTheme.typography.bodyLarge,
        color = MaterialTheme.colorScheme.onBackground,
        modifier = Modifier.padding(vertical = 8.dp),
    )
    val busy = state.linking || saveBusy
    if (state.account is AccountUi.Anonymous) {
        Text(
            text = stringResource(R.string.settings_account_guest_note),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(12.dp))
        PrimaryButton(
            text = stringResource(R.string.save_continue_google),
            onClick = onContinueWithGoogle,
            enabled = state.googleConfigured && !busy,
            loading = saveBusy,
            modifier = Modifier.fillMaxWidth(),
        )
        Text(stringResource(R.string.save_sheet_privacy), style = MaterialTheme.typography.bodySmall)
        if (!state.googleConfigured) {
            Text(
                text = stringResource(R.string.save_not_configured),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 8.dp),
            )
        }
    }
    if (pendingMergeVisible) {
        Spacer(Modifier.height(8.dp))
        SecondaryButton(
            text = stringResource(R.string.merge_pending_row),
            onClick = onResumeMerge,
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
    }
    if (state.account is AccountUi.Anonymous) {
        Text(
            text = stringResource(R.string.settings_guest_no_sign_out),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 12.dp),
        )
    }
    if (signOutAllowed(state.account)) {
        var confirmSignOut by rememberSaveable { mutableStateOf(false) }
        Spacer(Modifier.height(8.dp))
        SecondaryButton(
            text = stringResource(R.string.settings_action_sign_out),
            onClick = { confirmSignOut = true },
            enabled = !busy,
            modifier = Modifier.fillMaxWidth(),
        )
        if (confirmSignOut) {
            DestructiveConfirmDialog(
                title = stringResource(R.string.settings_sign_out_confirm_title),
                message = stringResource(R.string.settings_sign_out_confirm_linked),
                confirmLabel = stringResource(R.string.settings_action_sign_out),
                onConfirm = {
                    confirmSignOut = false
                    onSignOut()
                },
                onDismiss = { confirmSignOut = false },
            )
        }
    }
    // The last row of the section. Guests and signed-in accounts alike; never without a backend
    // (the account is then NotConfigured and this block is not drawn).
    if (showsDeleteAccount(state.account)) {
        accountIdOf(state.account)?.let { id ->
            Spacer(Modifier.height(8.dp))
            SelectionContainer {
                Column(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}) {
                    Text(
                        text = stringResource(R.string.settings_account_id),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onBackground,
                    )
                    Text(
                        text = id,
                        style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
        TextButton(
            onClick = onDeleteAccount,
            enabled = !busy,
            colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
            modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp),
        ) { Text(stringResource(R.string.settings_delete_account)) }
    }
}

@Composable
private fun AlertSwitch(toggle: AlertToggleUiModel, onAlertGroup: (AlertGroup, Boolean) -> Unit) {
    val title = alertTitle(toggle.group)
    val description = stringResource(R.string.settings_alert_switch, title)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .semantics { contentDescription = description },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            alertHint(toggle.group)?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (toggle.locked) {
                Text(
                    stringResource(R.string.settings_alert_inbound_locked),
                    style = MaterialTheme.typography.labelSmall,
                    color = FlyTrackTheme.accentText,
                )
            }
        }
        Switch(
            checked = toggle.enabled && !toggle.locked,
            onCheckedChange = { onAlertGroup(toggle.group, it) },
            enabled = !toggle.locked,
        )
    }
}

@Composable
private fun LabeledSwitch(title: String, message: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Text(
                message,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Switch(
            checked = checked,
            onCheckedChange = onChange,
            modifier = Modifier.semantics { contentDescription = title },
        )
    }
}

@Composable
private fun GmailSection(
    gmail: GmailSettingsUi,
    onAutoCheck: (Boolean) -> Unit,
    onReconnect: () -> Unit,
    onDisconnect: () -> Unit,
) {
    Text(
        text = stringResource(R.string.settings_gmail_connected, gmail.email),
        style = MaterialTheme.typography.bodyLarge,
        color = MaterialTheme.colorScheme.onBackground,
        modifier = Modifier.padding(vertical = 8.dp),
    )
    if (gmail.needsReconnect) {
        Text(
            text = stringResource(R.string.settings_gmail_needs_reconnect),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.error,
            modifier = Modifier.padding(bottom = 8.dp),
        )
        PrimaryButton(
            text = stringResource(R.string.settings_gmail_reconnect),
            onClick = onReconnect,
            modifier = Modifier.fillMaxWidth(),
        )
    }
    LabeledSwitch(
        title = stringResource(R.string.settings_gmail_auto_check),
        message = stringResource(R.string.settings_gmail_auto_check_message),
        checked = gmail.autoCheck,
        onChange = onAutoCheck,
    )
    Spacer(Modifier.height(8.dp))
    var confirmDisconnect by rememberSaveable { mutableStateOf(false) }
    SecondaryButton(
        text = stringResource(R.string.settings_gmail_disconnect),
        onClick = { confirmDisconnect = true },
        modifier = Modifier.fillMaxWidth(),
    )
    if (confirmDisconnect) {
        DestructiveConfirmDialog(
            title = stringResource(R.string.settings_gmail_disconnect_confirm_title),
            message = stringResource(R.string.settings_gmail_disconnect_confirm_message),
            confirmLabel = stringResource(R.string.settings_gmail_disconnect),
            onConfirm = {
                confirmDisconnect = false
                onDisconnect()
            },
            onDismiss = { confirmDisconnect = false },
        )
    }
}

@Composable
internal fun NotificationSection(
    state: SettingsUiState,
    failed: Boolean,
    retryHealth: () -> Unit,
    onOpenNotifications: () -> Unit,
    onOpenCriticalChannel: () -> Unit,
    onOpenUpdatesChannel: () -> Unit,
    onOpenBattery: () -> Unit,
) {
    // A developer note: release builds never show it (spec 5.6).
    if (state.push == PushAvailability.NotConfigured && BuildConfig.DEBUG) {
        Text(
            text = stringResource(R.string.settings_push_not_configured),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(vertical = 8.dp),
        )
    }
    val health = state.health
    Text(stringResource(R.string.manage_scope))
    if (failed) Text(stringResource(R.string.manage_manual), Modifier.semantics { liveRegion = LiveRegionMode.Polite })
    val status = when {
        health == null -> R.string.manage_unknown
        health.notificationsBlocked -> R.string.manage_off
        else -> R.string.manage_on
    }
    Text(stringResource(status), Modifier.semantics { liveRegion = LiveRegionMode.Polite })
    SecondaryButton(stringResource(R.string.manage_open), onOpenNotifications)
    if (health == null) {
        SecondaryButton(stringResource(R.string.manage_retry), retryHealth)
        return
    }
    if (!health.notificationsBlocked && android.os.Build.VERSION.SDK_INT >= 26) {
        @Composable fun channel(title: Int, value: ChannelHealth, hint: Int, open: () -> Unit) {
            if (value == ChannelHealth.MISSING) {
                Text(stringResource(title))
                Text(channelText(value))
            } else HealthRow(stringResource(title), channelText(value), stringResource(hint), open)
        }
        channel(R.string.settings_health_channel_critical, health.criticalChannel,
            R.string.settings_health_channel_critical_message, onOpenCriticalChannel)
        channel(R.string.settings_health_channel_updates, health.updatesChannel,
            R.string.settings_health_channel_updates_message, onOpenUpdatesChannel)
    }
    HealthRow(
        title = stringResource(R.string.settings_health_battery),
        value = stringResource(
            if (health.batteryUnrestricted) R.string.settings_health_battery_ok else R.string.settings_health_battery_restricted,
        ),
        message = stringResource(R.string.settings_health_battery_message),
        onClick = onOpenBattery,
    )
}

/** A status row: [title], its current [value], and a one-line [message] on what it means. */
@Composable
private fun HealthRow(title: String, value: String, message: String? = null, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .clickable(onClick = onClick, onClickLabel = stringResource(R.string.settings_health_open))
            .semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Text(value, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            message?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
internal fun accountText(account: AccountUi): String = when (account) {
    AccountUi.Loading -> stringResource(R.string.settings_account_loading)
    AccountUi.NotConfigured -> stringResource(R.string.settings_account_not_configured)
    AccountUi.SignedOut -> stringResource(R.string.settings_account_signed_out)
    is AccountUi.Anonymous -> stringResource(R.string.settings_account_guest)
    is AccountUi.SignedInOther -> stringResource(R.string.settings_account_linked_other)
    is AccountUi.Google -> account.email?.let { stringResource(R.string.settings_account_google_email, it) }
        ?: stringResource(R.string.settings_account_google)
}

@Composable
private fun alertTitle(group: AlertGroup): String = stringResource(
    when (group) {
        AlertGroup.DELAYS -> R.string.settings_alert_delays
        AlertGroup.GATE -> R.string.settings_alert_gate
        AlertGroup.BOARDING -> R.string.settings_alert_boarding
        AlertGroup.TAKEOFF_AND_LANDING -> R.string.settings_alert_movement
        AlertGroup.BAGGAGE -> R.string.settings_alert_baggage
        AlertGroup.DISRUPTION -> R.string.settings_alert_disruption
        AlertGroup.INBOUND_AIRCRAFT -> R.string.settings_alert_inbound
        AlertGroup.CHECK_IN -> R.string.settings_alert_checkin
        AlertGroup.WEATHER -> R.string.settings_alert_weather
        AlertGroup.AIRCRAFT_SWAP -> R.string.intel_alert_swap
        AlertGroup.CONNECTIONS -> R.string.intel_alert_connection
    },
)

@Composable
private fun channelText(health: ChannelHealth): String = stringResource(
    when (health) {
        ChannelHealth.OK -> R.string.settings_health_on
        ChannelHealth.BLOCKED -> R.string.settings_health_off
        ChannelHealth.MISSING -> R.string.settings_health_missing
    },
)

@Composable
private fun settingsMessage(message: SettingsMessage): String? = when (message) {
    SettingsMessage.Offline -> stringResource(R.string.settings_offline)
    SettingsMessage.Failed -> stringResource(R.string.settings_failed)
    SettingsMessage.SignedOut -> stringResource(R.string.settings_signed_out)
}


// A failed settings intent (including the app-details fallback) never implies consent.
internal class SettingsLaunch {
    private var pending = false
    fun pause() { pending = false }
    fun open(active: Boolean, action: () -> Unit): Boolean {
        if (!active || pending) return true
        pending = true
        return try {
            action()
            true
        } catch (_: RuntimeException) {
            pending = false
            false
        }
    }
}

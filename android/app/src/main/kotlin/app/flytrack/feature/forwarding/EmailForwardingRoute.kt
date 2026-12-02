package app.flytrack.feature.forwarding

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import app.flytrack.R
import app.flytrack.core.time.relativeTime
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.feature.forecast.ProFeatureTeaser
import app.flytrack.feature.friends.RemoteResult
import app.flytrack.feature.friends.copyText
import app.flytrack.ui.components.BackendNotConfiguredState
import app.flytrack.ui.components.ErrorState
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.OfflineState
import app.flytrack.ui.components.PrimaryButton
import app.flytrack.ui.components.SecondaryButton
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.components.relativeTimeText
import app.flytrack.ui.theme.FlyTrackTheme
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import javax.inject.Inject
import kotlin.time.Clock
import kotlin.time.Instant

/** The forwarding address screen. */
sealed interface ForwardingUiState {
    /** Free user: what the feature does and the teaser. */
    data object Locked : ForwardingUiState
    data object Loading : ForwardingUiState

    /**
     * @property confirmation Gmail is waiting for the user to confirm forwarding; null = no card
     * @property imports the newest forwarded emails, at most ten
     * @property detailsAvailable false on a server without `my_forwarding_status`: only the address parts are drawn
     * @property refreshing a refresh is running (the content stays on screen)
     * @property dismissing "I've confirmed" is being sent
     */
    data class Ready(
        val address: String,
        val confirmation: ForwardingConfirmation? = null,
        val imports: List<ForwardingImport> = emptyList(),
        val detailsAvailable: Boolean = true,
        val refreshing: Boolean = false,
        val dismissing: Boolean = false,
    ) : ForwardingUiState

    data object Offline : ForwardingUiState
    data object NotConfigured : ForwardingUiState
    data object Failed : ForwardingUiState
}

@HiltViewModel
class EmailForwardingViewModel @Inject constructor(
    private val repository: ForwardingRepository,
) : ViewModel() {

    private val _uiState = MutableStateFlow<ForwardingUiState>(ForwardingUiState.Loading)
    val uiState: StateFlow<ForwardingUiState> = _uiState.asStateFlow()

    /** The address is only asked for Pro users; a later upgrade on the paywall loads it then. */
    fun setPro(pro: Boolean) {
        if (!pro) {
            _uiState.value = ForwardingUiState.Locked
        } else if (_uiState.value !is ForwardingUiState.Ready) {
            load()
        }
    }

    fun retry() = load()

    /** The refresh button: one more `my_forwarding_status` call. A failure keeps what is on screen. */
    fun refresh() {
        val current = _uiState.value as? ForwardingUiState.Ready ?: return
        if (current.refreshing) return
        _uiState.value = current.copy(refreshing = true)
        viewModelScope.launch {
            val result = repository.status()
            _uiState.update { state ->
                val shown = state as? ForwardingUiState.Ready ?: return@update state
                if (result is RemoteResult.Ok) result.value.toReady() else shown.copy(refreshing = false)
            }
        }
    }

    /** "I've confirmed": tells the server and removes the card. The card stays when the call fails. */
    fun confirmDone() {
        val current = _uiState.value as? ForwardingUiState.Ready ?: return
        val confirmation = current.confirmation ?: return
        if (current.dismissing) return
        _uiState.value = current.copy(dismissing = true)
        viewModelScope.launch {
            val result = repository.dismissConfirmation(confirmation.id)
            _uiState.update { state ->
                val shown = state as? ForwardingUiState.Ready ?: return@update state
                when {
                    result !is RemoteResult.Ok -> shown.copy(dismissing = false)
                    // A newer confirmation may have arrived with a refresh in between: only this one goes.
                    shown.confirmation?.id == confirmation.id -> shown.copy(confirmation = null, dismissing = false)
                    else -> shown.copy(dismissing = false)
                }
            }
        }
    }

    private fun load() {
        _uiState.value = ForwardingUiState.Loading
        viewModelScope.launch {
            _uiState.value = when (val result = repository.status()) {
                is RemoteResult.Ok -> result.value.toReady()
                RemoteResult.Offline -> ForwardingUiState.Offline
                RemoteResult.NotConfigured -> ForwardingUiState.NotConfigured
                is RemoteResult.Refused, is RemoteResult.Failed -> ForwardingUiState.Failed
            }
        }
    }

    private fun ForwardingStatus.toReady() = ForwardingUiState.Ready(address, confirmation, imports, detailsAvailable)
}

/** Settings → "Import by email" (P2 wave 2, section 2; launch core C.9). Pro. */
@Composable
fun EmailForwardingRoute(onBack: () -> Unit) {
    val viewModel = hiltViewModel<EmailForwardingViewModel>()
    val pro = LocalProState.current.isPro
    LaunchedEffect(pro) { viewModel.setPro(pro) }
    val state by viewModel.uiState.collectAsStateWithLifecycle()
    EmailForwardingScreen(
        state = state,
        onBack = onBack,
        onRetry = viewModel::retry,
        onRefresh = viewModel::refresh,
        onConfirmDone = viewModel::confirmDone,
    )
}

@Composable
fun EmailForwardingScreen(
    state: ForwardingUiState,
    onBack: () -> Unit,
    onRetry: () -> Unit,
    onRefresh: () -> Unit = {},
    onConfirmDone: () -> Unit = {},
    now: Instant = Clock.System.now(),
) {
    Scaffold(
        topBar = {
            FlyTrackTopBar(
                title = stringResource(R.string.forwarding_title),
                onBack = onBack,
                actions = {
                    if (state is ForwardingUiState.Ready) {
                        IconButton(onClick = onRefresh, enabled = !state.refreshing) {
                            Icon(painterResource(R.drawable.ic_refresh), contentDescription = stringResource(R.string.forwarding_refresh))
                        }
                    }
                },
            )
        },
    ) { padding ->
        when (state) {
            ForwardingUiState.Offline -> OfflineState(Modifier.fillMaxSize().padding(padding), onRetry = onRetry)
            ForwardingUiState.NotConfigured -> BackendNotConfiguredState(Modifier.fillMaxSize().padding(padding))
            ForwardingUiState.Failed -> ErrorState(
                title = stringResource(R.string.forwarding_failed),
                modifier = Modifier.fillMaxSize().padding(padding),
                retryLabel = stringResource(R.string.action_retry),
                onRetry = onRetry,
            )
            ForwardingUiState.Loading, ForwardingUiState.Locked, is ForwardingUiState.Ready -> Column(
                Modifier
                    .fillMaxSize()
                    .padding(padding)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp, vertical = 8.dp),
            ) {
                Text(
                    stringResource(R.string.forwarding_intro),
                    style = MaterialTheme.typography.bodyLarge,
                )
                Spacer(Modifier.height(20.dp))
                when (state) {
                    is ForwardingUiState.Ready -> {
                        AddressCard(state.address)
                        val confirmation = state.confirmation
                        if (state.detailsAvailable && confirmation != null) {
                            Spacer(Modifier.height(16.dp))
                            ConfirmationCard(confirmation, busy = state.dismissing, onDone = onConfirmDone)
                        }
                        Spacer(Modifier.height(16.dp))
                        GmailSteps()
                    }
                    ForwardingUiState.Loading -> AddressCardSkeleton()
                    else -> ProFeatureTeaser(
                        title = stringResource(R.string.forwarding_teaser_title),
                        body = stringResource(R.string.forwarding_teaser_body),
                    )
                }
                Spacer(Modifier.height(24.dp))
                HowTo()
                if (state is ForwardingUiState.Ready && state.detailsAvailable) {
                    Spacer(Modifier.height(24.dp))
                    RecentImports(state.imports, now)
                }
                Spacer(Modifier.height(16.dp))
                Text(
                    stringResource(R.string.forwarding_privacy),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(24.dp))
            }
        }
    }
}

@Composable
private fun AddressCard(address: String) {
    val context = LocalContext.current
    val label = stringResource(R.string.forwarding_address_label)
    Surface(
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(16.dp)) {
            SectionCaption(label)
            Spacer(Modifier.height(8.dp))
            SelectionContainer {
                // Wraps on narrow screens and at large text sizes; never cut off.
                Text(address, style = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"))
            }
            Spacer(Modifier.height(12.dp))
            Row(Modifier.fillMaxWidth()) {
                PrimaryButton(
                    text = stringResource(R.string.forwarding_action_copy),
                    onClick = { copyText(context, label, address, R.string.forwarding_copied) },
                    modifier = Modifier.weight(1f),
                )
                Spacer(Modifier.width(12.dp))
                SecondaryButton(
                    text = stringResource(R.string.forwarding_action_share),
                    onClick = { shareAddress(context, address) },
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }
}

/** The address card while the first answer is on its way: its shape, no text. */
@Composable
private fun AddressCardSkeleton() {
    val loading = stringResource(R.string.state_loading)
    val bar = MaterialTheme.colorScheme.surfaceContainerHighest
    Surface(
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        modifier = Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = loading },
    ) {
        Column(Modifier.padding(16.dp)) {
            Box(Modifier.width(140.dp).height(14.dp).background(bar, RoundedCornerShape(4.dp)))
            Spacer(Modifier.height(12.dp))
            Box(Modifier.fillMaxWidth().height(20.dp).background(bar, RoundedCornerShape(4.dp)))
            Spacer(Modifier.height(16.dp))
            Box(Modifier.fillMaxWidth().height(48.dp).background(bar, RoundedCornerShape(24.dp)))
        }
    }
}

/** Gmail sent its "confirm forwarding" email to the address: the code and the link, with an accent hairline. */
@Composable
private fun ConfirmationCard(confirmation: ForwardingConfirmation, busy: Boolean, onDone: () -> Unit) {
    val context = LocalContext.current
    Surface(
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, FlyTrackTheme.accentText),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(16.dp)) {
            Text(
                stringResource(R.string.forwarding_confirm_title),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() },
            )
            Spacer(Modifier.height(6.dp))
            Text(
                confirmation.account?.let { stringResource(R.string.forwarding_confirm_body, it) }
                    ?: stringResource(R.string.forwarding_confirm_body_no_account),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            val code = confirmation.code
            if (code != null) {
                val codeLabel = stringResource(R.string.forwarding_confirm_code_label)
                Spacer(Modifier.height(14.dp))
                SectionCaption(codeLabel)
                // Read digit by digit, not as one large number.
                val spoken = code.toList().joinToString(" ")
                Text(
                    code,
                    style = FlyTrackTheme.type.numeralL,
                    modifier = Modifier.padding(top = 2.dp).semantics { contentDescription = spoken },
                )
                TextButton(
                    onClick = { copyText(context, codeLabel, code, R.string.forwarding_code_copied) },
                    modifier = Modifier.defaultMinSize(minHeight = 48.dp),
                ) { Text(stringResource(R.string.forwarding_confirm_copy_code)) }
            }
            // The link is opened only on Google's two mail hosts; anything else gets no button.
            if (confirmation.canOpenLink) {
                Spacer(Modifier.height(8.dp))
                PrimaryButton(
                    text = stringResource(R.string.forwarding_confirm_open),
                    onClick = { openGmailLink(context, confirmation.link) },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            TextButton(
                onClick = onDone,
                enabled = !busy,
                modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp),
            ) { Text(stringResource(R.string.forwarding_confirm_done)) }
        }
    }
}

/** "Forward automatically from Gmail": closed until tapped, then the five numbered steps. */
@Composable
private fun GmailSteps() {
    var open by rememberSaveable { mutableStateOf(false) }
    val expanded = stringResource(R.string.forwarding_gmail_expanded)
    val collapsed = stringResource(R.string.forwarding_gmail_collapsed)
    Surface(
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column {
            Row(
                Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 56.dp)
                    .clickable(role = Role.Button) { open = !open }
                    .semantics { stateDescription = if (open) expanded else collapsed }
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    stringResource(R.string.forwarding_gmail_title),
                    style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.weight(1f),
                )
                Icon(
                    painterResource(R.drawable.ic_expand_more),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.rotate(if (open) 180f else 0f),
                )
            }
            AnimatedVisibility(visible = open) {
                Column(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 16.dp)) {
                    NumberedSteps(
                        listOf(
                            R.string.forwarding_gmail_step_1,
                            R.string.forwarding_gmail_step_2,
                            R.string.forwarding_gmail_step_3,
                            R.string.forwarding_gmail_step_4,
                            R.string.forwarding_gmail_step_5,
                        ),
                        firstTop = 0.dp,
                    )
                }
            }
        }
    }
}

@Composable
private fun NumberedSteps(steps: List<Int>, firstTop: androidx.compose.ui.unit.Dp = 10.dp) {
    steps.forEachIndexed { index, step ->
        Row(Modifier.padding(top = if (index == 0) firstTop else 10.dp)) {
            Text("${index + 1}.", style = MaterialTheme.typography.bodyLarge, color = FlyTrackTheme.accentText)
            Spacer(Modifier.width(10.dp))
            Text(stringResource(step), style = MaterialTheme.typography.bodyLarge)
        }
    }
}

@Composable
private fun HowTo() {
    Text(
        stringResource(R.string.forwarding_howto_title),
        style = MaterialTheme.typography.titleMedium,
        modifier = Modifier.semantics { heading() },
    )
    NumberedSteps(listOf(R.string.forwarding_step_1, R.string.forwarding_step_2, R.string.forwarding_step_3))
}

/** The newest forwarded emails: what became of each, where it came from and when. */
@Composable
private fun RecentImports(imports: List<ForwardingImport>, now: Instant) {
    Text(
        stringResource(R.string.forwarding_recent_title),
        style = MaterialTheme.typography.titleMedium,
        modifier = Modifier.semantics { heading() },
    )
    if (imports.isEmpty()) {
        Text(
            stringResource(R.string.forwarding_recent_empty),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 8.dp),
        )
        return
    }
    imports.forEach { row ->
        val outcome = row.outcome
        Row(
            Modifier.fillMaxWidth().padding(top = 12.dp).semantics(mergeDescendants = true) {},
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                painterResource(outcomeIcon(outcome)),
                contentDescription = null,
                tint = if (outcome is ForwardingOutcome.Added) FlyTrackTheme.accentText else MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(20.dp),
            )
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(outcomeText(outcome), style = MaterialTheme.typography.bodyLarge)
                val time = row.receivedAt?.let { relativeTimeText(relativeTime(minOf(it, now), now)) }
                val second = listOfNotNull(row.fromDomain, time).joinToString(" · ")
                if (second.isNotEmpty()) {
                    Text(second, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

@Composable
private fun outcomeText(outcome: ForwardingOutcome): String = when (outcome) {
    is ForwardingOutcome.Added -> pluralStringResource(R.plurals.forwarding_outcome_added, outcome.flights, outcome.flights)
    ForwardingOutcome.AlreadyTracked -> stringResource(R.string.forwarding_outcome_already)
    ForwardingOutcome.NoFlights -> stringResource(R.string.forwarding_outcome_none)
    ForwardingOutcome.NotPro -> stringResource(R.string.forwarding_outcome_not_pro)
    ForwardingOutcome.TrackingLimit -> stringResource(R.string.forwarding_outcome_limit)
    ForwardingOutcome.TooLarge -> stringResource(R.string.forwarding_outcome_too_large)
    ForwardingOutcome.Retry -> stringResource(R.string.forwarding_outcome_retry)
}

private fun outcomeIcon(outcome: ForwardingOutcome): Int = when (outcome) {
    is ForwardingOutcome.Added, ForwardingOutcome.AlreadyTracked -> R.drawable.ic_check
    ForwardingOutcome.NoFlights, ForwardingOutcome.NotPro -> R.drawable.ic_info
    ForwardingOutcome.TrackingLimit, ForwardingOutcome.TooLarge, ForwardingOutcome.Retry -> R.drawable.ic_warning
}

/** The system share sheet with the plain address. */
private fun shareAddress(context: Context, address: String) {
    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, address)
    try {
        context.startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (_: ActivityNotFoundException) {
        // Nothing on this phone can share text.
    }
}

/** Opens Gmail's confirmation page in the browser. The host guard is repeated here: never trust the caller. */
private fun openGmailLink(context: Context, link: String) {
    if (!isGmailConfirmLink(link)) return
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (_: ActivityNotFoundException) {
        // No browser: the code can still be typed into Gmail.
    }
}

@Preview(showBackground = true)
@Composable
private fun EmailForwardingPreview() {
    val now = Instant.parse("2026-12-05T10:00:00Z")
    FlyTrackTheme {
        EmailForwardingScreen(
            ForwardingUiState.Ready(
                address = "trips+ab3kq7mz2x@in.airbourne.voylark.com",
                confirmation = ForwardingConfirmation(12, "123456789", "https://mail-settings.google.com/mail/vf-example", "as•••@gmail.com"),
                imports = listOf(
                    ForwardingImport(88, Instant.parse("2026-12-05T09:00:11Z"), "example.com", "added", 2, null),
                    ForwardingImport(87, Instant.parse("2026-12-04T09:00:11Z"), "example.org", "no_flights", 0, null),
                ),
            ),
            onBack = {},
            onRetry = {},
            now = now,
        )
    }
}

@Preview(showBackground = true)
@Composable
private fun EmailForwardingLockedPreview() {
    FlyTrackTheme { EmailForwardingScreen(ForwardingUiState.Locked, onBack = {}, onRetry = {}) }
}

package app.flytrack.feature.settings

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings as AndroidSettings
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.feature.flights.ui.alertJourneyTitle
import app.flytrack.feature.flights.presentation.byJourney
import app.flytrack.feature.flights.presentation.AlertGroup
import app.flytrack.data.repo.Appearance
import app.flytrack.push.PermissionHealth
import app.flytrack.ui.components.FlyCard
import app.flytrack.ui.components.HairlineDivider
import app.flytrack.ui.components.SectionCaption
import app.flytrack.ui.motion.pressScale
import app.flytrack.ui.theme.FlyTrackTheme
import java.util.Locale

// Settings, split into a short top level and six subcategory screens (docs/UI_LIVELY_SPEC.md 7.3). Every option of
// the old single list lives in exactly one page; the page bodies reuse the existing sections unchanged.

/**
 * What the top-level summaries need that the settings state itself does not hold. Values that are not already on
 * the phone stay false/null and the row falls back to its default line: the top level never asks the network.
 */
data class SettingsTopSummary(
    val isPro: Boolean = false,
    val quietFrom: String? = null,
    val quietUntil: String? = null,
    val calendarAutoCheck: Boolean = false,
    val tripItConnected: Boolean = false,
    val emailForwarding: Boolean = false,
    val crewMode: Boolean = false,
)

fun SettingsPageKind.titleRes(): Int = when (this) {
    SettingsPageKind.ACCOUNT -> R.string.settings_group_account
    SettingsPageKind.ALERTS -> R.string.settings_group_alerts
    SettingsPageKind.IMPORTS -> R.string.settings_group_imports
    SettingsPageKind.PRIVACY -> R.string.settings_group_privacy
    SettingsPageKind.TRAVEL -> R.string.settings_group_travel
    SettingsPageKind.APPEARANCE -> R.string.settings_group_appearance
}

private fun SettingsPageKind.iconRes(): Int = when (this) {
    SettingsPageKind.ACCOUNT -> R.drawable.ic_person
    SettingsPageKind.ALERTS -> R.drawable.ic_bell
    SettingsPageKind.IMPORTS -> R.drawable.ic_calendar
    SettingsPageKind.PRIVACY -> R.drawable.ic_social_family
    SettingsPageKind.TRAVEL -> R.drawable.ic_radar
    SettingsPageKind.APPEARANCE -> R.drawable.ic_settings
}

/** The top level: profile header, six subcategory rows with a one-line summary each, and the version. */
@Composable
internal fun SettingsTopLevel(
    state: SettingsUiState,
    summary: SettingsTopSummary,
    appearance: Appearance,
    onOpenPage: (SettingsPageKind) -> Unit,
) {
    val account = accountText(state.account)
    ProfileHeader(account, summary.isPro, onClick = { onOpenPage(SettingsPageKind.ACCOUNT) })
    Spacer(Modifier.height(16.dp))
    FlyCard(contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp)) {
        SettingsPageKind.entries.forEachIndexed { index, page ->
            if (index > 0) HairlineDivider(Modifier.padding(start = 68.dp))
            val (line, warn) = pageSummary(page, state, summary, appearance, account)
            SettingsCategoryRow(page, line, warn, onClick = { onOpenPage(page) })
        }
    }
    Spacer(Modifier.height(24.dp))
    Text(
        text = stringResource(R.string.settings_version, state.versionName),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        textAlign = TextAlign.Center,
        modifier = Modifier.fillMaxWidth(),
    )
}

@Composable
private fun pageSummary(
    page: SettingsPageKind,
    state: SettingsUiState,
    summary: SettingsTopSummary,
    appearance: Appearance,
    account: String,
): Pair<String, Boolean> = when (page) {
    SettingsPageKind.ACCOUNT -> stringResource(
        R.string.settings_sum_account,
        account,
        stringResource(if (accountSummary(summary.isPro) == PlanBadge.PRO) R.string.settings_sum_pro else R.string.settings_sum_free_plan),
    ) to false
    SettingsPageKind.ALERTS -> {
        val off = state.health?.permission.let { it == PermissionHealth.DENIED || it == PermissionHealth.NOT_REQUIRED_BUT_BLOCKED }
        when (val s = alertsSummary(state.alerts.count { it.enabled && !it.locked }, state.alerts.size, summary.quietFrom, summary.quietUntil, off)) {
            AlertsSummary.Off -> stringResource(R.string.settings_sum_notifications_off) to true
            is AlertsSummary.On -> {
                val on = stringResource(R.string.settings_sum_alerts_on, s.enabled, s.total)
                (s.quiet?.let { (from, until) -> stringResource(R.string.settings_sum_joined, on, stringResource(R.string.settings_sum_quiet, from, until)) } ?: on) to false
            }
        }
    }
    SettingsPageKind.IMPORTS -> {
        val sources = importsSummary(summary.calendarAutoCheck, state.gmail != null, summary.tripItConnected, summary.emailForwarding)
        if (sources.isEmpty()) {
            stringResource(R.string.settings_sum_imports_default) to false
        } else {
            stringResource(R.string.settings_sum_connected, sources.map { importSourceText(it) }.joinToString(", ")) to false
        }
    }
    SettingsPageKind.PRIVACY -> stringResource(R.string.settings_sum_privacy) to false
    SettingsPageKind.TRAVEL -> stringResource(if (summary.crewMode) R.string.settings_sum_crew_on else R.string.settings_sum_travel_default) to false
    SettingsPageKind.APPEARANCE -> stringResource(
        R.string.settings_sum_joined,
        stringResource(
            when (appearance) {
                Appearance.SYSTEM -> R.string.settings_appearance_system
                Appearance.LIGHT -> R.string.settings_appearance_light
                Appearance.DARK -> R.string.settings_appearance_dark
            },
        ),
        Locale.getDefault().let { it.getDisplayLanguage(it).replaceFirstChar { c -> c.titlecase(it) } },
    ) to false
}

@Composable
private fun importSourceText(source: ImportSource): String = stringResource(
    when (source) {
        ImportSource.CALENDAR -> R.string.settings_source_calendar
        ImportSource.GMAIL -> R.string.settings_source_gmail
        ImportSource.TRIPIT -> R.string.settings_source_tripit
        ImportSource.EMAIL -> R.string.settings_source_email
    },
)

@Composable
private fun ProfileHeader(account: String, isPro: Boolean, onClick: () -> Unit) {
    // First letter of the email when signed in with Google; otherwise a person glyph.
    val email = account.split(' ').firstOrNull { it.contains('@') }
    val initial = email?.firstOrNull { it.isLetter() }?.uppercaseChar()
    FlyCard(onClick = onClick, onClickLabel = stringResource(R.string.settings_group_account)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(48.dp).background(FlyTrackTheme.pearl.highlight, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                if (initial != null) {
                    Text(initial.toString(), style = MaterialTheme.typography.headlineSmall, color = MaterialTheme.colorScheme.onSurface)
                } else {
                    Icon(painterResource(R.drawable.ic_person), contentDescription = null, tint = MaterialTheme.colorScheme.onSurface)
                }
            }
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                Text(account, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurface, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(
                    stringResource(R.string.settings_group_account),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (isPro) {
                Surface(shape = CircleShape, color = FlyTrackTheme.pearl.highlight, contentColor = MaterialTheme.colorScheme.onSurface) {
                    Text(
                        stringResource(R.string.settings_pro_badge),
                        style = FlyTrackTheme.type.caption,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                    )
                }
                Spacer(Modifier.width(4.dp))
            }
            Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** One subcategory row: icon tile, title, one-line summary (wraps), chevron. One TalkBack button. */
@Composable
private fun SettingsCategoryRow(page: SettingsPageKind, summary: String, warn: Boolean, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    Row(
        Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 64.dp)
            .pressScale(interaction)
            .clickable(interactionSource = interaction, indication = ripple(), role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) { role = Role.Button }
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(36.dp).background(FlyTrackTheme.pearl.highlight, RoundedCornerShape(8.dp)),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(page.iconRes()), contentDescription = null, tint = MaterialTheme.colorScheme.onSurface, modifier = Modifier.size(20.dp))
        }
        Spacer(Modifier.width(16.dp))
        Column(Modifier.weight(1f)) {
            Text(stringResource(page.titleRes()), style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurface)
            Text(
                summary,
                style = MaterialTheme.typography.bodySmall,
                color = if (warn) FlyTrackTheme.statusColors.cancelled.content else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** A titled group inside a subcategory page. */
@Composable
internal fun SettingsGroup(caption: String?, content: @Composable () -> Unit) {
    Spacer(Modifier.height(16.dp))
    FlyCard {
        if (caption != null) {
            SectionCaption(caption)
            Spacer(Modifier.height(4.dp))
        }
        content()
    }
}

/** The alert switches, captioned by part of the trip (spec 7.4). */
@Composable
internal fun AlertSwitchesByJourney(
    alerts: List<app.flytrack.feature.flights.presentation.AlertToggleUiModel>,
    row: @Composable (app.flytrack.feature.flights.presentation.AlertToggleUiModel) -> Unit,
) {
    alerts.byJourney().forEachIndexed { index, (journey, toggles) ->
        Text(
            alertJourneyTitle(journey),
            style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = if (index == 0) 8.dp else 16.dp, bottom = 2.dp),
        )
        toggles.forEach { row(it) }
    }
}

/** "Always makes a sound" under the baggage switch: belt alerts are critical. */
@Composable
internal fun alertHint(group: AlertGroup): String? =
    if (group == AlertGroup.BAGGAGE && group.alwaysSounds) stringResource(R.string.settings_alert_always_sound) else null

/**
 * "App language": the phone's per-app language page (Android 13+). Hidden below 13, where the app follows the
 * phone's language.
 */
@Composable
internal fun AppLanguageRow() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
    val context = LocalContext.current
    Row(
        Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 56.dp)
            .clickable(role = Role.Button) {
                val intent = Intent(AndroidSettings.ACTION_APP_LOCALE_SETTINGS, Uri.fromParts("package", context.packageName, null))
                runCatching { context.startActivity(intent) }
            }
            .semantics(mergeDescendants = true) {}
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(stringResource(R.string.settings_app_language), style = MaterialTheme.typography.bodyLarge)
            Text(
                stringResource(R.string.settings_app_language_hint),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** A plain navigation row inside a page ("Language for alerts" → Alerts & notifications). */
@Composable
internal fun SettingsLinkRow(title: String, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 48.dp)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(title, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
        Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

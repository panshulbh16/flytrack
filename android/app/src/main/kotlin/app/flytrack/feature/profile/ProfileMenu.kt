package app.flytrack.feature.profile

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.flytrack.R
import app.flytrack.feature.billing.ui.LocalProState
import app.flytrack.ui.nav.LocalAppNavigator
import app.flytrack.ui.theme.FlyTrackTheme

/**
 * The avatar: a circle in the pearl highlight with the user's initials, or the person glyph when there is
 * no name. Decorative for TalkBack: whatever holds it carries the label.
 */
@Composable
fun ProfileAvatar(name: String?, modifier: Modifier = Modifier, size: Dp = 32.dp, textStyle: TextStyle? = null) {
    val letters = initials(name)
    Box(
        modifier.size(size).clip(CircleShape).background(FlyTrackTheme.pearl.highlight).clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        if (letters != null) {
            Text(
                text = letters,
                style = textStyle ?: MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                softWrap = false,
            )
        } else {
            Icon(
                painterResource(R.drawable.ic_person),
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(size * 0.56f),
            )
        }
    }
}

/** The profile button of a tab root, wired to the signed-in user's name and the app's navigation. */
@Composable
fun ProfileButton(modifier: Modifier = Modifier) {
    val viewModel: ProfileBadgeViewModel = hiltViewModel()
    val name by viewModel.displayName.collectAsStateWithLifecycle()
    val navigator = LocalAppNavigator.current
    ProfileMenuButton(
        name = name,
        // "Planes near me" is offered to Pro users here; free users keep the entry in Settings, with the Pro note.
        showPlanesNearMe = LocalProState.current.isPro,
        onEditProfile = navigator::openEditProfile,
        onManageFriends = navigator::openFriends,
        onSettings = navigator::openSettings,
        onPlanesNearMe = { navigator.openRadar(iata = null) },
        modifier = modifier,
    )
}

/**
 * A 32dp avatar inside a 48dp target that opens the profile menu: the name with "Edit profile", Manage
 * friends, Settings and Planes near me.
 */
@Composable
fun ProfileMenuButton(
    name: String?,
    showPlanesNearMe: Boolean,
    onEditProfile: () -> Unit,
    onManageFriends: () -> Unit,
    onSettings: () -> Unit,
    onPlanesNearMe: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var expanded by remember { mutableStateOf(false) }
    val label = stringResource(R.string.shell_profile_a11y)
    fun pick(action: () -> Unit) {
        expanded = false
        action()
    }
    Box(modifier) {
        Box(
            Modifier
                .size(48.dp)
                .clip(CircleShape)
                .clickable(role = Role.Button) { expanded = true }
                .semantics { contentDescription = label },
            contentAlignment = Alignment.Center,
        ) {
            ProfileAvatar(name)
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            DropdownMenuItem(
                text = {
                    Column(Modifier.widthIn(max = 220.dp).padding(vertical = 4.dp)) {
                        Text(
                            name ?: stringResource(R.string.shell_profile_add_name),
                            style = MaterialTheme.typography.titleMedium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            stringResource(R.string.profile_edit_title),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                },
                leadingIcon = { ProfileAvatar(name, size = 40.dp, textStyle = MaterialTheme.typography.titleSmall) },
                onClick = { pick(onEditProfile) },
                modifier = Modifier.defaultMinSize(minHeight = 64.dp),
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            MenuRow(R.drawable.ic_social_family, stringResource(R.string.shell_menu_manage_friends)) { pick(onManageFriends) }
            MenuRow(R.drawable.ic_settings, stringResource(R.string.action_settings)) { pick(onSettings) }
            if (showPlanesNearMe) {
                MenuRow(R.drawable.ic_radar, stringResource(R.string.radar_action_near_me)) { pick(onPlanesNearMe) }
            }
        }
    }
}

@Composable
private fun MenuRow(icon: Int, text: String, onClick: () -> Unit) {
    DropdownMenuItem(
        text = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(text, style = MaterialTheme.typography.bodyLarge)
                Spacer(Modifier.width(8.dp))
            }
        },
        leadingIcon = { Icon(painterResource(icon), contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant) },
        onClick = onClick,
    )
}

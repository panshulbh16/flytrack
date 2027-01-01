package app.flytrack.feature.friends

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import app.flytrack.R
import app.flytrack.feature.profile.ProfileButton
import app.flytrack.ui.components.BackendNotConfiguredState
import app.flytrack.ui.components.EmptyState
import app.flytrack.ui.components.ErrorState
import app.flytrack.ui.components.FlyTrackTopBar
import app.flytrack.ui.components.LoadingState
import app.flytrack.ui.components.OfflineState
import app.flytrack.ui.nav.LocalBottomBarClearance
import app.flytrack.ui.nav.LocalShellChrome
import kotlinx.coroutines.flow.drop

// Two family members may share the same flight. Never carry a detail or removal across senders.
private val FriendFlightUiModel.shareKey get() = friendId to card.flightId

/**
 * Entry point of the Friends tab (docs/AIR_TIME_SPEC.md 1.5): the flights friends share with the user,
 * earliest departure first. Inviting, codes and the friends list stay on the Manage friends screen, which
 * [onAddFriend] opens.
 */
@Composable
fun FriendsTabRoute(onAddFriend: () -> Unit, onEnterCode: () -> Unit) {
    val friends = rememberFriendsFlights()
    val context = androidx.compose.ui.platform.LocalContext.current
    // The regular detail route saves to the personal cache. Keep family details tied to the live grant.
    var selected by remember { mutableStateOf<Pair<String, String>?>(null) }
    val state = friends.state.value
    val current = state.flights.firstOrNull { it.shareKey == selected }
    LaunchedEffect(current) { if (current == null) selected = null }
    if (current != null) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { selected = null },
            title = { Text(stringResource(R.string.friends_flight_of, friendName(current.friendName))) },
            text = { app.flytrack.feature.flights.ui.FlightCard(current.card) },
            confirmButton = { TextButton(onClick = { selected = null }) { Text(stringResource(android.R.string.ok)) } },
        )
    }
    FriendsTabScreen(
        state = state,
        onOpenFlight = { selected = it.shareKey },
        onRemove = { row -> friends.dismiss(row) {
            android.widget.Toast.makeText(context, R.string.shared_flight_remove_failed, android.widget.Toast.LENGTH_SHORT).show()
        } },
        onAddFriend = onAddFriend,
        onEnterCode = onEnterCode,
        onRefresh = friends::refresh,
        profileAction = { ProfileButton() },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FriendsTabScreen(
    state: FriendsFlightsUiState,
    onOpenFlight: (FriendFlightUiModel) -> Unit,
    onAddFriend: () -> Unit,
    onEnterCode: () -> Unit,
    onRefresh: () -> Unit,
    profileAction: @Composable () -> Unit = {},
    onRemove: (FriendFlightUiModel) -> Unit = {},
) {
    var pending by remember { mutableStateOf<Pair<String, String>?>(null) }
    val pendingRow = state.flights.firstOrNull { it.shareKey == pending }
    LaunchedEffect(pendingRow) { if (pendingRow == null) pending = null }
    pendingRow?.let { row ->
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { pending = null },
            title = { Text(stringResource(R.string.shared_flight_remove_title)) },
            text = { Text(stringResource(R.string.shared_flight_remove_explanation)) },
            confirmButton = { TextButton(onClick = { pending = null; onRemove(row) }) {
                Text(stringResource(R.string.shared_flight_remove_flight))
            } },
            dismissButton = { TextButton(onClick = { pending = null }) {
                Text(stringResource(android.R.string.cancel))
            } },
        )
    }
    val clearance = LocalBottomBarClearance.current
    val listState = rememberLazyListState()
    // The tab was tapped again while it is shown: back to the top.
    val chrome = LocalShellChrome.current
    LaunchedEffect(chrome) {
        snapshotFlow { chrome.reselected }.drop(1).collect { listState.animateScrollToItem(0) }
    }
    Scaffold(
        topBar = { FlyTrackTopBar(title = stringResource(R.string.friends_title), large = true, actions = { profileAction() }) },
    ) { padding ->
        val fill = Modifier.fillMaxSize().padding(padding)
        when (state.load) {
            FriendsFlightsLoad.LOADING -> LoadingState(fill)
            FriendsFlightsLoad.OFFLINE -> OfflineState(fill, onRetry = onRefresh)
            FriendsFlightsLoad.NOT_CONFIGURED -> BackendNotConfiguredState(fill)
            FriendsFlightsLoad.FAILED -> ErrorState(
                title = stringResource(R.string.friends_load_failed),
                modifier = fill,
                retryLabel = stringResource(R.string.action_retry),
                onRetry = onRefresh,
            )
            FriendsFlightsLoad.LOADED -> PullToRefreshBox(isRefreshing = state.refreshing, onRefresh = onRefresh, modifier = fill) {
                if (state.flights.isEmpty()) {
                    // Scrollable so that pull-to-refresh also works on the empty tab.
                    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = clearance)) {
                        EmptyState(
                            title = stringResource(R.string.friendstab_empty_title),
                            message = stringResource(R.string.friendstab_empty_body),
                            icon = painterResource(R.drawable.ic_social_family),
                            actionLabel = stringResource(R.string.friendstab_add),
                            onAction = onAddFriend,
                        )
                        TextButton(onClick = onEnterCode, modifier = Modifier.align(Alignment.CenterHorizontally)) {
                            Text(stringResource(R.string.friendstab_enter_code))
                        }
                    }
                } else {
                    LazyColumn(
                        state = listState,
                        modifier = Modifier.fillMaxSize(),
                        contentPadding = PaddingValues(start = 16.dp, top = 8.dp, end = 16.dp, bottom = 16.dp + clearance),
                    ) {
                        friendsFlightsItems(state, onOpenFlight) { pending = it.shareKey }
                        item(key = "add-friend", contentType = "action") {
                            TextButton(onClick = onAddFriend) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Icon(painterResource(R.drawable.ic_add), contentDescription = null, modifier = Modifier.size(18.dp))
                                    Spacer(Modifier.width(8.dp))
                                    Text(stringResource(R.string.friendstab_add))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

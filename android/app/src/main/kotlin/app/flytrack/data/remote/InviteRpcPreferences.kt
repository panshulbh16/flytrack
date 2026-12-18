package app.flytrack.data.remote

import io.ktor.client.plugins.api.createClientPlugin
import io.ktor.http.HttpMethod
import io.ktor.http.encodedPath

/** Narrow transport policy for mutating invite acceptance, not a global RPC header override. */
internal val InviteRpcPreferencePolicy = createClientPlugin("InviteRpcPreferencePolicy") {
    onRequest { request, _ ->
        if (request.method == HttpMethod.Post && request.url.encodedPath in setOf(
                "/rest/v1/rpc/accept_friend_invite",
                "/rest/v1/rpc/accept_family_invite",
            )
        ) {
            val preferences = request.headers.getAll("Prefer")
            // Never silently turn a requested dry-run into a real membership mutation.
            require(preferences.orEmpty().all { it.isBlank() }) {
                "Invite acceptance does not support request preferences"
            }
            request.headers.remove("Prefer")
        }
    }
}

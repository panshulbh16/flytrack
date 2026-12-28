import FlyTrackCore
import Foundation
import Supabase

// Backend adapters for Air Time (docs/AIR_TIME_SPEC.md section 8): the Flight log's `my_past_flights` and the profile
// name update. `my_passport` with the Air Time fields is read by `LivePassport` (P2Services.swift).

/// `my_past_flights(p_scope, p_year, p_sort, p_q, p_limit, p_offset)`. A nil year or query is left out, so the
/// server's defaults (null) apply.
@MainActor
final class LivePastFlights: PastFlightsSource {
    private let stack: SupabaseStack
    init(stack: SupabaseStack) { self.stack = stack }

    func pastFlights(_ query: PastFlightsQuery) async -> PastFlightsResult {
        guard let client = stack.client else { return .notConfigured }
        guard client.auth.currentSession != nil else { return .failed }
        let params = PastFlightsParams(
            p_scope: query.scopeArgument, p_year: query.selection.yearArgument, p_sort: query.sort.rawValue, p_q: query.q,
            p_limit: query.limit, p_offset: query.offset
        )
        do {
            let data = try await client.rpc("my_past_flights", params: params).execute().data
            guard let page = parsePastFlights(data) else { return .failed }
            return .page(page)
        } catch is URLError {
            return .offline
        } catch {
            return .failed
        }
    }
}

private struct PastFlightsParams: Encodable {
    var p_scope: String
    var p_year: Int?
    var p_sort: String
    var p_q: String?
    var p_limit: Int
    var p_offset: Int
}

/// The caller's own `profiles.display_name` (section 8.4): an update through PostgREST, then the cached profile is
/// read again. The name is required.
@MainActor
final class LiveDisplayName: DisplayNameSaving {
    private let backend: Wave2Backend
    private let profiles: LiveProfileRepository

    init(backend: Wave2Backend, profiles: LiveProfileRepository) {
        self.backend = backend
        self.profiles = profiles
    }

    func saveDisplayName(_ name: String?) async -> Bool {
        guard let name, isDisplayNameValid(name) else { return false }
        let result: RemoteResult<Bool> = await backend.call { client, userId in
            _ = try await client.from("profiles").update(DisplayNamePatch(display_name: name)).eq("id", value: userId).execute()
            return true
        }
        guard case .ok = result else { return false }
        _ = await profiles.refresh()
        return true
    }
}

private struct DisplayNamePatch: Encodable {
    var display_name: String?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(display_name, forKey: .display_name)
    }

    private enum CodingKeys: String, CodingKey { case display_name }
}

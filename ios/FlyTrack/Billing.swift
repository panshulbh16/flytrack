import FlyTrackCore
import Foundation
import Observation
import StoreKit
import Supabase
import SwiftUI

/// Apple provides localized prices and signed transactions. The backend is the sole authority
/// for access and must acknowledge each transaction before StoreKit may discard it.
@MainActor
final class StoreKitBilling: BillingGateway {
    private let stack: SupabaseStack
    private var boundUser: UUID?
    private var listener: Task<Void, Never>?
    private var plans: [PlanKind: Product] = [:]
    var onChange: (@MainActor () async -> Void)?

    init(stack: SupabaseStack) { self.stack = stack }
    deinit { listener?.cancel() }

    var isAvailable: Bool { stack.client != nil }

    private var currentUser: UUID? {
        guard let boundUser, stack.client?.auth.currentSession?.user.id == boundUser else { return nil }
        return boundUser
    }

    func storeEntitlement() async -> StoreEntitlement? { nil }

    func identify(userId: String) async {
        guard let user = UUID(uuidString: userId), stack.client?.auth.currentSession?.user.id == user else { return }
        guard boundUser != user else { return }
        boundUser = user
        plans.removeAll()
        if listener == nil {
            listener = Task { [weak self] in
                for await event in StoreKit.Transaction.updates {
                    guard !Task.isCancelled else { break }
                    guard case .verified(let transaction) = event, let self, let owner = self.currentUser else { continue }
                    if await self.deliver(transaction, owner: owner) { await self.onChange?() }
                }
            }
        }
        await syncPurchases()
    }

    private func ready(_ owner: UUID) async throws -> Bool {
        guard let client = stack.client, owner == currentUser else { return false }
        let reply: AppleBillingResponse = try await client.functions.invoke(
            BillingContract.functionSyncEntitlement, options: FunctionInvokeOptions(body: [String: String]())
        )
        return owner == currentUser && reply.canSell
    }

    func loadOffer() async -> OfferResult {
        guard let owner = currentUser else { return .notAvailable }
        do {
            plans.removeAll()
            // Apple can supply localized prices while checkout is paused.
            let products = try await Product.products(for: PlanKind.allCases.compactMap(\.subscriptionID))
            guard currentUser == owner else { return .notAvailable }
            guard !products.isEmpty else { return .failed("empty catalog") }
            let canSell = (try? await ready(owner)) == true
            guard currentUser == owner else { return .notAvailable }
            var options: [PlanOption] = []
            for plan in PlanKind.allCases {
                guard let id = plan.subscriptionID,
                      let item = products.first(where: { $0.id == id && $0.type == .autoRenewable }) else { continue }
                if canSell { plans[plan] = item }
                let price = StorePrice(formatted: item.displayPrice, amount: item.price, currencyCode: item.priceFormatStyle.currencyCode)
                options.append(PlanOption(kind: plan, productId: item.id, price: price))
            }
            guard !options.isEmpty else { return .failed("no subscriptions") }
            return canSell ? .available(options) : .preview(options)
        } catch is URLError { return .offline }
        catch StoreKitError.networkError { return .offline }
        catch { return .failed(nil) }
    }

    func singleFlight(owner: UUID) async -> Product? {
        guard (try? await ready(owner)) == true,
              let products = try? await Product.products(for: [BillingContract.productSingleFlight]),
              owner == currentUser else { return nil }
        return products.first { $0.id == BillingContract.productSingleFlight && $0.type == .consumable }
    }

    func purchase(_ plan: PlanKind) async -> PurchaseOutcome {
        guard let product = plans[plan], let owner = currentUser else { return .notAvailable }
        return await buy(product, owner: owner)
    }

    func buy(_ item: Product, owner: UUID) async -> PurchaseOutcome {
        do {
            guard try await ready(owner), currentUser == owner else { return .notAvailable }
            switch try await item.purchase(options: [.appAccountToken(owner)]) {
            case .pending: return .pending
            case .userCancelled: return .cancelled
            case .success(.unverified): return .failed(nil)
            case .success(.verified(let transaction)):
                guard transaction.productID == item.id else { return .failed(nil) }
                return await deliver(transaction, owner: owner) ? .purchased : .pending
            @unknown default: return .failed(nil)
            }
        } catch StoreKitError.userCancelled { return .cancelled }
        catch StoreKitError.networkError { return .offline }
        catch is URLError { return .offline }
        catch { return .failed(nil) }
    }

    private func deliver(_ transaction: StoreKit.Transaction, owner: UUID) async -> Bool {
        guard owner == currentUser, let client = stack.client,
              let request = ApplePurchase(id: transaction.id, productID: transaction.productID,
                                          accountToken: transaction.appAccountToken, userID: owner) else { return false }
        do {
            let response: AppleBillingResponse = try await client.functions.invoke(
                BillingContract.functionSyncEntitlement, options: FunctionInvokeOptions(body: request)
            )
            guard currentUser == owner, response.verified == true else { return false }
            await transaction.finish()
            return currentUser == owner
        } catch { return false } // Leave unfinished so the next launch or restore retries.
    }

    private func reconcile(owner: UUID) async -> Bool {
        var delivered = Set<UInt64>()
        var succeeded = true
        for sequence in [StoreKit.Transaction.unfinished, StoreKit.Transaction.currentEntitlements] {
            for await event in sequence {
                guard owner == currentUser else { return false }
                guard case .verified(let transaction) = event else { succeeded = false; continue }
                guard transaction.appAccountToken == owner,
                      delivered.insert(transaction.id).inserted else { continue }
                if !(await deliver(transaction, owner: owner)) { succeeded = false }
            }
        }
        if !delivered.isEmpty, currentUser == owner { await onChange?() }
        return succeeded && currentUser == owner
    }

    func syncPurchases() async {
        if let user = currentUser { _ = await reconcile(owner: user) }
    }

    func restore() async -> RestoreOutcome {
        guard let user = currentUser else { return .notAvailable }
        do {
            guard let client = stack.client else { return .verificationUnavailable }
            do {
                let status: AppleBillingResponse = try await client.functions.invoke(
                    BillingContract.functionSyncEntitlement, options: FunctionInvokeOptions(body: [String: String]())
                )
                guard currentUser == user else { return .failed(nil) }
                if status.storeKitUnavailable {
                    if status.canRestoreWithoutStoreKit { return .restored(hasPro: true) }
                    return status.plan == "pro" ? .accountActive : .verificationUnavailable
                }
            } catch is URLError { return .offline }
            catch { return .verificationUnavailable }
            // StoreKit normally has current subscriptions locally. Recheck an owned
            // subscription with the server before asking Apple for an account sync.
            for await event in StoreKit.Transaction.currentEntitlements {
                guard currentUser == user else { return .failed(nil) }
                guard case .verified(let transaction) = event,
                      transaction.productType == .autoRenewable,
                      transaction.appAccountToken == user,
                      transaction.revocationDate == nil, !transaction.isUpgraded,
                      let expiry = transaction.expirationDate, expiry > Date(),
                      PlanKind.allCases.contains(where: { $0.subscriptionID == transaction.productID }) else { continue }
                guard await deliver(transaction, owner: user) else { return .verificationUnavailable }
                // Only a refreshed server profile can confirm Pro, even for a signed transaction.
                return .restored(hasPro: false)
            }
            guard currentUser == user else { return .failed(nil) }
            try await AppStore.sync()
            guard currentUser == user else { return .failed(nil) }
            guard await reconcile(owner: user) else { return .failed(nil) }
            // ProService refreshes the profile, including web payments with no Apple receipt.
            return .restored(hasPro: false)
        } catch StoreKitError.userCancelled { return .cancelled }
        catch StoreKitError.networkError { return .offline }
        catch is URLError { return .offline }
        catch { return .failed(nil) }
    }
}

@MainActor
func makeGiftStore(_ billing: BillingGateway) -> GiftStore {
    (billing as? GiftStore) ?? UnavailableBilling()
}

/// The Pro state every screen reads. Reloaded at launch, after sign-in changes, after a purchase or restore, and when
/// StoreKit reports a transaction.
@MainActor
@Observable
final class ProCenter {
    private(set) var state: ProState = .free
    let service: ProService

    init(service: ProService) { self.service = service }

    func reload() async {
        let next = await service.proState()
        if next != state { state = next }
    }

    /// Bind billing to the active account before refreshing.
    func identifyAndReload() async {
        await service.identifyCurrentUser()
        await reload()
    }
}

/// Consumables never enter the account-wide entitlement. The backend issues a credit,
/// and only the signed-in owner can spend it on a tracked flight.
@MainActor
struct SingleFlightOffer: View {
    let shell: AppShell
    let store: DetailStore
    @State private var caption = ""
    @State private var busy = false
    @State private var pending = false
    @State private var owner = ""

    var body: some View {
        VStack {
            if !caption.isEmpty {
                Button(caption) { Task { await update(tapped: true) } }
                    .disabled(busy || store.model.passOwner != nil)
            }
        }.task { await update(tapped: false) }
    }

    private func update(tapped: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let id = store.model.flightId
        let result: RemoteResult<String> = await shell.passBackend.call { client, user in
            if tapped && owner != user { return "unavailable" }
            let claim = tapped && caption == "Use pass on this flight"
            struct Request: Encodable { let p_flight: String; let p_claim: Bool }
            let data = try await client.rpc("single_flight_pass", params: Request(p_flight: id, p_claim: claim)).execute().data
            let state = try JSONDecoder().decode(String.self, from: data)
            guard client.auth.currentSession?.user.id.uuidString.lowercased() == user else { return "unavailable" }
            owner = user
            return state
        }
        guard case .ok(let state) = result else {
            if tapped { caption = "Check flight pass" }
            return
        }
        switch state {
        case "unlocked":
            store.model.passOwner = owner
            caption = "Single Flight Pass active"
            await store.model.refresh()
        case "available": caption = "Use pass on this flight"
        case "purchase":
            guard !pending else { caption = "Check pending pass"; return }
            await shell.pro.identifyAndReload()
            guard let gateway = shell.billing as? StoreKitBilling,
                  let user = UUID(uuidString: owner),
                  let item = await gateway.singleFlight(owner: user) else { caption = ""; return }
            let offer = "Pro for this flight · " + item.displayPrice
            guard tapped, caption == offer else { caption = offer; return }
            switch await gateway.buy(item, owner: user) {
            case .purchased:
                pending = false
                caption = "Use pass on this flight"
            case .pending:
                pending = true
                caption = "Check pending pass"
            case .cancelled: break
            default: caption = "Check flight pass"
            }
        default: caption = ""
        }
    }
}

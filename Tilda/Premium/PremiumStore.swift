#if PREMIUM
import Observation
import StoreKit
import UIKit

/// Tilda Premium: one non-consumable purchase that unlocks a gold icon and a blue background, and nothing else.
@MainActor
@Observable
final class PremiumStore {
    static let productID = "com.augie15.tilda.premium"
    static let iconName = "AppIconPremium"

    private(set) var product: Product?
    private(set) var isLoading = false
    private(set) var isWorking = false
    private(set) var usesGoldIcon = false
    var message: String?

    @ObservationIgnored private var updates: Task<Void, Never>?

    /// Call once at launch: checks the purchase and listens for later changes (Ask to Buy, refunds, other devices).
    func start() {
        guard updates == nil else { return }
        usesGoldIcon = UIApplication.shared.alternateIconName == Self.iconName
        #if DEBUG
        // Shows the unlocked look in the simulator without a purchase.
        if ProcessInfo.processInfo.arguments.contains("-TildaPremium") {
            PremiumLook.shared.setUnlocked(true)
            return
        }
        #endif
        updates = Task { [weak self] in
            await self?.refresh()
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await self?.refresh()
            }
        }
    }

    /// Reads the entitlement iOS keeps on the phone.
    func refresh() async {
        var owned = false
        for await entitlement in Transaction.currentEntitlements {
            if case .verified(let transaction) = entitlement, transaction.productID == Self.productID,
               transaction.revocationDate == nil { owned = true }
        }
        PremiumLook.shared.setUnlocked(owned)
        // Changing the icon shows a system alert, so take it back only after a definite refund.
        if !owned, usesGoldIcon, case .verified(let last)? = await Transaction.latest(for: Self.productID),
           last.revocationDate != nil {
            await setGoldIcon(false)
        }
    }

    /// Asks the App Store for the price. Runs only when the Premium screen opens.
    func loadProduct() async {
        guard product == nil, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        product = try? await Product.products(for: [Self.productID]).first
    }

    func buy() async {
        guard let product, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                await transaction.finish()
                PremiumLook.shared.wantsMidnight = true
                PremiumLook.shared.setUnlocked(true)
            case .success(.unverified):
                message = "The App Store couldn't confirm the purchase. Try Restore purchase in a moment."
            case .pending:
                message = "Waiting for approval. The gold and blue will turn up once it's approved."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            message = "The purchase didn't go through. \(error.localizedDescription)"
        }
    }

    func restore() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await AppStore.sync()
            await refresh()
            if !PremiumLook.shared.isUnlocked { message = "No Tilda Premium purchase was found for this Apple Account." }
        } catch StoreKitError.userCancelled {
            // Closed the sign-in: nothing to say.
        } catch {
            message = "Couldn't reach the App Store. Try again in a moment."
        }
    }

    func setGoldIcon(_ gold: Bool) async {
        do {
            try await UIApplication.shared.setAlternateIconName(gold ? Self.iconName : nil)
        } catch {
            message = "The icon couldn't be changed. Try again."
        }
        usesGoldIcon = UIApplication.shared.alternateIconName == Self.iconName
    }
}
#endif

#if PREMIUM
import Foundation
import Observation

/// Whether the Tilda Premium background is showing. `Theme` reads this, so every screen follows it live.
/// Change it on the main thread only.
@Observable
final class PremiumLook {
    static let shared = PremiumLook()

    fileprivate(set) var isUnlocked: Bool
    var wantsMidnight: Bool {
        didSet { UserDefaults.standard.set(wantsMidnight, forKey: Self.midnightKey) }
    }

    /// The midnight blue background needs both the purchase and the switch.
    var isMidnight: Bool { isUnlocked && wantsMidnight }

    private static let unlockedKey = "premiumUnlocked"
    private static let midnightKey = "premiumMidnight"

    private init() {
        // The last known answer, so the colour is right from the first frame. PremiumStore checks it at launch.
        isUnlocked = UserDefaults.standard.bool(forKey: Self.unlockedKey)
        wantsMidnight = UserDefaults.standard.object(forKey: Self.midnightKey) as? Bool ?? true
    }

    func setUnlocked(_ unlocked: Bool) {
        guard unlocked != isUnlocked else { return }
        isUnlocked = unlocked
        UserDefaults.standard.set(unlocked, forKey: Self.unlockedKey)
    }
}
#endif

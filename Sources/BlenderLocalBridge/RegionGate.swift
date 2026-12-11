import Foundation
import Observation
import StoreKit

/// What the App Store the app came from allows.
///
/// China mainland asks for a government filing for any feature that
/// generates content with a model, and Image to 3D Model has none; so on
/// that storefront the feature is not offered at all, and the app's
/// compliance declaration there says so. Everything else is the same.
///
/// The storefront is the App Store account's, not the device's region or
/// language. It is read once at launch and remembered, so the feature does
/// not flash on before StoreKit answers on a later launch.
@MainActor @Observable
public final class RegionGate {
    public static let shared = RegionGate()

    /// The storefront's three-letter country code, "" while unknown.
    public private(set) var storefront: String

    /// Whether Image to 3D Model is left out.
    public var hidesImageTo3D: Bool { storefront == "CHN" }

    private static let key = "storefrontCountryCode"

    private init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-storefront"), i + 1 < args.count {
            storefront = args[i + 1]
            return
        }
        #endif
        storefront = UserDefaults.standard.string(forKey: Self.key) ?? ""
        Task { [weak self] in
            if let now = await Storefront.current { self?.set(now.countryCode) }
            for await next in Storefront.updates { self?.set(next.countryCode) }
        }
    }

    private func set(_ code: String) {
        guard code != storefront else { return }
        storefront = code
        UserDefaults.standard.set(code, forKey: Self.key)
    }
}

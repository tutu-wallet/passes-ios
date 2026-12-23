import Foundation

/// The five PKPASS pass styles. A boarding pass's `transitType` is `Pass.transitType`.
public enum PassType: Sendable, CaseIterable {
    case boardingPass
    case eventTicket
    case coupon
    case storeCard
    case generic
}

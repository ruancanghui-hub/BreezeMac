import Foundation

/// The existing manual route picker is intentionally stricter than the quick path.
/// A short delay trial only nominates a node. Retention uses fresh Mac requests.
public enum RouteVerification: Sendable {
    case manual, interactive, download

    public func allows(_ link: NetworkLinkSnapshot, tunnel: Bool?) -> Bool {
        guard link.status == .connected, !link.weakSignal, link.interface != .unknown,
              link.supportsDNS != false, tunnel == true || link.proxyEnabled == true else { return false }
        if link.interface == .other && (self == .manual || tunnel != true) { return false }
        if self == .download {
            return link.isExpensive == false && link.isConstrained == false &&
                (link.interface == .wifi || link.interface == .ethernet)
        }
        return true
    }

    func accepts(_ before: NetworkAssessment, _ after: NetworkAssessment, tunnel: Bool?,
                 oldMbps: Double?, newMbps: Double?) -> Bool {
        if self == .manual { return BoostEvidence.compare(before: before, after: after) == .improved }
        guard allows(before.link, tunnel: tunnel), allows(after.link, tunnel: tunnel),
              after.difference(from: before) != nil else { return false }
        func observations(_ report: NetworkAssessment, _ site: WebTarget) -> [Int?] {
            report.check.site(site).readings.map {
                guard let ms = $0.responseMS, (0...60_000).contains(ms) else { return nil }
                return max(1, Int(ms.rounded()))
            }
        }
        if self == .interactive {
            let a = RouteTrial(name: "before", apple: observations(before, .apple),
                               microsoft: observations(before, .microsoft))
            let b = RouteTrial(name: "after", apple: observations(after, .apple),
                               microsoft: observations(after, .microsoft))
            return RouteTrial.quickRecommendation(current: a, alternatives: [b]) != nil
        }
        guard let oldMbps, let newMbps, oldMbps.isFinite, newMbps.isFinite, oldMbps > 0,
              newMbps - oldMbps >= max(1, oldMbps * 0.12) else { return false }
        for site in WebTarget.allCases {
            guard let a = before.check.site(site).response, let b = after.check.site(site).response,
                  b <= a + max(35, a * 0.15) else { return false }
        }
        return true
    }
}

/// A grant represents a single set of trusted nodes, never an entire subscription.
/// New nodes, changed group membership or an outside selection require a new review.
public struct QuickRouteGrant: Sendable {
    private let original: RouteChoice
    private let approved: [String]

    public init(_ choice: RouteChoice) {
        original = choice
        approved = [choice.group.current] + choice.candidates
    }

    public func resolve(in inventory: VergeInventory) -> RouteChoice? {
        guard let group = inventory.groups.first(where: { $0.name == original.group.name }),
              approved.contains(group.current), original.matches(inventory, expected: group.current)
        else { return nil }
        return .init(inventory: inventory, group: group, candidates: approved.filter { $0 != group.current })
    }
}

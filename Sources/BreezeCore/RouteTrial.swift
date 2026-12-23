/// A short, paired trial of one candidate route. Missing responses are failures,
/// never zero-delay samples. These are web timings, not ICMP loss measurements.
public struct RouteTrial: Identifiable, Equatable, Sendable {
    public static let rounds = 3
    public let name: String
    public var id: String { name }
    public let successes: Int
    public let complete: Bool
    /// Median of all successful responses, rounded to the nearest millisecond.
    public let medianMS: Int?
    /// Largest within-site range. Different sites can have different baselines.
    public let spreadMS: Int?

    private struct Site: Equatable, Sendable {
        let times: [Int]
        var range: Int? {
            guard times.count >= 2, let first = times.first, let last = times.last else { return nil }
            return last - first
        }

        init(_ readings: [Int?]) {
            // Bound malformed input well beyond the controller's request timeout.
            times = readings.prefix(RouteTrial.rounds).compactMap { $0 }.filter { (1...60_000).contains($0) }.sorted()
        }

        func improves(on baseline: Site) -> Bool {
            guard times.count == RouteTrial.rounds, baseline.times.count == RouteTrial.rounds,
                  let range, let priorRange = baseline.range else { return false }
            let center = times[RouteTrial.rounds / 2]
            let prior = baseline.times[RouteTrial.rounds / 2]
            // A very uneven candidate is a poor trade even against a slow baseline.
            guard range <= max(40, center / 2) else { return false }
            return prior - center > max(20, prior / 10, range + priorRange)
        }
    }

    private let apple: Site
    private let microsoft: Site

    public init(name: String, apple: [Int?], microsoft: [Int?]) {
        self.name = name
        self.apple = Site(apple)
        self.microsoft = Site(microsoft)
        let times = (self.apple.times + self.microsoft.times).sorted()
        successes = times.count
        complete = apple.count == Self.rounds && microsoft.count == Self.rounds && times.count == Self.rounds * 2
        let middle = times.count / 2
        medianMS = times.isEmpty ? nil : (times[(times.count - 1) / 2] + times[middle] + 1) / 2
        spreadMS = [self.apple.range, self.microsoft.range].compactMap { $0 }.max()
    }

    /// Prefer complete, reliable results, then lower median plus worst site range.
    /// Ranking alone never justifies a switch.
    public static func ranked(_ trials: [RouteTrial]) -> [RouteTrial] {
        func score(_ trial: RouteTrial) -> Int {
            guard let median = trial.medianMS else { return .max }
            return median + (trial.spreadMS ?? 0)
        }
        return trials.sorted { a, b in
            if a.complete != b.complete { return a.complete }
            if a.successes != b.successes { return a.successes > b.successes }
            if score(a) != score(b) { return score(a) < score(b) }
            return a.name < b.name
        }
    }

    public static func recommendation(current: RouteTrial, alternatives: [RouteTrial]) -> RouteTrial? {
        guard current.complete else { return nil }
        return ranked(alternatives).first {
            $0.complete && !$0.name.isEmpty && $0.name != current.name &&
            $0.apple.improves(on: current.apple) && $0.microsoft.improves(on: current.microsoft)
        }
    }
}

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

        /// For three sorted observations the absolute deviations are zero and
        /// the gaps on either side of the median. MAD alone misses a lone spike.
        var stableTiming: (median: Int, mad: Int)? {
            guard times.count == 3, let range else { return nil }
            let median = times[1]
            let mad = min(median - times[0], times[2] - median)
            guard mad <= max(15, median / 5), range <= max(50, median / 2) else { return nil }
            return (median, mad)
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

    /// Latency alone cannot determine throughput. Choose one stable contender
    /// even on a latency tie. Only a measured throughput gain can keep it.
    public static func downloadCandidate(current: RouteTrial, alternatives: [RouteTrial]) -> RouteTrial? {
        guard current.complete, let a = current.apple.stableTiming, let b = current.microsoft.stableTiming
        else { return nil }
        return ranked(alternatives).first { trial in
            guard trial.complete, !trial.name.isEmpty, trial.name != current.name,
                  let x = trial.apple.stableTiming, let y = trial.microsoft.stableTiming else { return false }
            return x.median <= a.median + max(35, a.median * 15 / 100) &&
                   y.median <= b.median + max(35, b.median * 15 / 100)
        }
    }

    /// Nominate a route for a reversible trial only. Verify the actual Mac
    /// connection separately before retaining a change.
    public static func quickRecommendation(current: RouteTrial, alternatives: [RouteTrial]) -> RouteTrial? {
        guard current.complete, !current.name.isEmpty, let a = current.apple.stableTiming,
              let b = current.microsoft.stableTiming else { return nil }
        // Use the sum to avoid rounding the two-site average. Subtract the
        // typical variation from both runs before assessing a gain.
        let margin = max(40, (a.median + b.median) / 10)
        var best: (trial: RouteTrial, gain: Int, weaker: Int)?
        for trial in alternatives where trial.complete && !trial.name.isEmpty && trial.name != current.name {
            guard let x = trial.apple.stableTiming, let y = trial.microsoft.stableTiming else { continue }
            let first = a.median - x.median, second = b.median - y.median
            // A big win at one site cannot hide a real regression at the other.
            guard first >= -max(10, min(25, a.median / 20)),
                  second >= -max(10, min(25, b.median / 20)) else { continue }
            let gain = first + second - (a.mad + x.mad + b.mad + y.mad)
            guard gain > margin else { continue }
            let weaker = min(first, second)
            if let prior = best {
                if gain < prior.gain { continue }
                if gain == prior.gain && weaker < prior.weaker { continue }
                if gain == prior.gain && weaker == prior.weaker && trial.name >= prior.trial.name { continue }
            }
            best = (trial, gain, weaker)
        }
        return best?.trial
    }
}

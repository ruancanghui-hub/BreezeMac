import Darwin

/// Observed use of local network interfaces, in bytes per second. This does
/// not measure spare capacity, Internet throughput or packet loss.
public struct LinkTraffic: Sendable {
    public let receivedBps: Double
    public let sentBps: Double
    public let errors: Int
    public let category: String
    public let tunnelActive: Bool
    /// Lower of the two consecutive rates, only for an unambiguous physical interface.
    private(set) var sustained: (received: Double, sent: Double)?

    public init(receivedBps: Double, sentBps: Double, errors: Int, category: String, tunnelActive: Bool) {
        self.receivedBps = receivedBps
        self.sentBps = sentBps
        self.errors = errors
        self.category = category
        self.tunnelActive = tunnelActive
    }

    struct Counters: Sendable {
        let index: UInt16
        let lastChange: Int64
        let rx, tx, inputErrors, outputErrors: UInt32

        func follows(_ old: Self) -> Bool {
            // Darwin if_data uses 32-bit counters. A reset and a wrap cannot
            // reliably be distinguished. Discard either instead of wrapping.
            index == old.index && lastChange == old.lastChange &&
            rx >= old.rx && tx >= old.tx &&
            inputErrors >= old.inputErrors && outputErrors >= old.outputErrors
        }
    }

    typealias Snapshot = [String: Counters]

    static func accepts(_ name: String, flags: UInt32) -> Bool {
        let mask = UInt32(IFF_UP | IFF_RUNNING)
        guard flags & mask == mask, flags & UInt32(IFF_LOOPBACK) == 0 else { return false }
        let prefix: String
        if name.hasPrefix("en") { prefix = "en" }
        else if name.hasPrefix("utun") { prefix = "utun" }
        else { return false }
        let suffix = name.utf8.dropFirst(prefix.utf8.count)
        return !suffix.isEmpty && suffix.allSatisfy { (48...57).contains($0) }
    }

    private static func snapshot() -> Snapshot? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return nil }
        defer { freeifaddrs(head) }
        var counters = Snapshot()
        for pointer in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let item = pointer.pointee
            guard let address = item.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK,
                  let namePointer = item.ifa_name, let data = item.ifa_data else { continue }
            let name = String(cString: namePointer)
            guard accepts(name, flags: item.ifa_flags) else { continue }
            let index = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_dl.self).pointee.sdl_index
            guard index != 0, counters[name] == nil else { return nil }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            let changed = Int64(d.ifi_lastchange.tv_sec) * 1_000_000 + Int64(d.ifi_lastchange.tv_usec)
            counters[name] = Counters(index: index, lastChange: changed, rx: d.ifi_ibytes, tx: d.ifi_obytes,
                                      inputErrors: d.ifi_ierrors, outputErrors: d.ifi_oerrors)
        }
        return counters
    }

    static func aggregate(_ first: Snapshot, _ middle: Snapshot, _ end: Snapshot,
                          firstInterval: Double, lastInterval: Double) -> LinkTraffic? {
        guard (0.8...3).contains(firstInterval), (0.8...3).contains(lastInterval) else { return nil }
        let interfaces = Set(first.keys.filter { $0.hasPrefix("en") })
        guard !interfaces.isEmpty, interfaces == Set(middle.keys.filter { $0.hasPrefix("en") }),
              interfaces == Set(end.keys.filter { $0.hasPrefix("en") }) else { return nil }
        var rx = 0.0, tx = 0.0, errors = 0
        var lower: (Double, Double)?
        for name in interfaces {
            guard let a = first[name], let b = middle[name], let c = end[name],
                  b.follows(a), c.follows(b) else { return nil }
            if interfaces.count == 1 {
                lower = (min(Double(b.rx - a.rx) / firstInterval, Double(c.rx - b.rx) / lastInterval),
                         min(Double(b.tx - a.tx) / firstInterval, Double(c.tx - b.tx) / lastInterval))
            }
            rx += Double(c.rx - a.rx)
            tx += Double(c.tx - a.tx)
            errors += Int(c.inputErrors - a.inputErrors) + Int(c.outputErrors - a.outputErrors)
        }
        // Tunnel bytes can also appear on en*. Count those bytes only once.
        let tunnel = first.contains { name, a in
            guard name.hasPrefix("utun"), let b = middle[name], let c = end[name],
                  b.follows(a), c.follows(b) else { return false }
            return c.rx > a.rx || c.tx > a.tx
        }
        let elapsed = firstInterval + lastInterval
        var result = LinkTraffic(receivedBps: rx / elapsed, sentBps: tx / elapsed,
                                 errors: errors, category: "本机网卡", tunnelActive: tunnel)
        result.sustained = lower
        return result
    }

    /// Three short reads, no packets generated or destinations collected.
    public static func measure() async -> LinkTraffic? {
        func seconds(_ elapsed: Duration) -> Double {
            let parts = elapsed.components
            return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
        guard !Task.isCancelled, let first = snapshot() else { return nil }
        let start = ContinuousClock.now
        do {
            try await Task.sleep(for: .milliseconds(1200))
            guard let middle = snapshot() else { return nil }
            let split = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(1200))
            guard let end = snapshot(), !Task.isCancelled else { return nil }
            return aggregate(first, middle, end, firstInterval: seconds(start.duration(to: split)),
                             lastInterval: seconds(split.duration(to: .now)))
        } catch { return nil }
    }
}

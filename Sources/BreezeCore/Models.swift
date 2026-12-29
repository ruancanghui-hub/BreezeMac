import Foundation

public enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
    public var id: String { rawValue }
    case cache, log, developer, attachment, trash, browser, ai
    case download, large, old, duplicate, similar, cloud, space
    case application, leftover, privacy, threat
}

public struct Candidate: Identifiable, Codable, Hashable, Sendable {
    public let url: URL
    public let kind: Kind
    public let bytes: Int64
    public let detail: String
    public let group: String?
    public let keeper: URL?
    public let suggested: Bool
    public let locked: Bool
    public let modified: Date?
    public let ownerBundleID: String?
    public let identity: FileIdentity?
    public let keeperIdentity: FileIdentity?
    /// Freshly scanned directory metadata. Never used to authorize a move without a live recheck.
    var inventoryStamp: Int? = nil
    public var id: String { kind.rawValue + ":" + url.path }
    public var name: String { url.lastPathComponent }

    /// A review filter, deliberately independent of the small Smart Care suggestion set.
    public func isInactiveBuildCache(asOf date: Date = Date()) -> Bool {
        guard kind == .developer, !locked, ownerBundleID == "com.apple.dt.Xcode",
              let modified, date.timeIntervalSince(modified) >= 30 * 86400,
              DeveloperProtection.isBuildSegment(url),
              !url.pathComponents.contains("SourcePackages") else { return false }
        return true
    }

    public init(url: URL, kind: Kind, bytes: Int64, detail: String = "",
                group: String? = nil, keeper: URL? = nil, suggested: Bool = false,
                locked: Bool = false, modified: Date? = nil, ownerBundleID: String? = nil) {
        self.url = url
        self.kind = kind
        self.bytes = max(0, bytes)
        self.detail = detail
        self.group = group
        self.keeper = keeper
        self.locked = locked
        self.suggested = suggested && !locked
        self.modified = modified
        self.ownerBundleID = ownerBundleID
        self.identity = FileIdentity(url: url)
        self.keeperIdentity = keeper.flatMap { FileIdentity(url: $0) }
    }
}

public struct ScanReport: Sendable {
    public var items: [Candidate]
    public var warnings: [String]
    public var visited: Int
    public init(items: [Candidate] = [], warnings: [String] = [], visited: Int = 0) {
        self.items = items
        self.warnings = warnings
        self.visited = visited
    }
}

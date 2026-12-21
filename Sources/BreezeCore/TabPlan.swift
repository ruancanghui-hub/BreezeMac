import CryptoKit
import Foundation

/// Only a fingerprint and display metadata are retained in a read-only scan.
public struct BrowserTab: Identifiable, Equatable, Sendable {
    public struct ID: Hashable, Sendable {
        public let window: String
        public let index: Int
    }

    public private(set) var id: ID
    public let ordinal: Int
    public let tabID: String?
    public let title: String
    public let host: String?
    public let active: Bool
    public let loading: Bool
    private let address: SHA256.Digest?
    public private(set) var duplicate = false

    public init(window: String, index: Int, ordinal: Int, tabID: String?, title: String,
                url: String, active: Bool, loading: Bool, chromeMode: String?) {
        id = ID(window: window, index: index)
        self.ordinal = ordinal
        self.tabID = tabID
        self.title = title
        self.active = active
        self.loading = loading

        let web = url.hasPrefix("https://") || url.hasPrefix("http://")
        address = web ? SHA256.hash(data: Data(url.utf8)) : nil
        if web, chromeMode == "normal", tabID?.isEmpty == false, !window.isEmpty,
           let components = URLComponents(string: url, encodingInvalidCharacters: false),
           components.user == nil, components.password == nil, let name = components.host, !name.isEmpty {
            host = name
        } else {
            host = nil
        }
    }

    public func matches(url: String) -> Bool {
        address == SHA256.hash(data: Data(url.utf8))
    }

    /// Only compare tabs from a single window. Different windows may represent
    /// different profiles, even if they have identical URLs.
    public static func markCopies(_ tabs: [BrowserTab]) -> [BrowserTab] {
        var keepers = [SHA256.Digest: Int]()
        for tab in tabs {
            guard let key = tab.address else { continue }
            if keepers[key] == nil || tab.active { keepers[key] = tab.id.index }
        }
        return tabs.map { tab in
            var output = tab
            if let key = tab.address { output.duplicate = keepers[key] != tab.id.index }
            return output
        }
    }

    public enum Action: Sendable {
        case merge, shelve
    }

    public func eligible(for action: Action) -> Bool {
        guard !active, !loading, address != nil else { return false }
        return action == .merge ? duplicate : host != nil
    }

    public func canClose(for action: Action, expected: [BrowserTab], current: [BrowserTab]) -> Bool {
        guard eligible(for: action), current == expected, current.contains(self) else { return false }
        if action == .merge {
            return current.contains { !$0.duplicate && $0.address == address && $0.id.window == id.window }
        }
        return true
    }

    /// Shelving can remove the first copy. Recompute which one is retained
    /// before comparing the next browser response to the expected tab list.
    public func remaining(in window: [BrowserTab]) -> [BrowserTab] {
        var tabs = window.filter { $0.id != id }
        for index in tabs.indices {
            tabs[index].id = ID(window: id.window, index: index + 1)
        }
        return Self.markCopies(tabs)
    }
}

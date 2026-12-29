import CoreFoundation
import Darwin
import Foundation

/// Only the declared launch rules. A plist cannot tell us whether a job is enabled or consuming resources.
public struct BackgroundEntry: Identifiable, Equatable, Sendable {
    public enum KeepAlive: Sendable { case always, conditional, none }

    public let id: URL
    public let label: String
    public let scope: String
    public var isAgent: Bool { id.deletingLastPathComponent().lastPathComponent == "LaunchAgents" }
    public let keepAlive: KeepAlive
    public let runAtLoad: Bool
    public let interval: Int?

    init?(id: URL, scope: String, data: Data) {
        // The label can be matched against a running job. Never truncate or normalize its identity.
        guard let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = values["Label"] as? String, !label.isEmpty, label.count <= 250,
              label == label.trimmingCharacters(in: .whitespacesAndNewlines),
              label.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }

        // NSNumber bridges integer 1 to true. Accept only plist booleans for these flags.
        func flag(_ key: String) -> Bool? {
            guard let value = values[key] else { return false }
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }

        if let conditions = values["KeepAlive"] as? [String: Any], !conditions.isEmpty {
            keepAlive = .conditional
        } else if let always = flag("KeepAlive") {
            keepAlive = always ? .always : .none
        } else { return nil }
        guard let runAtLoad = flag("RunAtLoad") else { return nil }
        if let value = values["StartInterval"] {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
                  !CFNumberIsFloatType(number), let seconds = number as? Int, seconds > 0 else { return nil }
            interval = seconds
        } else { interval = nil }

        self.id = id
        self.label = label
        self.scope = scope
        self.runAtLoad = runAtLoad
    }

    fileprivate var priority: Int {
        if keepAlive == .always { return 0 }
        if keepAlive == .conditional { return 1 }
        if interval != nil { return 2 }
        return runAtLoad ? 3 : 4
    }
}

public struct StartupProfile: Equatable, Sendable {
    public let items: [BackgroundEntry]
    public let unreadable: Int
    public var total: Int { items.count }

    // Rules may overlap. Count each declaration without duplicating the file in the list.
    public var persistentCount: Int { items.filter { $0.keepAlive == .always }.count }
    public var conditionalCount: Int { items.filter { $0.keepAlive == .conditional }.count }
    public var periodicCount: Int { items.filter { $0.interval != nil }.count }

    public static func inspect() -> Self {
        inspect(home: FileManager.default.homeDirectoryForCurrentUser, library: URL(fileURLWithPath: "/Library"))
    }

    static func inspect(home: URL, library: URL) -> Self {
        let user = DiagnosticScope(home: home, excluding: [])
        let shared = DiagnosticScope(home: library, excluding: [])
        let roots = [
            (user, "Library/LaunchAgents", "当前用户"),
            (shared, "LaunchAgents", "所有用户"),
            (shared, "LaunchDaemons", "系统服务")
        ]
        var items = [BackgroundEntry]()
        var unreadable = 0
        for (scope, path, title) in roots {
            let root = scope.home.appendingPathComponent(path, isDirectory: true)
            guard let names = scope.names(path) else {
                var info = stat()
                if lstat(root.path, &info) == 0 || errno != ENOENT { unreadable += 1 }
                continue
            }
            for name in names where name.hasSuffix(".plist") {
                let file = root.appendingPathComponent(name, isDirectory: false)
                guard let data = scope.metadata(path + "/" + name, maximum: 1_048_576),
                      let item = BackgroundEntry(id: file, scope: title, data: data)
                else { unreadable += 1; continue }
                items.append(item)
            }
        }
        items.sort {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            if $0.interval != $1.interval { return ($0.interval ?? .max) < ($1.interval ?? .max) }
            return $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
        return Self(items: items, unreadable: unreadable)
    }
}

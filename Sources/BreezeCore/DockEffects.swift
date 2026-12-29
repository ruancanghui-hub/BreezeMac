import CoreFoundation
import Foundation

/// Only a confirmed change can write a preference. The Dock is never restarted.
public struct DockEffects {
    public struct Preview: Equatable, Sendable {
        fileprivate let edits: [Change]
        fileprivate let backup: [Change]
        public let note: String

        public var canApply: Bool { backup.isEmpty && !edits.isEmpty }
        public var canRestore: Bool { !backup.isEmpty }
        public var changes: [String] { canApply ? edits.map { $0.key.action } : [] }
        public var restoreChanges: [String] {
            guard canRestore else { return [] }
            return edits.isEmpty ? ["仅清除轻风的恢复记录"] : edits.map { $0.restoration }
        }
    }

    public struct Outcome: Equatable, Sendable {
        public let success: Bool
        public let changed: Int
        public let message: String
    }

    private static let lock = NSLock()

    public static func preview() -> Preview {
        lock.withLock { DockEffects(storage: Preferences()).read() }
    }

    public static func apply(_ preview: Preview) -> Outcome {
        lock.withLock { DockEffects(storage: Preferences()).perform(preview, restoring: false) }
    }

    public static func restore(_ preview: Preview) -> Outcome {
        lock.withLock { DockEffects(storage: Preferences()).perform(preview, restoring: true) }
    }

    enum Key: String, Codable, CaseIterable, Sendable {
        case launchanim, mineffect, magnification

        var action: String {
            switch self {
            case .launchanim: return "关闭应用启动弹跳"
            case .mineffect: return "最小化窗口改用缩放效果"
            case .magnification: return "关闭程序坞图标放大"
            }
        }

        fileprivate var target: Value { self == .mineffect ? .scale : .off }

        fileprivate func eligible(_ value: Value) -> Bool {
            switch self {
            case .launchanim: return value == .on || value == .unset
            case .mineffect: return value == .genie || value == .unset
            case .magnification: return value == .on
            }
        }
    }

    fileprivate enum Value: String, Codable, Sendable {
        case unset, on, off, genie, scale

        var object: AnyObject? {
            switch self {
            case .unset: return nil
            case .on, .off: return NSNumber(value: self == .on)
            case .genie, .scale: return rawValue as NSString
            }
        }
    }

    fileprivate struct Change: Equatable, Codable, Sendable {
        let key: Key
        let original: Value

        var restoration: String {
            switch key {
            case .launchanim: return original == .unset ? "启动弹跳恢复系统默认" : "开启应用启动弹跳"
            case .mineffect: return original == .unset ? "最小化效果恢复系统默认" : "恢复神奇效果"
            case .magnification: return "开启程序坞图标放大"
            }
        }
    }

    // nil identifies the single private journal key in the app's own domain.
    protocol Storage {
        func blocked(_ key: Key?) -> Bool
        func value(_ key: Key?) -> AnyObject?
        func set(_ value: AnyObject?, for key: Key?) -> Bool
    }

    private struct Preferences: Storage {
        private func location(_ key: Key?) -> (CFString, CFString) {
            guard let key else { return ("dockEffectsBackup.v1" as CFString, kCFPreferencesCurrentApplication) }
            return (key.rawValue as CFString, "com.apple.dock" as CFString)
        }

        func blocked(_ key: Key?) -> Bool {
            let (name, domain) = location(key)
            return CFPreferencesAppValueIsForced(name, domain) ||
                CFPreferencesCopyValue(name, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) != nil
        }

        func value(_ key: Key?) -> AnyObject? {
            let (name, domain) = location(key)
            return CFPreferencesCopyValue(name, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }

        func set(_ value: AnyObject?, for key: Key?) -> Bool {
            let (name, domain) = location(key)
            CFPreferencesSetValue(name, value, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            return CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
    }

    let storage: any Storage

    private func current(_ key: Key) -> Value? {
        guard !storage.blocked(key) else { return nil }
        guard let object = storage.value(key) else { return .unset }
        if key == .mineffect {
            guard let string = object as? String, string == "scale" || string == "genie" else { return nil }
            return Value(rawValue: string)
        }
        guard let number = object as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue ? .on : .off
    }

    /// Reject a malformed or foreign record before using any of it for recovery.
    private func journal() -> [Change]? {
        guard !storage.blocked(nil) else { return nil }
        guard let object = storage.value(nil) else { return [] }
        guard let data = object as? Data, data.count <= 4096,
              let records = try? PropertyListDecoder().decode([Change].self, from: data),
              !records.isEmpty, Set(records.map(\.key)).count == records.count,
              records.allSatisfy({ $0.key.eligible($0.original) }) else { return nil }
        return records
    }

    private func save(_ records: [Change], replacing previous: [Change]) -> Bool {
        guard journal() == previous, let data = try? PropertyListEncoder().encode(records) else { return false }
        return storage.set(records.isEmpty ? nil : data as NSData, for: nil) && journal() == records
    }

    func read() -> Preview {
        guard let backup = journal() else {
            return Preview(edits: [], backup: [], note: "恢复记录不可用，已暂停更改。")
        }
        if !backup.isEmpty {
            let edits = backup.filter { current($0.key) == $0.key.target }
            let skipped = backup.count - edits.count
            let note = skipped == 0 ? "已保存原始设置，可恢复。" :
                "有 \(skipped) 项已变更或受限制。恢复时将保留其现值，并清除本次恢复记录。"
            return Preview(edits: edits, backup: backup, note: note)
        }
        var edits = [Change]()
        var skipped = 0
        for key in Key.allCases {
            guard let value = current(key) else { skipped += 1; continue }
            if key.eligible(value) { edits.append(Change(key: key, original: value)) }
        }
        let note = skipped > 0 ? "已跳过 \(skipped) 项受管理或无法识别的设置。" :
            edits.isEmpty ? "当前动效已精简。" : "更改前会保存原始设置，方便恢复。"
        return Preview(edits: edits, backup: [], note: note)
    }

    func perform(_ preview: Preview, restoring: Bool) -> Outcome {
        var changed = 0
        func failure(_ reason: String) -> Outcome {
            Outcome(success: false, changed: changed, message: "\(reason) 已核实更改 \(changed) 项，请重新检查。")
        }
        guard (restoring ? preview.canRestore : preview.canApply), read() == preview else {
            return failure("设置已变化或操作不可用。")
        }
        var records = preview.backup
        for edit in preview.edits {
            let from = restoring ? edit.key.target : edit.original
            let to = restoring ? edit.original : edit.key.target
            // Journal only the key about to be written, never unattempted changes.
            if !restoring {
                guard current(edit.key) == from, save(records + [edit], replacing: records) else {
                    return failure("无法确认原始设置或保存恢复记录。")
                }
                records.append(edit)
            }
            guard journal() == records, current(edit.key) == from else {
                // A different writer may have set the target while the backup was being saved.
                // This operation must not later offer to undo that writer's change.
                if !restoring { _ = save(Array(records.dropLast()), replacing: records) }
                return failure("设置已变化，已停止。")
            }
            let saved = storage.set(to.object, for: edit.key)
            let verified = current(edit.key)
            guard saved, verified == to else {
                // Do not later undo someone else's change if this write had no effect.
                if !restoring && verified == from {
                    guard save(Array(records.dropLast()), replacing: records) else {
                        return failure("写入未生效，无法更新恢复记录。")
                    }
                    return failure("程序坞设置未生效。")
                }
                return failure("无法核实程序坞设置，已保留恢复记录。")
            }
            changed += 1
            if restoring {
                let remaining = records.filter { $0 != edit }
                guard save(remaining, replacing: records) else { return failure("未能更新恢复记录。") }
                records = remaining
            }
        }
        if restoring && !records.isEmpty && !save([], replacing: records) { return failure("未能清除恢复记录。") }
        let message = changed == 0 ? "已清除恢复记录，未改动程序坞。" :
            (restoring ? "已恢复" : "已精简") + " \(changed) 项程序坞动效。"
        return Outcome(success: true, changed: changed, message: message)
    }
}

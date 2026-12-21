import AppKit
import OSAKit

struct MailContact: Identifiable, Sendable {
    let id: String
    var name: String
    var count: Int
    var bytes: Int64
    var latest: Date
    var mailKey: Int
    var originalSender: String
}

struct MailSample: Sendable {
    let pid: pid_t
    let contacts: [MailContact]
    let checked: Int
    let skipped: Int
}

enum MailIssue: Error {
    case unavailable, permission, changed, timeout, failed
    var message: String {
        switch self {
        case .unavailable: return "请先在 Mac 上启动「邮件」并打开收件箱，再读取。"
        case .permission: return "未获自动化授权，请在「隐私与安全性 → 自动化」中允许本应用控制「邮件」。"
        case .changed: return "邮件列表可能已更改，请重新读取后再试。"
        case .timeout: return "「邮件」响应超时，请等待同步完成后重试。"
        case .failed: return "暂时无法读取或定位，请确认「邮件」已登录并能正常显示收件箱。"
        }
    }
}

/// Uses fixed handlers. Sender strings and IDs are passed as typed arguments,
/// never interpreted as script, file paths or remote content.
enum MailHeaders {
    private static let source = """
    on inboxsample()
        if application "/System/Applications/Mail.app" is not running then error number -600
        with timeout of 40 seconds
            tell application "/System/Applications/Mail.app"
                set n to count messages of inbox
                if n = 0 then return {}
                set lo to 1
                set hi to n
                if n > 300 then
                    if (date received of message 1 of inbox) < (date received of message n of inbox) then
                        set lo to n - 299
                    else
                        set hi to 300
                    end if
                end if
                set identities to get id of messages lo thru hi of inbox
                set sources to get sender of messages lo thru hi of inbox
                set sizes to get message size of messages lo thru hi of inbox
                set arrivals to get date received of messages lo thru hi of inbox
                if identities is not equal to (get id of messages lo thru hi of inbox) then error number -1728
                return {identities, sources, sizes, arrivals}
            end tell
        end timeout
    end inboxsample

    on revealmessage(localkey, sourcecheck)
        if application "/System/Applications/Mail.app" is not running then error number -600
        with timeout of 20 seconds
            tell application "/System/Applications/Mail.app"
                set targetMessage to «class mssg» id localkey of inbox
                if (sender of targetMessage) is not sourcecheck then error number -1728
                if (count of message viewers) = 0 then make new message viewer
                set selected mailboxes of message viewer 1 to {inbox}
                set selected messages of message viewer 1 to {targetMessage}
                activate
            end tell
        end timeout
    end revealmessage
    """

    static func read() throws -> MailSample {
        let process = try mailPID()
        let response = try run("inboxsample", arguments: [], pid: process)
        if response.numberOfItems == 0 { return MailSample(pid: process, contacts: [], checked: 0, skipped: 0) }
        guard response.numberOfItems == 4,
              let ids = response.atIndex(1), let senders = response.atIndex(2),
              let sizes = response.atIndex(3), let dates = response.atIndex(4),
              (1...300).contains(ids.numberOfItems),
              [senders, sizes, dates].allSatisfy({ $0.numberOfItems == ids.numberOfItems }) else { throw MailIssue.changed }
        var groups = [String: MailContact]()
        var skipped = 0
        for index in 1...ids.numberOfItems {
            try Task.checkCancellation()
            guard let key = ids.atIndex(index)?.int32Value, key > 0,
                  let raw = senders.atIndex(index)?.stringValue, !raw.isEmpty,
                  let size = sizes.atIndex(index)?.int32Value, size >= 0,
                  let date = dates.atIndex(index)?.dateValue else { skipped += 1; continue }
            let keyString = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = keyString.split(separator: "<", maxSplits: 1, omittingEmptySubsequences: false)
            let contact = parts.last.map(String.init) ?? keyString
            let id = contact.trimmingCharacters(in: CharacterSet(charactersIn: ">").union(.whitespacesAndNewlines)).lowercased()
            guard !id.isEmpty else { skipped += 1; continue }
            let display = parts.count == 2 ? String(parts[0]).trimmingCharacters(in: CharacterSet(charactersIn: "\" ").union(.whitespacesAndNewlines)) : id
            var item = groups[id] ?? MailContact(id: id, name: display.isEmpty ? id : display, count: 0, bytes: 0,
                                                 latest: date, mailKey: Int(key), originalSender: raw)
            item.count += 1
            item.bytes += Int64(size)
            if item.latest < date {
                item.latest = date
                item.mailKey = Int(key)
                item.originalSender = raw
            }
            groups[id] = item
        }
        return MailSample(pid: process, contacts: Array(groups.values), checked: ids.numberOfItems, skipped: skipped)
    }

    static func reveal(_ contact: MailContact, pid: pid_t) throws {
        _ = try run("revealmessage", arguments: [NSNumber(value: contact.mailKey), contact.originalSender], pid: pid)
    }

    private static func mailPID() throws -> pid_t {
        guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").first(where: {
            !$0.isTerminated && $0.bundleURL?.path == "/System/Applications/Mail.app"
        }) else { throw MailIssue.unavailable }
        return process.processIdentifier
    }
    
    private static func run(_ handler: String, arguments: [Any], pid: pid_t) throws -> NSAppleEventDescriptor {
        try Task.checkCancellation()
        guard try mailPID() == pid else { throw MailIssue.changed }
        guard let language = OSALanguage(forName: "AppleScript") else { throw MailIssue.failed }
        let instance = OSALanguageInstance(language: language)
        let script = OSAScript(source: source, from: nil, languageInstance: instance, using: [])
        var issue: NSDictionary?
        guard let result = script.executeHandler(withName: handler, arguments: arguments, error: &issue) else {
            let code = (issue?[OSAScriptErrorNumber] as? NSNumber)?.intValue
            switch code {
            case -1743, -1744, -10004: throw MailIssue.permission
            case -600, -609: throw MailIssue.unavailable
            case -1728, -1719: throw MailIssue.changed
            case -1712: throw MailIssue.timeout
            default: throw MailIssue.failed
            }
        }
        try Task.checkCancellation()
        return result
    }
}

import AppKit
import BreezeCore

enum TabBrowser: String, CaseIterable, Sendable {
    case safari = "Safari"
    case chrome = "Google Chrome"
    var bundle: String { self == .safari ? "com.apple.Safari" : "com.google.Chrome" }
}

enum BrowserProblem: Error, Sendable {
    case unavailable, denied, changed, timedOut, unreadable, missingWindow

    var message: String {
        switch self {
        case .missingWindow: "原来的 Chrome 普通窗口已关闭或变更，无法自动恢复。可查看网址并手动打开。"
        case .unavailable: "请先打开所选浏览器，再读取标签页。"
        case .denied: "未获自动化权限。请在系统设置中允许本应用控制所选浏览器。"
        case .changed: "窗口或标签页已发生变化，已停止处理。请重新读取并核对。"
        case .timedOut: "浏览器响应超时。请检查浏览器是否有等待确认的对话框。"
        case .unreadable: "无法读取此窗口。请确认浏览器版本支持自动化，然后重试。"
        }
    }
}

struct BrowserSnapshot: Sendable {
    let pid: pid_t
    let launchDate: Date?
    let tabs: [BrowserTab]
}

struct StashedTab: Identifiable, Sendable {
    let id = UUID()
    let tab: BrowserTab
    let pid: pid_t
    let launchDate: Date
    let url: String
}

struct BrowserUpdate: Sendable {
    var snapshot: BrowserSnapshot?
    var stashed: [StashedTab] = []
    var sent = 0
    var problem: BrowserProblem?
}

/// Query the exact running PID via the browsers' scripting dictionaries.
/// No shell, script interpolation, JavaScript, page content or history access.
struct BrowserEvents {
    private typealias Event = NSAppleEventDescriptor
    private let browser: TabBrowser
    private let pid: pid_t
    private let launchDate: Date?
    private let target: Event

    init(_ browser: TabBrowser, expectedPID: pid_t? = nil) throws {
        guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundle)
            .first(where: { !$0.isTerminated && (expectedPID == nil || $0.processIdentifier == expectedPID) })
        else { throw BrowserProblem.unavailable }
        self.browser = browser
        pid = process.processIdentifier
        launchDate = process.launchDate
        target = Event(processIdentifier: pid)
    }

    private func code(_ value: StaticString) -> UInt32 {
        value.withUTF8Buffer { $0.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } }
    }

    private func specifier(_ kind: StaticString, form: StaticString, value: Event, in container: Event?) throws -> Event {
        let record = Event.record()
        record.setDescriptor(Event(typeCode: code(kind)), forKeyword: code("want"))
        record.setDescriptor(Event(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(value, forKeyword: code("seld"))
        record.setDescriptor(container ?? Event.null(), forKeyword: code("from"))
        guard let result = record.coerce(toDescriptorType: code("obj ")) else { throw BrowserProblem.unreadable }
        return result
    }

    private func all(_ kind: StaticString, in parent: Event? = nil) throws -> Event {
        var ordinal = code("all ")
        guard let value = Event(descriptorType: code("abso"), bytes: &ordinal, length: 4)
        else { throw BrowserProblem.unreadable }
        return try specifier(kind, form: "indx", value: value, in: parent)
    }

    private func property(_ key: StaticString, of parent: Event) throws -> Event {
        try specifier("prop", form: "prop", value: Event(typeCode: code(key)), in: parent)
    }

    private func failure(_ number: Int) -> BrowserProblem {
        switch number {
        case -1743, -1744, -10004: .denied
        case -600, -609: .unavailable
        case -1712: .timedOut
        case -1728, -1719: .changed
        default: .unreadable
        }
    }

    private func send(_ operation: StaticString, to object: Event) throws -> Event {
        let request = Event(eventClass: code("core"), eventID: code(operation), targetDescriptor: target,
                            returnID: -1, transactionID: 0)
        request.setParam(object, forKeyword: code("----"))
        return try send(request)
    }

    private func send(_ request: Event) throws -> Event {
        try Task.checkCancellation()
        guard let process = NSRunningApplication(processIdentifier: pid), !process.isTerminated,
              process.bundleIdentifier == browser.bundle, process.launchDate == launchDate else {
            throw BrowserProblem.unavailable
        }
        let reply: Event
        do {
            reply = try request.sendEvent(options: [.waitForReply, .canInteract, .dontRecord], timeout: 30)
        } catch { throw failure((error as NSError).code) }
        if let status = reply.paramDescriptor(forKeyword: code("errn"))?.int32Value, status != 0 {
            throw failure(Int(status))
        }
        return reply.paramDescriptor(forKeyword: code("----")) ?? Event.null()
    }

    private func values(_ key: StaticString, of parent: Event) throws -> [Event] {
        let list = try send("getd", to: property(key, of: parent))
        guard list.descriptorType == code("list") else { throw BrowserProblem.unreadable }
        return try (0..<list.numberOfItems).map { index in
            guard let item = list.atIndex(index + 1) else { throw BrowserProblem.changed }
            return item
        }
    }

    private func loadingFlag(_ value: Event) throws -> Bool {
        switch value.descriptorType {
        case code("bool"): return value.booleanValue
        case code("true"): return true
        case code("fals"): return false
        case code("long") where value.int32Value == 0 || value.int32Value == 1:
            return value.int32Value == 1
        default: throw BrowserProblem.changed
        }
    }

    private func windows() throws -> [Event] {
        try values("ID  ", of: all("cwin"))
    }

    private func windowTabs(_ windowID: Event, ordinal: Int) throws -> [BrowserTab] {
        guard let id = windowID.stringValue else { throw BrowserProblem.unreadable }
        let window = try specifier("cwin", form: "ID  ", value: windowID, in: nil)
        var chromeMode: String?
        if browser == .chrome {
            // Fail closed: do not ask for titles or URLs from unknown/private windows.
            chromeMode = try send("getd", to: property("mode", of: window)).stringValue
            guard chromeMode == "normal" else { return [] }
        }
        let tabs = try all(browser == .chrome ? "CrTb" : "bTab", in: window)
        let ids = browser == .chrome ? try values("ID  ", of: tabs) : []
        let links = try values(browser == .chrome ? "URL " : "pURL", of: tabs)
        guard !links.isEmpty else { return [] }
        let titles = try values("pnam", of: tabs)
        let current = browser == .chrome
            ? try property("acTI", of: window) : try property("pidx", of: property("cTab", of: window))
        let active = Int(try send("getd", to: current).int32Value)
        let loading = browser == .chrome ? try values("ldng", of: tabs).map(loadingFlag) : []
        if browser == .chrome {
            let keys = try values("ID  ", of: tabs).compactMap(\.stringValue)
            guard keys.count == links.count, keys == ids.compactMap(\.stringValue),
                  Set(keys).count == keys.count, !keys.contains("") else {
                throw BrowserProblem.changed
            }
        }
        guard titles.count == links.count, (1...links.count).contains(active),
              browser == .safari || (ids.count == links.count && loading.count == links.count)
        else { throw BrowserProblem.changed }
        return BrowserTab.markCopies(links.indices.map { index in
            BrowserTab(window: id, index: index + 1, ordinal: ordinal,
                       tabID: ids.isEmpty ? nil : ids[index].stringValue,
                       title: titles[index].stringValue ?? "", url: links[index].stringValue ?? "",
                       active: index + 1 == active, loading: !loading.isEmpty && loading[index],
                       chromeMode: launchDate == nil ? nil : chromeMode)
        })
    }

    private func read() throws -> BrowserSnapshot {
        var items = [BrowserTab]()
        for (index, window) in try windows().enumerated() {
            items += try windowTabs(window, ordinal: index + 1)
        }
        return BrowserSnapshot(pid: pid, launchDate: launchDate, tabs: items)
    }

    static func update(_ browser: TabBrowser, snapshot: BrowserSnapshot?, ids: Set<BrowserTab.ID>,
                       action: BrowserTab.Action) -> BrowserUpdate {
        var result = BrowserUpdate()
        do {
            let events = try BrowserEvents(browser, expectedPID: snapshot?.pid)
            if !ids.isEmpty {
                guard let snapshot else { throw BrowserProblem.changed }
                try events.close(ids, in: snapshot, action: action, result: &result)
            }
            result.snapshot = try events.read()
        } catch {
            // Never discard earlier URLs when a later tab changes or the reread fails.
            result.problem = error as? BrowserProblem ?? .unreadable
        }
        return result
    }

    /// Reverse order preserves the indices of any lower-numbered pending tabs.
    private func close(_ ids: Set<BrowserTab.ID>, in snapshot: BrowserSnapshot,
                       action: BrowserTab.Action, result: inout BrowserUpdate) throws {
        guard pid == snapshot.pid, launchDate == snapshot.launchDate,
              action != .shelve || (browser == .chrome && launchDate != nil),
              snapshot.tabs.filter({ ids.contains($0.id) && $0.eligible(for: action) }).count == ids.count
        else { throw BrowserProblem.changed }
        let windowsByID = try windows()
        for (id, tabs) in Dictionary(grouping: snapshot.tabs, by: { $0.id.window }) {
            let selected = tabs.filter { ids.contains($0.id) }
            guard !selected.isEmpty else { continue }
            guard let windowID = windowsByID.first(where: { $0.stringValue == id }) else { throw BrowserProblem.changed }
            let window = try specifier("cwin", form: "ID  ", value: windowID, in: nil)
            var expected = tabs
            for item in selected.reversed() {
                let current = try windowTabs(windowID, ordinal: item.ordinal)
                guard item.canClose(for: action, expected: expected, current: current) else {
                    throw BrowserProblem.changed
                }
                let tab: Event
                if browser == .chrome {
                    let indexed = try specifier("CrTb", form: "indx", value: Event(int32: Int32(item.id.index)), in: window)
                    let key = try send("getd", to: property("ID  ", of: indexed))
                    guard let tag = item.tabID, key.stringValue == tag else { throw BrowserProblem.changed }
                    tab = try specifier("CrTb", form: "ID  ", value: key, in: window)
                    let loading = try send("getd", to: property("ldng", of: tab))
                    guard try !loadingFlag(loading),
                          try send("getd", to: property("pnam", of: tab)).stringValue == item.title,
                          try send("getd", to: property("ID  ", of: property("acTa", of: window))).stringValue
                            == current.first(where: { $0.active })?.tabID else { throw BrowserProblem.changed }
                } else {
                    tab = try specifier("bTab", form: "indx", value: Event(int32: Int32(item.id.index)), in: window)
                }
                let address = try send("getd", to: property(browser == .chrome ? "URL " : "pURL", of: tab))
                guard let page = address.stringValue, item.matches(url: page) else { throw BrowserProblem.changed }
                // A timeout may occur after Chrome accepted the close. Keep the
                // validated address even if the response never arrives.
                if action == .shelve, let launchDate {
                    result.stashed.append(StashedTab(tab: item, pid: pid, launchDate: launchDate, url: page))
                }
                _ = try send("clos", to: tab)
                result.sent += 1
                expected = item.remaining(in: expected)
            }
        }
    }

    /// Send a structured make-tab event only to the same Chrome process and
    /// original regular window. Never fall back to a default browser/profile.
    static func restore(_ saved: StashedTab) throws {
        let events: BrowserEvents
        do {
            events = try BrowserEvents(.chrome, expectedPID: saved.pid)
        } catch {
            throw BrowserProblem.missingWindow
        }
        try events.openInOriginalWindow(saved)
    }

    private func openInOriginalWindow(_ saved: StashedTab) throws {
        guard launchDate == saved.launchDate, saved.tab.eligible(for: .shelve), saved.tab.matches(url: saved.url),
              let windowID = try windows().first(where: { $0.stringValue == saved.tab.id.window }) else {
            throw BrowserProblem.missingWindow
        }
        let window = try specifier("cwin", form: "ID  ", value: windowID, in: nil)
        guard try send("getd", to: property("mode", of: window)).stringValue == "normal" else {
            throw BrowserProblem.missingWindow
        }

        let location = Event.record()
        location.setDescriptor(window, forKeyword: code("kobj"))
        location.setDescriptor(Event(enumCode: code("end ")), forKeyword: code("kpos"))
        guard let insertion = location.coerce(toDescriptorType: code("insl")) else { throw BrowserProblem.unreadable }
        let properties = Event.record()
        properties.setDescriptor(Event(string: saved.url), forKeyword: code("URL "))
        let request = Event(eventClass: code("core"), eventID: code("crel"), targetDescriptor: target,
                            returnID: -1, transactionID: 0)
        request.setParam(Event(typeCode: code("CrTb")), forKeyword: code("kocl"))
        request.setParam(insertion, forKeyword: code("insh"))
        request.setParam(properties, forKeyword: code("prdt"))
        guard try send(request).descriptorType == code("obj ") else { throw BrowserProblem.unreadable }
    }
}

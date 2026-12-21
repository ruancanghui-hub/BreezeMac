import AppKit
import CryptoKit

enum TabBrowser: String, CaseIterable, Sendable {
    case safari = "Safari"
    case chrome = "Google Chrome"
    var bundle: String { self == .safari ? "com.apple.Safari" : "com.google.Chrome" }
}

struct BrowserTab: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Sendable {
        let window: String
        let index: Int
    }
    var id: ID
    let ordinal: Int
    let tabID: String?
    let title: String
    let address: SHA256.Digest?
    let active: Bool
    let loading: Bool
    var duplicate = false
    var selectable: Bool { duplicate && !active && !loading && address != nil }

    // Treat a window as a separate browsing context. Identical URLs in
    // different profiles or private windows need not represent the same page.
    static func markCopies(_ tabs: [BrowserTab]) -> [BrowserTab] {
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
}

enum BrowserProblem: Error, Sendable {
    case unavailable, denied, changed, timedOut, unreadable

    var message: String {
        switch self {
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
    let tabs: [BrowserTab]
}

/// Query the exact running PID via the browsers' scripting dictionaries.
/// No shell, script interpolation, JavaScript, page content or history access.
struct BrowserEvents {
    private typealias Event = NSAppleEventDescriptor
    private let browser: TabBrowser
    private let pid: pid_t
    private let target: Event

    init(_ browser: TabBrowser, expectedPID: pid_t? = nil) throws {
        guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundle)
            .first(where: { !$0.isTerminated && (expectedPID == nil || $0.processIdentifier == expectedPID) })
        else { throw BrowserProblem.unavailable }
        self.browser = browser
        pid = process.processIdentifier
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
        try Task.checkCancellation()
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == browser.bundle else {
            throw BrowserProblem.unavailable
        }
        let request = Event(eventClass: code("core"), eventID: code(operation), targetDescriptor: target,
                            returnID: -1, transactionID: 0)
        request.setParam(object, forKeyword: code("----"))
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

    private func windows() throws -> [Event] {
        try values("ID  ", of: all("cwin"))
    }

    private func windowTabs(_ windowID: Event, ordinal: Int) throws -> [BrowserTab] {
        guard let id = windowID.stringValue else { throw BrowserProblem.unreadable }
        let window = try specifier("cwin", form: "ID  ", value: windowID, in: nil)
        if browser == .chrome, try send("getd", to: property("mode", of: window)).stringValue != "normal" {
            return []
        }
        let tabs = try all(browser == .chrome ? "CrTb" : "bTab", in: window)
        let links = try values(browser == .chrome ? "URL " : "pURL", of: tabs)
        guard !links.isEmpty else { return [] }
        let titles = try values("pnam", of: tabs)
        let current = browser == .chrome
            ? try property("acTI", of: window) : try property("pidx", of: property("cTab", of: window))
        let active = Int(try send("getd", to: current).int32Value)
        let ids = browser == .chrome ? try values("ID  ", of: tabs) : []
        let loading = browser == .chrome ? try values("ldng", of: tabs) : []
        guard titles.count == links.count, (1...links.count).contains(active),
              browser == .safari || (ids.count == links.count && loading.count == links.count)
        else { throw BrowserProblem.changed }
        return BrowserTab.markCopies(links.indices.map { index in
            let address = links[index].stringValue ?? ""
            let web = address.hasPrefix("https://") || address.hasPrefix("http://")
            return BrowserTab(id: .init(window: id, index: index + 1), ordinal: ordinal,
                              tabID: ids.isEmpty ? nil : ids[index].stringValue,
                              title: titles[index].stringValue ?? "",
                              address: web ? SHA256.hash(data: Data(address.utf8)) : nil,
                              active: index + 1 == active, loading: !loading.isEmpty && loading[index].booleanValue)
        })
    }

    func read() throws -> BrowserSnapshot {
        var items = [BrowserTab]()
        for (index, window) in try windows().enumerated() {
            items += try windowTabs(window, ordinal: index + 1)
        }
        return BrowserSnapshot(pid: pid, tabs: items)
    }

    /// Stop rather than retry when a page, its keeper or the window changes.
    /// Reverse order preserves the indices of any lower-numbered pending tabs.
    func close(_ ids: Set<BrowserTab.ID>, in snapshot: BrowserSnapshot) throws -> Int {
        guard pid == snapshot.pid else { throw BrowserProblem.changed }
        var count = 0
        let windowsByID = try windows()
        for (id, tabs) in Dictionary(grouping: snapshot.tabs, by: { $0.id.window }) {
            let selected = tabs.filter { ids.contains($0.id) && $0.selectable }
            guard !selected.isEmpty else { continue }
            guard let windowID = windowsByID.first(where: { $0.stringValue == id }) else { throw BrowserProblem.changed }
            let window = try specifier("cwin", form: "ID  ", value: windowID, in: nil)
            var expected = tabs
            for copy in selected.reversed() {
                let current = try windowTabs(windowID, ordinal: copy.ordinal)
                guard current == expected,
                      current.contains(where: { !$0.duplicate && $0.address == copy.address }) else {
                    throw BrowserProblem.changed
                }
                let tab: Event
                if browser == .chrome {
                    let indexed = try specifier("CrTb", form: "indx", value: Event(int32: Int32(copy.id.index)), in: window)
                    let key = try send("getd", to: property("ID  ", of: indexed))
                    guard let tag = copy.tabID, key.stringValue == tag else { throw BrowserProblem.changed }
                    tab = try specifier("CrTb", form: "ID  ", value: key, in: window)
                } else {
                    tab = try specifier("bTab", form: "indx", value: Event(int32: Int32(copy.id.index)), in: window)
                }
                let address = try send("getd", to: property(browser == .chrome ? "URL " : "pURL", of: tab))
                guard let page = address.stringValue, SHA256.hash(data: Data(page.utf8)) == copy.address else {
                    throw BrowserProblem.changed
                }
                _ = try send("clos", to: tab)
                count += 1
                expected.removeAll { $0.id == copy.id }
                for index in expected.indices {
                    expected[index].id = .init(window: id, index: index + 1)
                }
            }
        }
        return count
    }
}

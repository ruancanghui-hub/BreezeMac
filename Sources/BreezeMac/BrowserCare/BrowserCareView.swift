import BreezeCore
import SwiftUI

/// Session-only storage. No file, preferences, history, or clipboard writes.
@MainActor
private final class TabShelf: ObservableObject {
    static let shared = TabShelf()
    @Published var items: [StashedTab] = []
    @Published var stashing = false
}

@MainActor
struct BrowserCareView: View {
    static var isStashing: Bool { TabShelf.shared.stashing }
    static var hasStashedTabs: Bool { TabShelf.shared.stashing || !TabShelf.shared.items.isEmpty }

    private enum Mode { case duplicates, stash, saved }
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var shelf = TabShelf.shared
    @State private var mode: Mode = .duplicates
    @State private var browser: TabBrowser = .safari
    @State private var snapshot: BrowserSnapshot?
    @State private var selected: Set<BrowserTab.ID> = []
    @State private var eligibleOnly = false
    @State private var confirming = false
    @State private var removing = false
    @State private var removalID: UUID?
    @State private var revealed: UUID?
    @State private var problem: BrowserProblem?
    @State private var busy = false
    @State private var note = ""

    private var tabs: [BrowserTab] { snapshot?.tabs ?? [] }
    private var action: BrowserTab.Action { mode == .stash ? .shelve : .merge }
    private var eligible: [BrowserTab] { tabs.filter { $0.eligible(for: action) } }

    private var subtitle: String {
        switch mode {
        case .duplicates: "只比对同一窗口里网址完全相同的网页，优先保留当前标签。"
        case .stash: "手选暂时不用的网页，暂存网址并关闭标签，减少后台占用。"
        case .saved: "网址只留在内存中。退出 BreezeMac 会清空所有暂存。"
        }
    }

    private var hint: String {
        if !note.isEmpty { return note }
        switch mode {
        case .duplicates: return "保留的标签、单独页面和非网页标签不可关闭。"
        case .stash: return "仅限 Chrome 普通窗口的后台网页。当前标签和加载中的页面会保留。"
        case .saved: return "仅能在原普通窗口重新打开网址，无法恢复表单、登录状态或滚动位置。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "rectangle.on.rectangle", color: .ocean, side: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("浏览器标签整理").font(.title2.bold())
                    Text(subtitle).font(.callout).foregroundStyle(Color.subtle)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Color.subtle)
                }
                .buttonStyle(.plain).help("关闭").accessibilityLabel("关闭")
                .keyboardShortcut(.cancelAction).disabled(busy)
            }
            Picker("标签操作", selection: $mode) {
                Text("重复标签").tag(Mode.duplicates)
                Text("暂存标签").tag(Mode.stash)
                Text("已暂存 \(shelf.items.count)").tag(Mode.saved)
            }
            .labelsHidden().pickerStyle(.segmented).disabled(busy)
            .onChange(of: mode) { _, next in
                reset(keepSnapshot: next != .saved && browser == .chrome)
                if next == .stash { browser = .chrome }
            }
            if mode != .saved { controls }
            Group {
                if busy {
                    VStack(spacing: 16) {
                        ProgressView().controlSize(.regular)
                        Text("正在等待 \(mode == .saved ? "Google Chrome" : browser.rawValue) 响应…")
                            .foregroundStyle(Color.subtle)
                    }
                } else if mode == .saved {
                    savedTabs
                } else if let problem {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.circle").font(.largeTitle).foregroundStyle(Color.coral)
                        Text(problem.message).multilineTextAlignment(.center).padding(.horizontal, 24)
                        if problem == .denied { permissionButton }
                    }
                } else if snapshot == nil {
                    VStack(spacing: 12) {
                        SymbolTile(symbol: mode == .stash ? "tray.and.arrow.down" : "safari", color: .ocean, side: 56)
                        Text("按需读取已打开的标签页").font(.headline)
                        Text("点击「读取标签页」后，macOS 可能会请求自动化权限。\n仅在本机处理。关闭面板后清除读取结果，已暂存的网址保留至退出应用。")
                            .foregroundStyle(Color.subtle).multilineTextAlignment(.center).lineSpacing(4)
                        Text(browser == .safari ? "Safari 可能包含无痕窗口，无法暂存，请先确认。" : "Chrome 会跳过无痕窗口。")
                            .font(.callout).foregroundStyle(Color.subtle)
                    }
                } else if tabs.isEmpty {
                    Text("没有可显示的标签页。").foregroundStyle(Color.subtle)
                } else {
                    results
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panelStyle(padding: 14)
            HStack(spacing: 12) {
                Text(hint)
                    .font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if mode == .saved {
                    if problem == .denied { permissionButton }
                    Button("清空暂存") { removalID = nil; removing = true }
                        .buttonStyle(SoftButtonStyle()).disabled(busy || shelf.items.isEmpty)
                } else {
                    Button(mode == .stash ? "暂存并关闭（\(selected.count)）" : "关闭所选标签（\(selected.count)）") {
                        confirming = true
                    }.buttonStyle(AccentButtonStyle()).disabled(busy || selected.isEmpty)
                }
            }.frame(minHeight: 40)
        }
        .padding(24).frame(width: 700, height: 560).foregroundStyle(Color.ink).background(Color.canvas)
        .interactiveDismissDisabled(busy)
        .onDisappear { reset() }
        .alert(mode == .stash ? "暂存并关闭 \(selected.count) 个标签页？" : "关闭 \(selected.count) 个重复标签页？",
               isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button(mode == .stash ? "确认暂存并关闭" : "确认关闭", role: .destructive) { perform(closing: selected) }
        } message: {
            if mode == .stash {
                Text("仅暂存网址，无法恢复草稿、表单、登录状态或滚动位置。请先保存工作，操作时不要移动标签。\n\n关闭原窗口或退出 Chrome 后无法自动恢复。退出 BreezeMac 将清空暂存。")
            } else {
                Text("相同网址的页面可能含不同的草稿、表单或未保存内容。请先保存，操作期间不要移动标签。系统会重新核对，发生变化时停止。")
            }
        }
        .alert(removalID == nil ? "清空所有暂存网址？" : "移除此暂存网址？", isPresented: $removing) {
            Button("取消", role: .cancel) {}
            Button("确认移除", role: .destructive) {
                shelf.items.removeAll { removalID == nil || $0.id == removalID }
                reset()
            }
        } message: {
            Text("移除后无法再从 BreezeMac 恢复。已打开的页面不会受影响。")
        }
    }

    private var controls: some View {
        HStack {
            if mode == .duplicates {
                Picker("浏览器", selection: $browser) {
                    ForEach(TabBrowser.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 240)
                .onChange(of: browser) { _, _ in reset() }
            } else {
                Label("Google Chrome · 仅普通窗口", systemImage: "globe").foregroundStyle(Color.subtle)
            }
            Spacer()
            Button {
                perform()
            } label: {
                Label(snapshot == nil ? "读取标签页" : "重新读取", systemImage: "arrow.clockwise")
            }.buttonStyle(SoftButtonStyle())
        }.disabled(busy)
    }

    private var permissionButton: some View {
        Button("打开自动化设置") {
            if let target = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                NSWorkspace.shared.open(target)
            }
        }.buttonStyle(SoftButtonStyle())
    }

    private var results: some View {
        let choices = eligible
        let shown = eligibleOnly ? choices : tabs
        let all = choices.count == selected.count
        return VStack(spacing: 10) {
            HStack {
                Picker("筛选", selection: $eligibleOnly) {
                    Text("全部 \(tabs.count)").tag(false)
                    Text(mode == .stash ? "可暂存 \(choices.count)" : "可合并 \(choices.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 210)
                Spacer()
                if mode == .duplicates {
                    Button(all && !choices.isEmpty ? "取消全选" : "选择全部副本") {
                        selected = all ? [] : Set(choices.map(\.id))
                    }.buttonStyle(.plain).foregroundStyle(Color.breeze).disabled(choices.isEmpty)
                } else if !selected.isEmpty {
                    Button("取消选择") { selected.removeAll() }.buttonStyle(.plain).foregroundStyle(Color.breeze)
                }
            }
            Divider()
            if shown.isEmpty {
                Text(mode == .stash ? "没有可暂存的后台网页。" : "没有可合并的重复标签。")
                    .foregroundStyle(Color.subtle).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { tab in
                            let selectable = tab.eligible(for: action)
                            HStack(spacing: 12) {
                                Toggle("选择标签", isOn: Binding(get: { selected.contains(tab.id) }, set: { on in
                                    if on { selected.insert(tab.id) } else { selected.remove(tab.id) }
                                })).labelsHidden().toggleStyle(.checkbox).disabled(!selectable)
                                title(for: tab)
                                Spacer()
                                Text(tab.active ? "当前标签" : tab.loading ? "加载中" : !selectable ? "保留" : mode == .stash ? "可暂存" : "重复")
                                    .foregroundStyle(!selectable ? Color.subtle : mode == .stash ? Color.breeze : Color.coral)
                                    .font(.callout)
                            }.padding(.vertical, 8)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var savedTabs: some View {
        if shelf.items.isEmpty {
            VStack(spacing: 12) {
                SymbolTile(symbol: "tray", color: .ocean, side: 54)
                Text("暂无已暂存的标签页").font(.headline)
                Button("选择要暂存的网页") { mode = .stash }.buttonStyle(SoftButtonStyle())
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Label("请保留原 Chrome 窗口。关闭窗口或退出 Chrome 后，只能查看网址并手动打开。", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(Color.subtle)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(shelf.items) { item in
                            HStack(spacing: 10) {
                                title(for: item.tab)
                                Spacer()
                                Button(revealed == item.id ? "隐藏网址" : "查看网址") {
                                    revealed = revealed == item.id ? nil : item.id
                                }.buttonStyle(.plain).foregroundStyle(Color.breeze)
                                Button("重新打开") { restore(item) }.buttonStyle(SoftButtonStyle())
                                Button { removalID = item.id; removing = true } label: {
                                    Image(systemName: "xmark.circle").foregroundStyle(Color.subtle)
                                }.buttonStyle(.plain).help("移除此网址").accessibilityLabel("移除此网址")
                            }
                            if revealed == item.id {
                                Text(verbatim: item.url).font(.callout).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func title(for tab: BrowserTab) -> some View {
        let value = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let hidden = value.isEmpty || value.lowercased().hasPrefix("https://") || value.lowercased().hasPrefix("http://")
        let host = mode == .duplicates ? "" : tab.host.map { " · " + $0 } ?? ""
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: hidden ? "未命名网页" : value).fontWeight(.medium).lineLimit(1)
            Text(verbatim: "窗口 \(tab.ordinal) · 第 \(tab.id.index) 个标签" + host)
                .font(.caption).foregroundStyle(Color.subtle).lineLimit(1)
        }
    }

    private func reset(keepSnapshot: Bool = false) {
        selected = []
        if !keepSnapshot { snapshot = nil }
        problem = nil
        revealed = nil
        eligibleOnly = false
        note = ""
    }

    private func restore(_ item: StashedTab) {
        guard !busy else { return }
        reset()
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try BrowserEvents.restore(item)
                }.value
                shelf.items.removeAll { $0.id == item.id }
                note = "已在原 Chrome 窗口请求打开网址，请检查网页加载结果。"
            } catch {
                problem = error as? BrowserProblem ?? .unreadable
                note = problem?.message ?? "打开失败，暂存网址已保留。"
            }
        }
    }

    private func perform(closing ids: Set<BrowserTab.ID> = []) {
        guard !busy else { return }
        let source = ids.isEmpty ? nil : snapshot
        let chosen = browser
        let operation = action
        shelf.stashing = operation == .shelve && !ids.isEmpty
        reset()
        busy = true
        Task {
            defer { busy = false; shelf.stashing = false }
            let update = await Task.detached(priority: .userInitiated) {
                BrowserEvents.update(chosen, snapshot: source, ids: ids, action: operation)
            }.value
            shelf.items.append(contentsOf: update.stashed)
            snapshot = update.snapshot
            problem = update.problem
            if !update.stashed.isEmpty {
                note = "已暂存 \(update.stashed.count) 个网址，请在 Chrome 核对关闭结果。可从「已暂存」重新打开。"
            } else if update.sent > 0 {
                note = "已发送 \(update.sent) 个关闭请求，请在浏览器中确认结果。"
            } else if update.problem != nil && !ids.isEmpty {
                note = "操作中断，请在浏览器中确认结果。"
            }
        }
    }
}

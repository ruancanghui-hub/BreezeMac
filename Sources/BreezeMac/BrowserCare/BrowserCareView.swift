import SwiftUI

struct BrowserCareView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browser: TabBrowser = .safari
    @State private var snapshot: BrowserSnapshot?
    @State private var selected: Set<BrowserTab.ID> = []
    @State private var duplicatesOnly = false
    @State private var confirming = false
    @State private var problem: BrowserProblem?
    @State private var busy = false
    @State private var note = ""

    private var tabs: [BrowserTab] { snapshot?.tabs ?? [] }
    private var copies: [BrowserTab] { tabs.filter(\.selectable) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "rectangle.on.rectangle", color: .ocean, side: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("浏览器标签整理").font(.title2.bold())
                    Text("只比对同一窗口里网址完全相同的网页，优先保留当前标签。")
                        .font(.callout).foregroundStyle(Color.subtle)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Color.subtle)
                }
                .buttonStyle(.plain).help("关闭").accessibilityLabel("关闭")
                .keyboardShortcut(.cancelAction).disabled(busy)
            }
            HStack {
                Picker("浏览器", selection: $browser) {
                    ForEach(TabBrowser.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 240)
                .disabled(busy)
                .onChange(of: browser) { _, _ in reset() }
                Spacer()
                Button {
                    perform()
                } label: {
                    Label(snapshot == nil ? "读取标签页" : "重新读取", systemImage: "arrow.clockwise")
                }
                .buttonStyle(SoftButtonStyle()).disabled(busy)
            }
            Group {
                if busy {
                    VStack(spacing: 16) {
                        ProgressView().controlSize(.regular)
                        Text("正在等待 \(browser.rawValue) 响应…").foregroundStyle(Color.subtle)
                    }
                } else if let problem {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.circle").font(.largeTitle).foregroundStyle(Color.coral)
                        Text(problem.message).multilineTextAlignment(.center).padding(.horizontal, 24)
                        if problem == .denied {
                            Button("打开自动化设置") {
                                if let target = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                                    NSWorkspace.shared.open(target)
                                }
                            }.buttonStyle(SoftButtonStyle())
                        }
                    }
                } else if snapshot == nil {
                    VStack(spacing: 12) {
                        SymbolTile(symbol: "safari", color: .ocean, side: 62)
                        Text("按需读取已打开的标签页").font(.headline)
                        Text("点击「读取标签页」后，macOS 可能会请求自动化权限。\n标题和网址仅在本机处理，关闭面板后清除。")
                            .foregroundStyle(Color.subtle).multilineTextAlignment(.center).lineSpacing(4)
                        Text(browser == .safari ? "Safari 可能包含无痕窗口，请先确认。" : "Chrome 会跳过无痕窗口。")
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
                Text(note.isEmpty ? "保留的标签、单独页面和非网页标签不可关闭。" : note)
                    .font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("关闭所选标签（\(selected.count)）") { confirming = true }
                    .buttonStyle(AccentButtonStyle()).disabled(busy || selected.isEmpty)
            }.frame(minHeight: 40)
        }
        .padding(24).frame(width: 700, height: 540).foregroundStyle(Color.ink).background(Color.canvas)
        .interactiveDismissDisabled(busy)
        .alert("关闭 \(selected.count) 个重复标签页？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("确认关闭", role: .destructive) { perform(closing: selected) }
        } message: {
            Text("相同网址的页面可能含不同的草稿、表单或未保存内容。请先保存，操作期间不要移动标签。系统会重新核对，发生变化时停止。")
        }
    }

    private var results: some View {
        let shown = duplicatesOnly ? copies : tabs
        let all = copies.count == selected.count
        return VStack(spacing: 10) {
            HStack {
                Picker("筛选", selection: $duplicatesOnly) {
                    Text("全部 \(tabs.count)").tag(false)
                    Text("可合并 \(copies.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 210)
                Spacer()
                Button(all && !copies.isEmpty ? "取消全选" : "选择全部副本") {
                    selected = all ? [] : Set(copies.map(\.id))
                }.buttonStyle(.plain).foregroundStyle(Color.breeze).disabled(copies.isEmpty)
            }
            Divider()
            if shown.isEmpty {
                Text("没有可合并的重复标签。").foregroundStyle(Color.subtle)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { tab in
                            HStack(spacing: 12) {
                                Toggle("选择标签", isOn: Binding(get: { selected.contains(tab.id) }, set: { on in
                                    if on { selected.insert(tab.id) } else { selected.remove(tab.id) }
                                })).labelsHidden().toggleStyle(.checkbox).disabled(!tab.selectable)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: displayTitle(tab.title)).fontWeight(.medium).lineLimit(1)
                                    Text("窗口 \(tab.ordinal) · 第 \(tab.id.index) 个标签")
                                        .font(.caption).foregroundStyle(Color.subtle)
                                }
                                Spacer()
                                Text(tab.active ? "当前标签" : tab.loading ? "加载中" : tab.selectable ? "重复" : "保留")
                                    .foregroundStyle(tab.selectable ? Color.coral : Color.subtle).font(.callout)
                            }.padding(.vertical, 8)
                        }
                    }
                }
            }
        }
    }

    private func displayTitle(_ title: String) -> String {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.lowercased().hasPrefix("https://"), !value.lowercased().hasPrefix("http://")
        else { return "未命名网页" }
        return value
    }

    private func reset() {
        selected = []
        snapshot = nil
        problem = nil
        duplicatesOnly = false
        note = ""
    }

    private func perform(closing ids: Set<BrowserTab.ID> = []) {
        guard !busy else { return }
        let source = snapshot
        let chosen = browser
        let didClose = !ids.isEmpty
        reset()
        busy = true
        Task {
            defer { busy = false }
            do {
                let (fresh, sent) = try await Task.detached(priority: .userInitiated) {
                    let events = try BrowserEvents(chosen, expectedPID: didClose ? source?.pid : nil)
                    var sent = 0
                    if didClose {
                        guard let source else { throw BrowserProblem.changed }
                        sent = try events.close(ids, in: source)
                    }
                    return (try events.read(), sent)
                }.value
                snapshot = fresh
                if sent > 0 { note = "已发送 \(sent) 个关闭请求，请在浏览器中确认结果。" }
            } catch {
                problem = error as? BrowserProblem ?? .unreadable
                if didClose { note = "部分请求可能已经生效，请在浏览器中核对。" }
            }
        }
    }
}

import AppKit
import BreezeCore
import SwiftUI

struct StartupPanel: View {
    private enum Rule: String, CaseIterable {
        case all = "全部", always = "常驻", conditional = "条件常驻", periodic = "固定间隔", atLoad = "加载时启动"

        func matches(_ entry: BackgroundEntry) -> Bool {
            switch self {
            case .all: true
            case .always: entry.keepAlive == .always
            case .conditional: entry.keepAlive == .conditional
            case .periodic: entry.interval != nil
            case .atLoad: entry.runAtLoad
            }
        }
    }

    @State private var activity: StartupActivity?
    @State private var entries: [BackgroundEntry] = []
    @State private var unreadable = 0
    @State private var query = ""
    @State private var rule = Rule.all
    @State private var revision = 0
    @State private var loading = true

    private var filtered: [BackgroundEntry] {
        entries.filter { rule.matches($0) && (query.isEmpty || $0.label.localizedCaseInsensitiveContains(query)) }
    }

    private func description(_ entry: BackgroundEntry) -> String {
        var parts = [String]()
        if entry.keepAlive == .always { parts.append("常驻") }
        if entry.keepAlive == .conditional { parts.append("条件常驻") }
        if entry.runAtLoad { parts.append("加载时启动") }
        if let seconds = entry.interval {
            let duration = seconds % 3600 == 0 ? "\(seconds / 3600) 小时" :
                seconds % 60 == 0 ? "\(seconds / 60) 分钟" : "\(seconds) 秒"
            parts.append("间隔 " + duration)
        }
        return parts.isEmpty ? "其他规则" : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("后台启动配置").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink)
                if !loading {
                    Text(query.isEmpty && rule == .all ? "\(entries.count)" : "\(filtered.count) / \(entries.count)")
                        .foregroundStyle(Color.subtle).font(.callout).monospacedDigit()
                }
                Spacer()
                PerformanceSearch(title: "搜索标识符", query: $query)
                Button { revision += 1 } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
                }
                .buttonStyle(.plain).foregroundStyle(Color.breeze).disabled(loading)
                .help("重新读取配置").accessibilityLabel("重新读取配置")
            }
            Text("只匹配当前会话中正在运行的用户代理。规则可以重叠。请在「管理登录项与扩展」核对启用状态。")
                .font(.system(size: 12)).foregroundStyle(Color.subtle)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3).padding(.vertical, 10)
            HStack(spacing: 12) {
                Picker("启动规则", selection: $rule) {
                    ForEach(Rule.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 420)
                    .accessibilityLabel("按启动规则筛选")
                Spacer(minLength: 0)
                if !loading {
                    Text(activity.map { "已匹配 \($0.running) 个运行服务" } ?? "运行状态未核实")
                        .font(.callout).foregroundStyle(Color.subtle)
                }
            }.padding(.bottom, 12)
            if unreadable > 0 {
                Text("有 \(unreadable) 处无法读取或格式不受支持，未计入列表。")
                    .font(.system(size: 12)).foregroundStyle(Color.coral).padding(.bottom, 8)
            }
            if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 90)
            } else if filtered.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: entries.isEmpty ? "power" : "magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                    Text(entries.isEmpty ? "没有读取到启动配置" : "未找到匹配的配置")
                }.frame(maxWidth: .infinity, minHeight: 108).foregroundStyle(Color.subtle)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { entry in
                        Divider()
                        HStack(spacing: 12) {
                            Image(systemName: entry.keepAlive != .none ? "repeat" : entry.interval != nil ? "clock" : "gearshape.2")
                                .font(.system(size: 16)).foregroundStyle(Color.subtle).frame(width: 23)
                                .accessibilityHidden(true)
                            Text(entry.label).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(Color.ink).textSelection(.enabled)
                            Spacer()
                            if entry.isAgent, activity?.activeLabels.contains(entry.label) == true {
                                Text("运行中").font(.callout).foregroundStyle(Color.mintLeaf).fixedSize()
                                    .help("读取时，本会话存在与该标识符匹配的运行服务。")
                            }
                            Text(description(entry)).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(entry.keepAlive == .none ? Color.subtle : Color.breeze)
                                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                            Text(entry.scope).font(.system(size: 12)).foregroundStyle(Color.subtle).fixedSize()
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([entry.id])
                            } label: {
                                Image(systemName: "folder").foregroundStyle(Color.breeze)
                                    .frame(width: 28, height: 28)
                            }.buttonStyle(.plain).help("在访达中显示配置文件")
                                .accessibilityLabel("在访达中显示 " + entry.label)
                        }.frame(minHeight: 43).help(entry.id.path)
                    }
                }
            }
        }
        .panelStyle()
        .task(id: revision) {
            loading = true
            let result = await Task.detached(priority: .utility) { StartupProfile.inspect() }.value
            guard !Task.isCancelled else { return }
            let current = await StartupActivity.read(profile: result)
            guard !Task.isCancelled else { return }
            activity = current
            entries = result.items
            unreadable = result.unreadable
            loading = false
        }
    }
}

/// A single maintenance job at a time, even after navigating away and back.
@MainActor
final class MaintenanceSession: ObservableObject {
    static let shared = MaintenanceSession()
    @Published private(set) var running: Maintenance?
    @Published private(set) var results = [Maintenance: Maintenance.Result]()

    func perform(_ task: Maintenance, completion: ((Maintenance.Result) -> Void)? = nil) {
        guard running == nil, task.available else { return }
        running = task
        results[task] = nil
        Task {
            let outcome = await Task.detached(priority: .utility) { task.run() }.value
            results[task] = outcome
            running = nil
            completion?(outcome)
        }
    }
}

@MainActor
struct MaintenancePanel: View {
    @ObservedObject private var session = MaintenanceSession.shared
    @State private var pending: Maintenance?
    @State private var expanded = false

    private func tint(_ tool: Maintenance) -> Color {
        switch tool {
        case .snapshots: .mintLeaf
        case .dns: .breeze
        case .spotlight: .iris
        case .periodic: .coral
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Maintenance.allCases.filter(\.available)) { tool in
                if tool != .snapshots { Divider().padding(.leading, 50) }
                HStack(spacing: 12) {
                    SymbolTile(symbol: tool.icon, color: tint(tool))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(tool.rawValue).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
                            if tool != .snapshots {
                                Image(systemName: "lock").font(.system(size: 11)).foregroundStyle(Color.subtle)
                                    .help("需要管理员授权")
                            }
                        }
                        Text(tool.detail)
                            .font(.system(size: 12)).foregroundStyle(Color.subtle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if session.running == tool {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(tool.button) {
                            if tool == .snapshots {
                                expanded = true
                                session.perform(tool)
                            } else { pending = tool }
                        }
                        .buttonStyle(SoftButtonStyle()).fixedSize()
                        .disabled(session.running != nil)
                    }
                }
                .padding(.vertical, 14)
                if let result = session.results[tool] {
                    if !result.dates.isEmpty {
                        DisclosureGroup(result.message, isExpanded: $expanded) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(result.dates.indices, id: \.self) { index in
                                    Text(result.dates[index]).font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(Color.subtle).textSelection(.enabled)
                                }
                            }
                            .padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .foregroundStyle(Color.breeze).padding(.bottom, 14).padding(.leading, 50)
                    } else {
                        Text(result.message).font(.system(size: 12))
                            .foregroundStyle(result.error ? Color.coral : Color.breeze)
                            .textSelection(.enabled).padding(.bottom, 14).padding(.leading, 50)
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 5)
        .panelStyle(padding: 0)
        .alert("\(pending?.rawValue ?? "")？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending
        ) { tool in
            Button("取消", role: .cancel) {}
            Button("继续并授权") { session.perform(tool) }
        } message: { tool in
            Text("\(tool.detail)\n\nmacOS 将请求管理员授权。请仅在系统对话框中验证身份。")
        }
    }
}

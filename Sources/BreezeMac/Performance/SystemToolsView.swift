import AppKit
import BreezeCore
import SwiftUI

struct StartupPanel: View {
    @State private var entries: [BackgroundEntry] = []
    @State private var unreadable = 0
    @State private var query = ""
    @State private var revision = 0
    @State private var loading = true

    private var filtered: [BackgroundEntry] {
        entries.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("后台启动配置").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink)
                if !loading {
                    Text(query.isEmpty ? "\(entries.count)" : "\(filtered.count) / \(entries.count)")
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
            Text("下方为第三方启动配置。可点「管理登录项与扩展」查看实际启用状态、调整后台权限。")
                .font(.system(size: 12)).foregroundStyle(Color.subtle)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3).padding(.vertical, 10)
            if unreadable > 0 {
                Text("有 \(unreadable) 项无法读取或格式不受支持。")
                    .font(.system(size: 12)).foregroundStyle(Color.coral).padding(.bottom, 8)
            }
            if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 90)
            } else if filtered.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: query.isEmpty ? "power" : "magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                    Text(query.isEmpty ? "没有读取到第三方启动配置" : "未找到匹配的配置")
                }.frame(maxWidth: .infinity, minHeight: 108).foregroundStyle(Color.subtle)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { entry in
                        Divider()
                        HStack(spacing: 12) {
                            Image(systemName: "gearshape.2").font(.system(size: 16))
                                .foregroundStyle(Color.subtle).frame(width: 23)
                            Text(entry.label).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(Color.ink).textSelection(.enabled)
                            Spacer()
                            Text(entry.scope).font(.system(size: 12)).foregroundStyle(Color.subtle).fixedSize()
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([entry.id])
                            } label: {
                                Image(systemName: "folder").foregroundStyle(Color.breeze)
                                    .frame(width: 28, height: 28)
                            }.buttonStyle(.plain).help("在访达中显示配置文件")
                                .accessibilityLabel("在访达中显示 " + entry.label)
                        }.frame(height: 43).help(entry.id.path)
                    }
                }
            }
        }
        .panelStyle()
        .task(id: revision) {
            loading = true
            let result = await Task.detached(priority: .utility) { BackgroundEntry.inspect() }.value
            guard !Task.isCancelled else { return }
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

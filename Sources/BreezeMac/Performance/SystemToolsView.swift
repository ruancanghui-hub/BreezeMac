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
                Text("\(entries.count)").foregroundStyle(Color.subtle)
                Spacer()
                TextField("搜索标识符", text: $query).frame(width: 170)
                Button { revision += 1 } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain).foregroundStyle(Color.breeze).disabled(loading)
                .help("重新读取配置")
            }
            Text("这里列出第三方启动配置文件，实际启用状态以系统设置为准。点击右上方「管理登录项与扩展」调整登录项和后台权限。")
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
                Text(query.isEmpty ? "没有读取到第三方启动配置" : "未找到匹配的配置")
                    .foregroundStyle(Color.subtle).frame(maxWidth: .infinity, minHeight: 90)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { entry in
                        Divider()
                        HStack(spacing: 12) {
                            SymbolTile(symbol: "gearshape.2", color: .ocean, side: 32)
                            Text(entry.label).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(Color.ink).textSelection(.enabled)
                            Spacer()
                            Text(entry.scope).font(.system(size: 12)).foregroundStyle(Color.subtle)
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([entry.id])
                            } label: { Image(systemName: "folder").foregroundStyle(Color.breeze) }
                                .buttonStyle(.plain).help("在访达中显示配置文件")
                        }.frame(height: 48).help(entry.id.path)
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
private final class MaintenanceSession: ObservableObject {
    static let shared = MaintenanceSession()
    @Published private(set) var running: Maintenance?
    @Published private(set) var results = [Maintenance: Maintenance.Result]()

    func perform(_ task: Maintenance) {
        guard running == nil, task.available else { return }
        running = task
        results[task] = nil
        Task {
            let outcome = await Task.detached(priority: .utility) { task.run() }.value
            results[task] = outcome
            running = nil
        }
    }
}

@MainActor
struct MaintenancePanel: View {
    @ObservedObject private var session = MaintenanceSession.shared
    @State private var pending: Maintenance?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Maintenance.allCases.filter(\.available)) { tool in
                if tool != .snapshots { Divider() }
                HStack(spacing: 12) {
                    SymbolTile(symbol: tool.icon, color: tool == .snapshots ? .ocean : .breeze)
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
                        .buttonStyle(SoftButtonStyle())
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
        .padding(.vertical, -6)
        .panelStyle()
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

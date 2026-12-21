import SwiftUI
import BreezeCore

struct MoveReview: View {
    let plan: MovePlan
    @ObservedObject var store: AppStore
    private var restore: Bool { !plan.restoring.isEmpty }
    private var count: Int { restore ? plan.restoring.count : plan.items.count }
    private var size: Int64 { restore ? plan.restoring.reduce(0) { $0 + $1.bytes } : plan.items.total }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 14) {
                SymbolTile(symbol: restore ? "arrow.uturn.backward" : "trash", color: restore ? .breeze : .coral, side: 46)
                VStack(alignment: .leading, spacing: 5) {
                    Text(restore ? "放回原位置？" : "移入废纸篓？").font(.system(size: 20, weight: .bold))
                    Text("共 \(count) 项 · \(Units.bytes(size))").foregroundStyle(Color.subtle)
                }
            }
            Text(description).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if restore {
                        ForEach(plan.restoring) { item in line(item.original, item.bytes, "放回原位置") }
                    } else {
                        ForEach(plan.items) { item in line(item.url, item.bytes, item.detail) }
                    }
                }.padding(.horizontal, 14)
            }.frame(height: min(272, CGFloat(count * 74 + 10))).background(Color.canvas, in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Spacer()
                Button("取消") { store.reviewPlan = nil }.keyboardShortcut(.cancelAction).buttonStyle(SoftButtonStyle())
                Button(restore ? "确认放回" : "确认移入废纸篓") { store.apply(plan) }
                    .buttonStyle(AccentButtonStyle()).disabled(store.busy)
            }
        }.padding(24).frame(width: 590).foregroundStyle(Color.ink).background(Color.panel)
    }

    private var description: String {
        if restore { return "只会放回仍在废纸篓且未变化的项目。原目录需要存在，遇到同名文件会跳过。" }
        var detail = "移动后可在「清理记录」尝试恢复。清倒废纸篓后才会释放空间，届时无法恢复。"
        if plan.items.contains(where: { [.application, .leftover].contains($0.kind) }) {
            detail = "关联文件可能含偏好设置或本地数据，请先备份并退出应用。\n" + detail
        } else if plan.items.contains(where: { $0.kind == .developer || $0.kind == .ai }) {
            detail = "请先停止构建任务并退出相关应用。后续可能需要重建索引或重新下载资源。\n" + detail
        } else if plan.items.contains(where: { $0.kind == .privacy }) {
            detail = "清除历史可能会通过浏览器同步到其他设备。\n" + detail
        }
        return detail
    }

    func line(_ url: URL, _ bytes: Int64, _ note: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(Units.compact(url)).font(.caption).lineLimit(1).truncationMode(.middle)
                Text(note).font(.caption).lineLimit(1).foregroundStyle(Color.subtle)
            }.help(url.path)
            Spacer()
            Text(Units.bytes(bytes)).monospacedDigit()
            if !restore {
                Button { Finder.show(url) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.plain)
            }
        }.frame(height: 73)
    }
}

struct HistoryPage: View {
    @ObservedObject var store: AppStore
    @State private var picked: Set<UUID> = []
    @State private var query = ""
    var body: some View {
        let entries = store.records.filter { query.isEmpty || $0.original.path.localizedCaseInsensitiveContains(query) }
        let chosen = entries.filter { !$0.restored && picked.contains($0.id) }
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("移入废纸篓与恢复").font(.headline)
                    Text("历史记录保存在本机。若已清倒、原目录变化或权限不足，可能无法放回。").foregroundStyle(Color.subtle).font(.callout)
                }
                Spacer()
                Button("打开废纸篓") { Finder.trash() }.buttonStyle(SoftButtonStyle())
            }.panelStyle()
            if store.records.isEmpty {
                ContentUnavailableView("暂无清理记录", systemImage: "clock.arrow.circlepath", description: Text("从 BreezeMac 移入废纸篓的项目会显示在这里。"))
            } else {
                HStack {
                    TextField("筛选文件名或路径", text: $query).textFieldStyle(.roundedBorder).frame(width: 230)
                    Spacer()
                    Button("放回选中项（\(chosen.count)）") { store.restore(chosen) }.buttonStyle(AccentButtonStyle())
                        .disabled(chosen.isEmpty || store.busy)
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { record in
                            HStack(spacing: 12) {
                                Toggle("选择", isOn: Binding(get: { picked.contains(record.id) }, set: { selected in
                                    if selected { picked.insert(record.id) } else { picked.remove(record.id) }
                                })).labelsHidden().toggleStyle(.checkbox).disabled(record.restored)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(record.original.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                    Text(Units.compact(record.original)).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(Color.subtle)
                                }.help(record.original.path)
                                Spacer()
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(Units.bytes(record.bytes))
                                    Text(record.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Color.subtle)
                                }
                                if record.restored { Text("已放回").foregroundStyle(Color.subtle).frame(width: 62) }
                                else { Button("放回") { store.restore([record]) }.buttonStyle(SoftButtonStyle()).disabled(store.busy) }
                            }.padding(14)
                            Divider()
                        }
                    }
                }.panelStyle(padding: 0)
            }
        }.padding(.horizontal, 30).padding(.bottom, 22).task { await store.loadHistory() }
    }
}

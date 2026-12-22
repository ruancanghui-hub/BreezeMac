import SwiftUI
import BreezeCore

struct MoveReview: View {
    let plan: MovePlan
    @ObservedObject var store: AppStore
    private var restore: Bool { !plan.restoring.isEmpty }
    private var count: Int { restore ? plan.restoring.count : plan.items.count }
    private var size: Int64 { restore ? plan.restoring.reduce(0) { $0 + $1.bytes } : plan.items.total }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 14) {
                SymbolTile(symbol: restore ? "arrow.uturn.backward" : "trash", color: restore ? .breeze : .coral, side: 46)
                VStack(alignment: .leading, spacing: 5) {
                    Text(restore ? "放回原位置？" : "移入废纸篓？").font(.system(size: 19, weight: .semibold))
                    Text("共 \(count) 项 · \(Units.bytes(size))").foregroundStyle(Color.subtle).monospacedDigit()
                }
            }
            Text(description).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if restore {
                        ForEach(plan.restoring) { item in
                            if item.id != plan.restoring.first?.id { Divider() }
                            line(item.original, item.bytes, "放回原位置")
                        }
                    } else {
                        ForEach(plan.items) { item in
                            if item.id != plan.items.first?.id { Divider() }
                            line(item.url, item.bytes, item.detail)
                        }
                    }
                }.padding(.horizontal, 14)
            }
            .frame(height: min(272, CGFloat(count * 76 + 2)))
            .background(Color.ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            HStack(spacing: 10) {
                Spacer()
                Button("取消") { store.reviewPlan = nil }.keyboardShortcut(.cancelAction).buttonStyle(SoftButtonStyle())
                if restore {
                    Button("确认放回") { store.apply(plan) }.buttonStyle(AccentButtonStyle()).disabled(store.busy)
                } else {
                    Button("确认移入废纸篓", role: .destructive) { store.apply(plan) }
                        .buttonStyle(.borderedProminent).tint(.red).controlSize(.large).disabled(store.busy)
                }
            }
        }.padding(26).frame(width: 590).foregroundStyle(Color.ink)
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

    private func line(_ url: URL, _ bytes: Int64, _ note: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(Units.compact(url)).font(.callout).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.subtle)
                Text(note).font(.caption).lineLimit(1).foregroundStyle(Color.subtle)
            }.help(url.path)
            Spacer()
            Text(Units.bytes(bytes)).monospacedDigit().fixedSize()
            if !restore {
                Button { Finder.show(url) } label: {
                    Image(systemName: "magnifyingglass").frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).help("在访达中显示").accessibilityLabel("在访达中显示")
            }
        }.frame(height: 75)
    }
}

struct HistoryPage: View {
    @ObservedObject var store: AppStore
    @State private var picked: Set<UUID> = []
    @State private var query = ""

    var body: some View {
        let entries = store.records.filter { query.isEmpty || $0.original.path.localizedCaseInsensitiveContains(query) }
        let chosen = entries.filter { !$0.restored && picked.contains($0.id) }
        VStack(alignment: .leading, spacing: 18) {
            if store.records.isEmpty {
                VStack(spacing: 12) {
                    ZStack {
                        Circle().fill(Color.breeze.opacity(0.08))
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 40, weight: .medium)).foregroundStyle(Color.breeze)
                    }.frame(width: 88, height: 88).accessibilityHidden(true)
                    Text("暂无清理记录").font(.system(size: 20, weight: .semibold)).padding(.top, 5)
                    Text("从 BreezeMac 移入废纸篓的项目会显示在这里。")
                        .foregroundStyle(Color.subtle)
                    HStack(spacing: 12) {
                        openTrash
                        Button("前往系统清理") { store.page = .cleanup }.buttonStyle(AccentButtonStyle())
                    }.padding(.top, 8)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScanScopeBar(symbol: "clock.arrow.circlepath", color: .breeze, title: "移入废纸篓与恢复") {
                    Text("共 \(store.records.count) 条记录，已放回 \(store.records.filter(\.restored).count) 项")
                        .monospacedDigit()
                } actions: { openTrash }
                VStack(spacing: 0) {
                    HStack {
                        FileSearchField(placeholder: "筛选文件名或路径", text: $query).frame(width: 228)
                        Spacer()
                        Button("放回选中项（\(chosen.count)）") { store.restore(chosen) }
                            .buttonStyle(AccentButtonStyle()).disabled(chosen.isEmpty || store.busy)
                    }.padding(.horizontal, 16).padding(.vertical, 12)
                    Divider()
                    if entries.isEmpty {
                        VStack(spacing: 13) {
                            Image(systemName: "magnifyingglass").font(.system(size: 30)).foregroundStyle(Color.subtle)
                            Text("没有符合搜索条件的记录").font(.headline)
                            Button("清除搜索") { query = "" }.buttonStyle(SoftButtonStyle())
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(entries) { record in
                                    if record.id != entries.first?.id { Divider().padding(.leading, 45) }
                                    recordRow(record)
                                }
                            }
                        }
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous)).panelStyle(padding: 0)
            }
            ScanNote(text: "历史记录保存在本机。若已清倒废纸篓、原目录变化或权限不足，可能无法放回。")
        }
        .padding(.horizontal, 30).padding(.top, 8).padding(.bottom, 20)
        .task { await store.loadHistory() }
        .onChange(of: query) { _, _ in picked.removeAll() }
    }

    private var openTrash: some View {
        Button("打开废纸篓") { Finder.trash() }.buttonStyle(SoftButtonStyle())
    }

    private func recordRow(_ record: TrashRecord) -> some View {
        HStack(spacing: 12) {
            Toggle(record.original.lastPathComponent, isOn: Binding(get: {
                !record.restored && picked.contains(record.id)
            }, set: { selected in
                if selected { picked.insert(record.id) } else { picked.remove(record.id) }
            })).labelsHidden().toggleStyle(.checkbox).disabled(record.restored)
            VStack(alignment: .leading, spacing: 4) {
                Text(record.original.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(Units.compact(record.original)).lineLimit(1).truncationMode(.middle)
                    .font(.callout).foregroundStyle(Color.subtle)
            }.help(record.original.path)
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(Units.bytes(record.bytes)).monospacedDigit()
                Text(record.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Color.subtle)
            }.fixedSize()
            if record.restored { Text("已放回").foregroundStyle(Color.subtle).frame(width: 62) }
            else {
                Button("放回") { store.restore([record]) }
                    .buttonStyle(SoftButtonStyle()).disabled(store.busy).frame(width: 62)
            }
        }.padding(.horizontal, 16).frame(height: 64)
            .background(!record.restored && picked.contains(record.id) ? Color.breeze.opacity(0.07) : Color.clear)
    }
}

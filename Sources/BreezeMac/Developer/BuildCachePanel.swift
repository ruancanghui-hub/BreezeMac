import SwiftUI
import BreezeCore

struct BuildCachePanel: View {
    @ObservedObject var store: AppStore

    var body: some View {
        if store.active == .buildCache {
            ScanProgress(store: store).frame(minHeight: 370)
        } else if store.releasingBuild {
            VStack(spacing: 14) {
                ProgressView()
                Text(store.moveStatus).font(.headline)
                Text("停止后，已经删除的缓存无法撤销。").foregroundStyle(Color.subtle)
            }.frame(maxWidth: .infinity, minHeight: 330)
        } else {
            if let result = store.buildResult { BuildReceipt(result: result) }
            scope
            if let plan = store.buildPlan {
                BuildInventory(store: store, plan: plan).id(plan.id)
            } else if store.buildResult == nil {
                VStack(alignment: .leading, spacing: 15) {
                    rule("curlybraces", .breeze, "Flutter 项目", "识别 build 和 .dart_tool 内的调试产物、增量编译与测试缓存。只处理 Git 已忽略且没有跟踪文件的缓存目录。")
                    Divider()
                    rule("hammer.fill", .iris, "Xcode 与 Dart", "检查当前用户的预编译模块、构建中间文件、索引和 Dart 分析缓存。保留模拟器、依赖、发布归档和符号文件。")
                    Divider()
                    rule("lock.shield.fill", .mintLeaf, "清理前再次核对", "跳过近 6 小时有改动、正在使用或已保护的缓存。确认后永久删除，下一次构建与索引可能更慢。")
                }.panelStyle()
            }
        }
    }

    private var scope: some View {
        let root = store.buildWorkspace
        let plan = store.buildPlan
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 15) {
                SymbolTile(symbol: "hammer.fill", color: .ocean, side: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.map { summary in
                        if let usage = summary.readOnlyUsage { return "缓存占用约 " + Units.bytes(usage.values.reduce(0, +)) }
                        return "可清理 " + Units.bytes(summary.items.reduce(0) { $0 + $1.bytes })
                    } ?? "清理开发构建缓存")
                        .font(.system(size: 22, weight: .bold)).monospacedDigit()
                    if let usage = plan?.readOnlyUsage {
                        Text("只读统计 · \(usage.count) 个位置 · 清理已暂停").foregroundStyle(Color.subtle)
                    } else if let plan {
                        let count = Set(plan.items.compactMap(\.project)).count
                        Text("\(plan.items.count) 项缓存 · \(count) 个 Flutter 项目 · 仅统计可清理项")
                            .foregroundStyle(Color.subtle)
                    } else {
                        Text("先扫描并查看明细，再决定是否释放空间。").foregroundStyle(Color.subtle)
                    }
                }
                Spacer(minLength: 4)
                Button(plan == nil && store.buildResult == nil ? "扫描构建缓存" : "重新扫描",
                       systemImage: "magnifyingglass") { store.start(.buildCache) }
                    .buttonStyle(AccentButtonStyle()).fixedSize()
            }
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "folder").foregroundStyle(Color.ocean)
                Text(root.map(Units.compact) ?? "尚未选择 Flutter 工作区").lineLimit(1).truncationMode(.middle)
                    .help(root?.path ?? "仅扫描 Xcode 与 Dart 共享缓存")
                Spacer(minLength: 4)
                if let available = plan?.available {
                    Text("磁盘可用 " + Units.bytes(available)).font(.callout).foregroundStyle(Color.subtle).fixedSize()
                }
                Button(root == nil ? "选择工作区" : "更换工作区") {
                    guard let path = store.pickFolders(multiple: false).first else { return }
                    guard path.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/"),
                          TrashService.supportsDeveloperProject(path) else {
                        store.feedback = Feedback(title: "此位置不支持构建清理", message: "请在个人主目录下选择本地工作区。外接卷上的项目可使用「项目缓存」单独检查。")
                        return
                    }
                    store.setWorkspace(path, scan: false)
                }.buttonStyle(SoftButtonStyle()).fixedSize()
            }
            if root == nil {
                ScanNote(text: "未选择工作区时，只检查 Xcode 和 Dart 共享缓存。")
            }
        }.panelStyle(padding: 20).disabled(store.busy)
    }

    private func rule(_ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(color).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).lineSpacing(2).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BuildInventory: View {
    @ObservedObject var store: AppStore
    let plan: BuildCachePlan
    @State private var byProject = false
    @State private var expanded: String?
    private struct Group: Identifiable {
        let id: String
        let items: [BuildCacheItem]
        let bytes: Int64
    }

    private var groups: [Group] {
        Dictionary(grouping: plan.items) { item in
            if byProject { return item.project.map(Units.compact) ?? "共享缓存 · " + item.kind.rawValue }
            return item.kind.rawValue
        }.map { Group(id: $0.key, items: $0.value, bytes: $0.value.reduce(0) { $0 + $1.bytes }) }
            .sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }

    var body: some View {
        if !plan.warnings.isEmpty || !plan.protected.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if let first = plan.warnings.first {
                    Label(first, systemImage: "exclamationmark.triangle").foregroundStyle(Color.coral)
                }
                if !plan.protected.isEmpty || plan.warnings.count > 1 {
                    DisclosureGroup("已保护 \(plan.protected.values.reduce(0,+)) 项 · 查看扫描提示") {
                        ForEach(plan.protected.keys.sorted(), id: \.self) { reason in
                            Text("\(plan.protected[reason] ?? 0) 项 · \(reason)").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(plan.warnings.dropFirst(), id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                }
            }.font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
        }

        let retained = plan.readOnlyUsage ?? plan.busyProjects
        if !retained.isEmpty {
            let readOnly = plan.readOnlyUsage != nil
            let busy = retained.sorted { $0.value > $1.value }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(readOnly ? "缓存占用明细" : "使用中的项目", systemImage: "lock.fill").font(.headline)
                    Spacer()
                    Text("已保留 " + Units.bytes(busy.reduce(0) { $0 + $1.value })).font(.headline).monospacedDigit()
                }
                ForEach(busy, id: \.key) { project, bytes in
                    HStack {
                        Text(Units.compact(project)).lineLimit(1).truncationMode(.middle).help(project.path)
                        Spacer()
                        Text(Units.bytes(bytes)).monospacedDigit()
                        Button { Finder.show(project) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.plain).accessibilityLabel("在访达中显示 " + project.lastPathComponent)
                    }
                }
                ScanNote(text: readOnly
                    ? "仅统计符合识别规则的缓存，不含近 6 小时改动的内容。实际可清理大小以重新扫描为准。"
                    : "只统计能核实的缓存。请先结束相关任务，或让终端离开项目目录，再重新扫描。")
            }.panelStyle()
        }
        if plan.items.isEmpty && retained.isEmpty {
            Label(plan.readOnlyUsage == nil ? "本次没有可清理的缓存" : "本次未找到能核实大小的缓存", systemImage: "checkmark.shield")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 54).panelStyle()
        } else if !plan.items.isEmpty {
            let rows = groups
            let total = plan.items.reduce(Int64(0)) { $0 + $1.bytes }
            HStack {
                Text("缓存明细").font(.headline)
                Picker("缓存分组", selection: $byProject) {
                    Text("按类型").tag(false)
                    Text("按项目").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                let all = store.buildSelection.count == plan.items.count
                Button(all ? "取消全选" : "全选") {
                    store.buildSelection = all ? [] : Set(plan.items.map(\.id))
                }.buttonStyle(.link)
            }.disabled(store.busy)
            LazyVStack(spacing: 0) {
                ForEach(rows) { group in
                    if group.id != rows.first?.id { Divider() }
                    row(group, total: total)
                }
            }.panelStyle(padding: 0).disabled(store.busy)
        }
    }

    private func row(_ group: Group, total: Int64) -> some View {
        let ids = Set(group.items.map(\.id))
        let selected = store.buildSelection.intersection(ids).count
        let open = expanded == group.id
        return VStack(spacing: 0) {
            HStack(spacing: 11) {
                Button {
                    if selected == ids.count { store.buildSelection.subtract(ids) }
                    else { store.buildSelection.formUnion(ids) }
                } label: {
                    Image(systemName: selected == 0 ? "square" : selected == ids.count ? "checkmark.square.fill" : "minus.square.fill")
                        .foregroundStyle(selected == 0 ? Color.subtle : Color.breeze).font(.system(size: 16))
                        .frame(width: 22, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("选择" + group.id).accessibilityValue("已选 \(selected) 项，共 \(ids.count) 项")
                Button {
                    expanded = open ? nil : group.id
                } label: {
                    HStack(spacing: 12) {
                        Text(group.id).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text("\(selected)/\(ids.count) 项").font(.callout).foregroundStyle(Color.subtle)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.mintLeaf.opacity(0.12))
                            Capsule().fill(Color.mintLeaf).frame(width: max(2, 84 * CGFloat(group.bytes) / CGFloat(total)))
                        }.frame(width: 84, height: 7).accessibilityHidden(true)
                        Text(Units.bytes(group.bytes)).monospacedDigit().frame(width: 88, alignment: .trailing)
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(Color.subtle)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(group.id)
            }.padding(.horizontal, 14).frame(height: 50)
            if open {
                LazyVStack(spacing: 0) {
                    ForEach(group.items) { item in
                        Divider()
                        HStack(spacing: 10) {
                            Toggle(isOn: Binding(get: { store.buildSelection.contains(item.id) }, set: {
                                if $0 { store.buildSelection.insert(item.id) } else { store.buildSelection.remove(item.id) }
                            })) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(byProject ? item.kind.rawValue : item.project?.lastPathComponent ?? item.url.lastPathComponent)
                                        .fontWeight(.medium).lineLimit(1)
                                    Text(Units.compact(item.url)).lineLimit(1).truncationMode(.middle)
                                        .font(.caption).foregroundStyle(Color.subtle)
                                }
                            }.toggleStyle(.checkbox).help(item.id)
                            Spacer()
                            Text(Units.bytes(item.bytes)).monospacedDigit()
                            Button { Finder.show(item.url) } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(.plain).accessibilityLabel("在访达中显示此缓存")
                        }.padding(.vertical, 9)
                    }
                }.padding(.leading, 46).padding(.trailing, 16)
            }
        }
    }
}

struct BuildCacheFooter: View {
    @ObservedObject var store: AppStore
    let plan: BuildCachePlan
    @State private var confirming = false
    @State private var confirmedIDs: Set<String> = []

    var body: some View {
        let chosen = plan.items.filter { store.buildSelection.contains($0.id) }
        let size = Units.bytes(chosen.reduce(0) { $0 + $1.bytes })
        HStack(spacing: 12) {
            Text("已选 \(chosen.count) 项 · \(size)").font(.headline).monospacedDigit()
            Spacer()
            Text("永久删除，不经过废纸篓").font(.callout).foregroundStyle(Color.subtle)
            Button("一键清理…", systemImage: "trash") {
                confirmedIDs = store.buildSelection
                confirming = true
            }.buttonStyle(AccentButtonStyle()).disabled(chosen.isEmpty)
        }.disabled(store.busy)
        .alert("永久删除 \(chosen.count) 项构建缓存？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("永久删除", role: .destructive) { store.releaseBuild(id: plan.id, selection: confirmedIDs) }
        } message: {
            let kinds = Set(chosen.map { $0.kind.rawValue }).sorted().joined(separator: "、")
            Text("预计 \(size)，包括\(kinds)。清理前将再次核对占用与文件变化。删除无法撤销，下次构建和索引可能更慢。")
        }
    }
}

private struct BuildReceipt: View {
    let result: BuildCacheResult
    var body: some View {
        let failed = result.entries.filter { $0.issue != nil }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                let title = (result.stopped ? "已停止 · " : "") + "已清理 \(result.removed.count) 项"
                Label(failed.isEmpty ? title : title + "，\(failed.count) 项未完成",
                      systemImage: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .font(.headline).foregroundStyle(failed.isEmpty ? Color.mintLeaf : Color.coral)
                Spacer()
                if let log = result.record {
                    Button("查看操作记录") { Finder.show(log) }.buttonStyle(SoftButtonStyle())
                } else { Text("未能写入记录").foregroundStyle(Color.coral) }
            }
            HStack {
                metric("清理前可用", result.before.map(Units.bytes))
                metric("清理后可用", result.after.map(Units.bytes))
                metric("可用空间变化", result.before.flatMap { before in result.after.map { DeveloperUsage.signed($0 - before) } })
            }
            ScanNote(text: "已永久清理 \(Units.bytes(result.bytes)) 缓存。共享文件与同期写入会影响实测变化。")
            if !failed.isEmpty {
                DisclosureGroup("查看未完成的项目") {
                    ForEach(failed, id: \.url) { entry in
                        Text(Units.compact(entry.url) + " · " + (entry.issue ?? ""))
                            .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }.panelStyle()
    }

    private func metric(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.callout).foregroundStyle(Color.subtle)
            Text(value ?? "不可用").font(.title2.bold()).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

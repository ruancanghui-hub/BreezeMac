import SwiftUI
import BreezeCore

struct TargetedCachePage: View {
    @ObservedObject var store: AppStore
    @AppStorage("targeted.remind") private var remind = false
    @State private var filter: TargetedCacheKind?
    @State private var expanded: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            scope
            if let plan = store.targetedPlan {
                review(plan)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let batch = store.targetedBatch { receipt(batch) }
                        VStack(alignment: .leading, spacing: 15) {
                            explanation("film.stack.fill", .iris, "创作缓存",
                                        "检查 Adobe 媒体和渲染缓存、Figma、Canva 与剪映等工具的图形缓存。保留原片、作品和草稿。")
                            Divider()
                            explanation("shippingbox.fill", .ocean, "开发工具缓存",
                                        "检查 Homebrew 下载、Gradle 构建、模拟器链接缓存及 VS Code 和 Cursor 的版本缓存。")
                            Divider()
                            explanation("checkmark.shield.fill", .mintLeaf, "确认后才移入废纸篓",
                                        "跳过使用中、近期更新和无法核实的文件。按来源查看明细，自行勾选要清理的项目。")
                        }.panelStyle()
                        UtilityLinkRow(title: "Flutter、Xcode 与 Dart 构建清理", detail: "前往开发者清理，单独核对项目编译产物",
                                       icon: "hammer.fill", tint: .mintLeaf, action: store.openBuildCache)
                            .panelStyle(padding: 5)
                        Toggle("距上次检查满 30 天时，在首页提醒我", isOn: $remind)
                            .toggleStyle(.checkbox).font(.callout).foregroundStyle(Color.subtle)
                    }.padding(.bottom, 8)
                }
            }
        }
        .disabled(store.busy)
        .onChange(of: store.targetedPlan?.id) { _, _ in expanded = nil; filter = nil }
    }

    private var scope: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "film.stack.fill", color: .iris, side: 43)
                VStack(alignment: .leading, spacing: 4) {
                    if let plan = store.targetedPlan {
                        Text("可复核 " + Units.bytes(plan.items.reduce(0) { $0 + $1.bytes }))
                            .font(.title2.bold()).monospacedDigit()
                        Text("\(plan.items.count) 项 · 已保留最近 \(plan.days) 天的缓存").foregroundStyle(Color.subtle)
                    } else {
                        Text("定向清理").font(.title2.bold())
                        Text("只检查已知缓存位置和文件格式").foregroundStyle(Color.subtle)
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    Picker("保留最近", selection: Binding(
                    get: { store.targetedDays },
                    set: { store.configureTargeted(days: $0, media: store.targetedMedia) })) {
                        ForEach([7, 14, 30, 90], id: \.self) { Text("\($0) 天").tag($0) }
                    }.pickerStyle(.inline)
                } label: {
                    Label("保留最近 \(store.targetedDays) 天", systemImage: "calendar").foregroundStyle(Color.ink)
                }.menuStyle(.borderlessButton).fixedSize()
                Button(store.targetedPlan == nil ? "扫描缓存" : "重新扫描", systemImage: "magnifyingglass") {
                    store.start(.targeted)
                }.buttonStyle(AccentButtonStyle()).fixedSize()
            }
            Divider()
            HStack(spacing: 9) {
                Image(systemName: "folder").foregroundStyle(Color.iris)
                Text(store.targetedMedia.map(Units.compact) ?? "使用默认位置，可添加 Adobe「Media Cache Files」文件夹")
                    .font(.callout).foregroundStyle(Color.subtle).lineLimit(1).truncationMode(.middle)
                    .help(store.targetedMedia?.path ?? "仅支持主目录中的本地 Adobe 媒体缓存文件夹")
                Spacer()
                if store.targetedMedia != nil {
                    Button("移除位置") { store.configureTargeted(days: store.targetedDays, media: nil) }
                        .buttonStyle(.link).fixedSize()
                }
                Button(store.targetedMedia == nil ? "添加媒体缓存位置…" : "更换位置…") {
                    guard let root = store.pickFolders(multiple: false).first else { return }
                    guard root.lastPathComponent == "Media Cache Files" else {
                        store.feedback = Feedback(title: "请选择 Adobe 媒体缓存目录", message: "请选择名为 Media Cache Files 的文件夹。作品、素材库和普通目录不会加入清理范围。")
                        return
                    }
                    store.configureTargeted(days: store.targetedDays, media: root)
                }.buttonStyle(SoftButtonStyle()).fixedSize()
            }
        }.panelStyle()
    }

    private func receipt(_ batch: UUID) -> some View {
        let records = store.records.filter { $0.targetedID == batch }
        let available = records.filter(\.canRestore)
        return HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").font(.title2).foregroundStyle(Color.mintLeaf)
            VStack(alignment: .leading, spacing: 4) {
                Text("本批已移入废纸篓 \(records.count) 项 · " + Units.bytes(records.reduce(0) { $0 + $1.bytes })).font(.headline)
                Text("清倒废纸篓后才会释放空间。").font(.callout).foregroundStyle(Color.subtle)
            }
            Spacer()
            Button("查看记录") { store.page = .history }.buttonStyle(.link)
            if !available.isEmpty {
                Button("放回本批…") { store.restore(available) }.buttonStyle(SoftButtonStyle())
            }
        }.panelStyle()
    }

    private func explanation(_ symbol: String, _ tint: Color, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(tint).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(Color.subtle).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct Section: Identifiable {
        let id: String
        let items: [TargetedCacheItem]
        let bytes: Int64
    }

    private func grouped(_ visible: [TargetedCacheItem]) -> [Section] {
        var groups: [Section] = []
        for (title, items) in Dictionary(grouping: visible, by: \.title) {
            let bytes = items.reduce(Int64(0)) { $0 + $1.bytes }
            groups.append(Section(id: title, items: items, bytes: bytes))
        }
        return groups.sorted { lhs, rhs in
            if lhs.bytes == rhs.bytes { return lhs.id < rhs.id }
            return lhs.bytes > rhs.bytes
        }
    }

    @ViewBuilder private func review(_ plan: TargetedCachePlan) -> some View {
        let visible = plan.items.filter { filter == nil || filter == $0.kind }
        let sections = grouped(visible)
        let chosen = plan.items.filter { store.targetedSelection.contains($0.id) }
        if !plan.items.isEmpty {
            HStack {
                Picker("缓存来源", selection: $filter) {
                    Text("全部").tag(nil as TargetedCacheKind?)
                    ForEach(TargetedCacheKind.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 288)
                Spacer()
                Text("当前 " + Units.bytes(visible.reduce(0) { $0 + $1.bytes })).foregroundStyle(Color.subtle)
                let selected = visible.allSatisfy { store.targetedSelection.contains($0.id) }
                Button(selected ? "取消当前选择" : "全选当前列表") {
                    toggle(visible, remove: selected)
                }.buttonStyle(.link).disabled(visible.isEmpty)
            }
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if !plan.warnings.isEmpty || !plan.protected.isEmpty {
                    ForEach(plan.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(Color.coral)
                    }
                    if !plan.protected.isEmpty {
                        DisclosureGroup("已跳过 \(plan.protected.values.reduce(0, +)) 项 · 查看保护原因") {
                            ForEach(plan.protected.keys.sorted(), id: \.self) { reason in
                                Text("\(reason)  ·  \(plan.protected[reason] ?? 0)").frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.font(.callout).foregroundStyle(Color.subtle)
                    }
                }
                if sections.isEmpty {
                    ContentUnavailableView("当前范围没有符合条件的缓存", systemImage: "checkmark.shield",
                                           description: Text("可以在相关应用退出后重新扫描。")).frame(minHeight: 168)
                }
                ForEach(sections) { section in
                    group(section)
                }
            }.padding(.bottom, 6)
        }
        if !plan.items.isEmpty {
            Divider()
            HStack(spacing: 12) {
                Text("已选 \(chosen.count) 项 · " + Units.bytes(chosen.reduce(0) { $0 + $1.bytes })).font(.headline)
                if !chosen.isEmpty {
                    Button("清空选择") { store.targetedSelection.removeAll() }.buttonStyle(.link)
                }
                Spacer()
                let hidden = chosen.count - visible.filter { store.targetedSelection.contains($0.id) }.count
                if hidden > 0 { Text("含其他分类 \(hidden) 项").font(.callout).foregroundStyle(Color.coral) }
                Button("核对并移入废纸篓…") { store.reviewTargeted() }
                    .buttonStyle(AccentButtonStyle()).disabled(chosen.isEmpty)
            }
        }
    }

    private func group(_ section: Section) -> some View {
        let count = section.items.reduce(0) { $0 + (store.targetedSelection.contains($1.id) ? 1 : 0) }
        let all = count == section.items.count
        let open = expanded == section.id
        let creative = section.items.first?.kind == .creative
        return LazyVStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { toggle(section.items, remove: all) } label: {
                    Image(systemName: all ? "checkmark.square.fill" : count == 0 ? "square" : "minus.square.fill")
                        .font(.system(size: 16)).foregroundStyle(count == 0 ? Color.subtle : Color.breeze)
                        .frame(width: 22, height: 36).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("选择" + section.id).accessibilityValue("已选 \(count) 项")
                Button { expanded = open ? nil : section.id } label: {
                    HStack(spacing: 12) {
                        SymbolTile(symbol: creative ? "film.stack.fill" : "shippingbox.fill", color: creative ? .iris : .ocean, side: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(section.id).font(.headline)
                            Text(Set(section.items.map(\.detail)).sorted().joined(separator: "、"))
                                .font(.callout).lineLimit(1).foregroundStyle(Color.subtle)
                        }
                        Spacer()
                        Text("\(count) / \(section.items.count) 项").font(.callout).foregroundStyle(Color.subtle)
                        Text(Units.bytes(section.bytes)).monospacedDigit().frame(width: 88, alignment: .trailing)
                        Image(systemName: open ? "chevron.up" : "chevron.down").foregroundStyle(Color.subtle)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("展开或收起文件列表")
            }.frame(height: 67)
            if open {
                ForEach(section.items) { item in
                    Divider()
                    HStack(spacing: 12) {
                        Toggle(isOn: Binding(get: { store.targetedSelection.contains(item.id) },
                                             set: { toggle([item], remove: !$0) })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text(Units.compact(item.url.deletingLastPathComponent())).font(.caption)
                                    .foregroundStyle(Color.subtle).lineLimit(1).truncationMode(.middle)
                            }
                        }.toggleStyle(.checkbox).help(item.url.path)
                        Spacer()
                        Text(item.modified.formatted(date: .abbreviated, time: .omitted)).font(.callout).foregroundStyle(Color.subtle)
                        Text(Units.bytes(item.bytes)).monospacedDigit().frame(width: 88, alignment: .trailing)
                        Button { Finder.show(item.url) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.plain).accessibilityLabel("在访达中显示 " + item.url.lastPathComponent)
                    }.padding(.vertical, 9).padding(.leading, 34)
                }
            }
        }.padding(.horizontal, 16).panelStyle(padding: 0)
    }

    private func toggle(_ items: [TargetedCacheItem], remove: Bool) {
        if remove { store.targetedSelection.subtract(items.map(\.id)) }
        else { store.targetedSelection.formUnion(items.map(\.id)) }
    }
}

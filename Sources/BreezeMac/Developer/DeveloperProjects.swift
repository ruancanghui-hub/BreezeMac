import SwiftUI
import BreezeCore

struct DeveloperProjectRow: View {
    @ObservedObject var model: DeveloperController
    let project: DeveloperProject
    @Binding var focus: String?
    @State private var inspect = false

    var body: some View {
        let eligible = model.groups(project)
        let pinned = model.protectedProjects.contains(project.id)
        let expanded = focus == project.id
        let count = eligible.filter { model.selected.contains($0.id) }.count
        let bytes = eligible.reduce(0) { $0 + $1.bytes }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    focus = expanded ? nil : project.id
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).frame(width: 11)
                        Image(systemName: eligible.isEmpty ? "folder" : "folder.fill")
                            .font(.system(size: 20)).foregroundStyle(eligible.isEmpty ? Color.subtle : Color.ocean)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(project.name).font(.headline).lineLimit(1).truncationMode(.middle)
                            Text(Units.compact(project.url)).font(.caption).foregroundStyle(Color.subtle)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 2)
                        if count > 0 {
                            Text("已选 \(count)").font(.caption).foregroundStyle(Color.breeze)
                        }
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(eligible.isEmpty ? Units.bytes(project.bytes) : Units.bytes(bytes)).font(.headline).monospacedDigit()
                            Text(pinned ? "已保护" : eligible.isEmpty ? "仅查看" : "\(eligible.count) 组可复核")
                                .font(.caption).foregroundStyle(eligible.isEmpty ? Color.subtle : Color.mintLeaf)
                        }.fixedSize()
                    }.contentShape(Rectangle())
                }.help(project.id).buttonStyle(.plain)
                if project.matchedCount > 2 && !pinned && project.warning == nil && model.permitsLocation(project.url) {
                    Picker("项目保留期", selection: Binding(get: { model.days(project) }, set: { model.change($0, for: project) })) {
                        Text("30 天").tag(30)
                        Text("14 天").tag(14)
                    }.labelsHidden().frame(width: 82)
                }
                Button {
                    model.protect(project.id, enabled: !pinned)
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 14)).foregroundStyle(pinned ? Color.breeze : Color.subtle)
                        .frame(width: 22, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(pinned ? "取消项目保护" : "保护此项目")
                    .help(pinned ? "取消项目保护" : "保护此项目")
                Button { Finder.show(project.url) } label: { Image(systemName: "magnifyingglass").frame(width: 20, height: 24) }
                    .buttonStyle(.plain).help("在访达中显示").accessibilityLabel("在访达中显示")
            }
            if expanded {
                Text(reason(eligible, pinned: pinned)).font(.callout).foregroundStyle(Color.subtle)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                ForEach(project.totals.keys.sorted(), id: \.self) { category in
                    HStack {
                        Text(category).font(.system(.callout, design: .monospaced))
                        Spacer()
                        Text(Units.bytes(project.totals[category] ?? 0)).monospacedDigit()
                    }
                }
                if !eligible.isEmpty {
                    HStack(spacing: 10) {
                        Button("仅选最旧的 \(min(eligible.count, 3)) 组") {
                            model.choose(eligible, selected: false)
                            model.choose(Array(eligible.prefix(3)), selected: true)
                        }.buttonStyle(SoftButtonStyle())
                        Button("逐组查看") { inspect = true }.buttonStyle(SoftButtonStyle())
                        Spacer()
                        Button(count == eligible.count ? "取消全选" : "选择本项目 \(eligible.count) 组") {
                            model.choose(eligible, selected: count != eligible.count)
                        }.buttonStyle(.link)
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .background(count > 0 ? Color.breeze.opacity(0.052) : .clear)
        .sheet(isPresented: $inspect) {
            DeveloperGroupsSheet(model: model, project: project)
        }
    }

    private func reason(_ eligible: [DeveloperGroup], pinned: Bool) -> String {
        if pinned { return "已固定保留。只有你取消保护后，项目才会重新参与复核。" }
        if let warning = project.warning { return warning }
        if !model.permitsLocation(project.url) { return "此位置只统计占用。仅支持复核主目录下或本地外接卷中的个人工程。" }
        if project.groupCount == 0 { return "未找到可识别的 Flutter iOS 调试缓存。依赖、其他平台和交付产物仅统计占用。" }
        let prefix = "共 \(project.groupCount) 组，匹配 \(project.matchedCount) 组 iOS Debug。"
        if project.matchedCount <= 2 { return prefix + "保留最新两组及所有未知格式。" }
        let date = project.modified.formatted(date: .abbreviated, time: .shortened)
        if eligible.isEmpty { return prefix + "最近写入 \(date)，处于保留期或受上级目录保护。" }
        return prefix + "最近写入 \(date)。保留最新两组，复核其余内容。项目仍在开发时建议点图钉保护。"
    }
}

private struct DeveloperGroupsSheet: View {
    @ObservedObject var model: DeveloperController
    let project: DeveloperProject
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let groups = model.groups(project)
        VStack(alignment: .leading, spacing: 14) {
            Text(project.name).font(.title2.bold()).lineLimit(1)
            Text("按最后写入时间由早到晚排序。只列出匹配的 iOS Debug 缓存，已排除最近两组。")
                .foregroundStyle(Color.subtle)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups) { group in
                        HStack(spacing: 12) {
                            Toggle(isOn: Binding(get: { model.selected.contains(group.id) }, set: { model.choose([group], selected: $0) })) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(group.url.lastPathComponent).font(.system(.body, design: .monospaced))
                                    Text(group.modified.formatted()).foregroundStyle(Color.subtle).font(.caption)
                                }
                            }.toggleStyle(.checkbox)
                            Spacer()
                            Text(Units.bytes(group.bytes)).monospacedDigit()
                            Button { Finder.show(group.url) } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(.plain).accessibilityLabel("显示缓存目录")
                        }.padding(.vertical, 9)
                        Divider()
                    }
                }.padding(.horizontal, 14)
            }.panelStyle(padding: 0)
            HStack {
                Text("已选 \(groups.filter { model.selected.contains($0.id) }.count) / \(groups.count) 组").monospacedDigit()
                Spacer()
                Button("全不选") { model.choose(groups, selected: false) }.buttonStyle(SoftButtonStyle())
                Button("完成") { dismiss() }.buttonStyle(AccentButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 612, height: 510)
    }
}

struct DeveloperReceiptView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: DeveloperController
    let receipt: DeveloperReceipt

    var body: some View {
        let batch = store.records.filter { $0.batchID == receipt.id }
        let entries = batch.filter { !$0.restored }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("本批已移动 \(receipt.count) / \(receipt.attempted) 组", systemImage: receipt.warnings.isEmpty ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.headline)
                Spacer()
                if batch.count > entries.count {
                    Text("已放回 \(batch.count - entries.count) 组").foregroundStyle(Color.mintLeaf)
                }
                Button { model.receipt = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("收起本批结果")
            }
            HStack {
                metric("复核占用", Units.bytes(receipt.planned))
                metric("已移入废纸篓", Units.bytes(receipt.moved))
                metric("卷可用空间变化", delta)
            }
            if !receipt.warnings.isEmpty {
                DisclosureGroup("查看跳过与失败原因（\(receipt.warnings.count)）") {
                    ForEach(Array(receipt.warnings.enumerated()), id: \.offset) { row in
                        Text(row.element).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }.foregroundStyle(Color.coral)
            }
            ScanNote(text: "移动后不一定增加可用空间。其他写入与共享文件也会影响读数。请保留废纸篓内容，验证调试正常后再自行处理。")
            HStack {
                Button("复测可用空间") {
                    if let root = model.root { model.receipt?.after = DeveloperCapacity.available(root) }
                }.buttonStyle(SoftButtonStyle())
                Button("清理记录") { store.page = .history }.buttonStyle(SoftButtonStyle())
                Spacer()
                if !entries.isEmpty {
                    Button("放回本批 \(entries.count) 组") { store.restore(entries) }.buttonStyle(AccentButtonStyle())
                }
            }.disabled(store.busy)
        }.panelStyle()
    }

    private var delta: String {
        guard let before = receipt.before, let after = receipt.after else { return "不可用" }
        return DeveloperUsage.signed(after - before)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout).foregroundStyle(Color.subtle)
            Text(value).monospacedDigit().font(.system(size: 18, weight: .semibold))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

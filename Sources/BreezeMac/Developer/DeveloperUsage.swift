import SwiftUI
import BreezeCore

struct DeveloperUsage: View {
    @ObservedObject var model: DeveloperController
    let report: DeveloperReport

    static func signed(_ delta: Int64) -> String {
        (delta == 0 ? "" : delta < 0 ? "−" : "+") + Units.bytes(abs(delta))
    }

    var body: some View {
        let sample = model.trend.days.last
        let previous = sample.flatMap { model.trend.week(before: $0.date) }
        let complete = report.complete && previous?.partial != true && sample?.partial == false
        let delta = previous.flatMap { point in sample.map { DeveloperTrends.delta(from: point, to: $0) } } ?? [:]
        let largest = max(1, report.totals.values.max() ?? 1)
        let names = Set(report.totals.keys).union(delta.keys).sorted { report.totals[$0, default: 0] > report.totals[$1, default: 0] }
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("工作区占用").font(.title3.weight(.semibold))
                Spacer()
                if complete, let previous, let sample {
                    Text("较 " + previous.date.formatted(date: .abbreviated, time: .omitted) + "  " + Self.signed(sample.bytes - previous.bytes))
                        .monospacedDigit().foregroundStyle(Color.mintLeaf)
                }
            }
            ForEach(names, id: \.self) { name in
                let bytes = report.totals[name, default: 0]
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(name).font(.system(.body, design: .monospaced).weight(.medium))
                        Text(type(name)).foregroundStyle(Color.subtle).font(.callout)
                        Spacer()
                        if complete, let diff = delta[name], diff != 0 {
                            Text(Self.signed(diff)).foregroundStyle(diff > 0 ? Color.coral : Color.mintLeaf)
                                .font(.callout).monospacedDigit()
                        }
                        Text(Units.bytes(bytes)).monospacedDigit().frame(minWidth: 72, alignment: .trailing)
                    }
                    GeometryReader { rect in
                        Capsule().fill(Color.ink.opacity(0.06))
                            .overlay(alignment: .leading) {
                                Capsule().fill(name == ".dart_tool/flutter_build" ? Color.mintLeaf : Color.breeze.opacity(0.64))
                                    .frame(width: rect.size.width * CGFloat(bytes) / CGFloat(largest))
                            }
                    }.frame(height: 6)
                }
            }
            if !complete {
                ScanNote(text: "本次或上周数据不完整，暂不计算增减。只有完整扫描才会参与比较。")
            } else if previous == nil {
                ScanNote(text: "已记录分类占用。满 7 天后再次扫描，可与上周的记录比较。蓝色类别仅统计大小。")
            } else {
                ScanNote(text: "仅比较同一目录下已识别的各类占用。新增项目和工具更新也会影响结果。")
            }
        }.panelStyle()
    }

    private func type(_ name: String) -> String {
        switch name {
        case ".dart_tool/flutter_build": "部分调试缓存可复核"
        case "build": "可能含交付包"
        case ".build": "构建产物与依赖"
        case ".gradle": "由 Gradle 管理"
        case "Pods", "node_modules", ".venv": "保留离线依赖"
        default: "仅统计"
        }
    }
}

struct DeveloperWeeklyReminder: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: DeveloperController

    var body: some View {
        if model.weeklyEnabled && model.root != nil {
            TimelineView(.periodic(from: .now, by: 3600)) { _ in
                if model.reminder {
                    HStack(spacing: 14) {
                        Label("距离上次开发者扫描已满一周", systemImage: "calendar.badge.clock")
                            .font(.headline)
                        Spacer()
                        Button("明天提醒") { model.snooze = .now.addingTimeInterval(86_400) }
                            .buttonStyle(.link)
                        Button("查看空间变化") {
                            model.section = .usage
                            store.page = .developer
                        }.buttonStyle(SoftButtonStyle())
                    }.panelStyle(padding: 14).padding(.top, 12)
                }
            }
        }
    }
}

struct DeveloperPreferencesView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: DeveloperController
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.root != nil {
                HStack {
                    Toggle("每周提醒我重新扫描", isOn: $model.weeklyEnabled).toggleStyle(.switch).controlSize(.small)
                    Spacer()
                    Button("清除空间趋势") { model.clearTrend() }.buttonStyle(.link).disabled(model.trend.days.isEmpty)
                    Button("移除工作区") { store.setWorkspace(nil) }.buttonStyle(.link)
                }
                if model.reminder {
                    HStack {
                        Text("距离上次扫描已满一周。")
                        Button("重新扫描") { store.start(.developer) }.buttonStyle(.link)
                        Button("明天提醒") { model.snooze = .now.addingTimeInterval(86400) }.buttonStyle(.link)
                    }
                }
                Text("本机记住目录和最近 35 个扫描日的分类占用。只在应用内提醒，不在后台扫描或清理。")
                    .font(.caption).foregroundStyle(Color.subtle)
            }
            if !model.protectedProjects.isEmpty {
                DisclosureGroup("已保护的项目（\(model.protectedProjects.count)）") {
                    ForEach(model.protectedProjects.sorted(), id: \.self) { path in
                        HStack {
                            Text(Units.compact(URL(fileURLWithPath: path))).lineLimit(1).truncationMode(.middle).help(path)
                            Spacer()
                            Button("取消保护") { model.protect(path, enabled: false) }.buttonStyle(.link)
                        }
                    }
                }
            }
        }.padding(.horizontal, 5).disabled(store.busy)
    }
}

struct DeveloperSharedTools: View {
    @ObservedObject var store: AppStore
    @State private var dockerStatus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("共享依赖与工具").font(.title3.weight(.semibold))
            HStack(spacing: 14) {
                SymbolTile(symbol: "shippingbox.fill", color: .iris, side: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Pub、npm、pnpm、CocoaPods 与 Gradle").font(.headline)
                    Text("保留可离线使用的依赖。Gradle 会按使用情况管理缓存。")
                        .foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("查看开发缓存") { store.open(.developer) }.buttonStyle(SoftButtonStyle())
            }
            Divider()
            HStack(spacing: 14) {
                SymbolTile(symbol: "externaldrive.fill", color: .ocean, side: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Docker Desktop").font(.headline)
                    Text(dockerStatus ?? "只看默认虚拟磁盘的分配量，包含数据卷，不连接 Docker 服务。")
                        .foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("检查本地占用") {
                    if let bytes = DeveloperDiskImage.inspect(excluding: store.generalExclusions) {
                        dockerStatus = "虚拟磁盘占用 \(Units.bytes(bytes))，包含数据卷。请在 Docker Desktop 中复核构建缓存。"
                    } else { dockerStatus = "未找到可读取的默认镜像，可能已迁移、被排除或无权限。" }
                }.buttonStyle(SoftButtonStyle())
            }
        }.panelStyle().disabled(store.busy)
    }
}

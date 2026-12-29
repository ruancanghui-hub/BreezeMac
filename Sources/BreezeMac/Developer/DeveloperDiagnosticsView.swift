import AppKit
import BreezeCore
import ServiceManagement
import SwiftUI

@MainActor
struct DeveloperDiagnosticsView: View {
    enum Section { case xcode, performance }
    @ObservedObject var store: AppStore
    @ObservedObject private var model: DeveloperDiagnosticsController
    let section: Section

    init(store: AppStore, section: Section) {
        self.store = store
        self.section = section
        self.model = store.developerDiagnostics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch section {
            case .xcode:
                SimulatorLogPanel(model: model)
                XcodeStoragePanel(model: model, blocked: store.busy)
            case .performance:
                DeveloperStallPanel(store: store, model: model)
                BuildTimingPanel(model: model, blocked: store.busy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { model.updateExclusions(store.excluded) }
        .onChange(of: store.excluded) { _, urls in model.updateExclusions(urls) }
        .onChange(of: section) { _, _ in model.stop() }
        .onDisappear { model.stop() }
    }
}

private struct DiagnosticHeading<Actions: View>: View {
    let title: String
    let symbol: String
    let color: Color
    @ViewBuilder let actions: () -> Actions
    var body: some View {
        HStack(spacing: 11) {
            SymbolTile(symbol: symbol, color: color, side: 32)
            Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink)
            Spacer(minLength: 8)
            actions()
        }
    }
}

private struct DiagnosticNote: View {
    let note: String
    init(_ note: String) { self.note = note }
    var body: some View {
        Text(note).font(.callout).foregroundStyle(Color.subtle)
            .fixedSize(horizontal: false, vertical: true).lineSpacing(2)
    }
}

private struct SimulatorLogPanel: View {
    @ObservedObject var model: DeveloperDiagnosticsController
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            DiagnosticHeading(title: "模拟器日志", symbol: "waveform.path.ecg", color: .ocean) {
                Button(model.observing ? "暂停观察" : "开始观察",
                       systemImage: model.observing ? "pause.fill" : "play.fill") {
                    if model.observing { model.pause() } else { model.startLog() }
                }.buttonStyle(SoftButtonStyle())
            }
            if let latest = model.trend.current {
                HStack(alignment: .top, spacing: 18) {
                    metric("日志长度", Units.bytes(latest.length))
                    if let growth = model.trend.growth {
                        metric("近 \(Int(model.trend.seconds.rounded())) 秒增长", Units.bytes(growth))
                    } else {
                        metric("增长量", "—")
                    }
                    metric(model.observing ? "观察中" : "暂停于", time(latest.time))
                }.padding(14).background(Color.canvas, in: RoundedRectangle(cornerRadius: 11))
                HStack {
                    Text("CoreSimulator.log").fontWeight(.medium)
                    Spacer()
                    Text(model.observing ? "写入进程" : "上次写入进程").foregroundStyle(Color.subtle)
                    Text(model.writers.isEmpty ? "未确认" : model.writers.joined(separator: "、"))
                        .fontWeight(.medium).lineLimit(2).help(model.writers.joined(separator: "、"))
                    reveal(latest.url)
                }
            } else if model.missingLog {
                DiagnosticNote("当前日志不存在、无法读取或已排除。观察已暂停。")
            }
            if let previous = model.lastLog {
                HStack {
                    Text("CoreSimulator.prev.log")
                    Spacer()
                    Text(previous.modified.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Color.subtle)
                    Text(Units.bytes(previous.length)).monospacedDigit()
                    reveal(previous.url)
                }.font(.callout)
                DiagnosticNote("建议上一份日志保留至少 14 天，排障时延长。本页不移除日志。")
            }
            if model.warning {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("日志超过 1 GB 且连续三次增长。结束调试后再观察，可在控制台排查重复报错。")
                    Spacer()
                    Button("知道了") { model.dismissWarning() }.buttonStyle(.link)
                }.font(.callout).foregroundStyle(Color.coral)
            }
            Divider()
            HStack {
                Toggle("增长提醒", isOn: $model.alerts).toggleStyle(.switch).controlSize(.small)
                DiagnosticNote("连续增长三次且超过 1 GB，每 24 小时最多提示一次。")
                Spacer()
                Button("打开控制台", systemImage: "arrow.up.right.square") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Console"),
                       NSWorkspace.shared.open(url) { return }
                    failed = true
                }.buttonStyle(.link)
            }
            DiagnosticNote("点「开始观察」后约每 10 秒核对长度与写入进程。仅读取元数据，切换页面后暂停。")
        }
        .panelStyle()
        .alert("请在「应用程序 → 实用工具」中打开控制台", isPresented: $failed) { Button("好") {} }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.callout).foregroundStyle(Color.subtle)
            Text(value).font(.system(size: 18, weight: .semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .standard) }

    private func reveal(_ url: URL) -> some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass") }
            .buttonStyle(.plain).help("在访达中显示").accessibilityLabel("在访达中显示 " + url.lastPathComponent)
    }
}

private struct XcodeStoragePanel: View {
    @ObservedObject var model: DeveloperDiagnosticsController
    let blocked: Bool
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DiagnosticHeading(title: "Xcode 空间分布", symbol: "hammer.fill", color: .breeze) {
                if model.activity == .inventory {
                    ProgressView().controlSize(.small)
                    Button("停止", action: model.cancel)
                } else {
                    Button(model.inventory == nil ? "查看占用" : "重新统计", systemImage: "arrow.clockwise",
                           action: model.measure).buttonStyle(SoftButtonStyle())
                        .disabled(blocked || model.activity != nil)
                }
            }
            DiagnosticNote("按需统计默认位置的派生数据、归档、真机调试支持与模拟器设备。按占用排序，仅供查看。")
            if let result = model.inventory {
                ForEach(result.spaces) { item in
                    HStack(spacing: 13) {
                        Text(item.name).frame(width: 136, alignment: .leading)
                        ProgressView(value: Double(item.bytes), total: Double(max(result.spaces.first?.bytes ?? 0, 1)))
                            .tint(Color.ocean)
                        Text(Units.bytes(item.bytes)).monospacedDigit().frame(width: 100, alignment: .trailing)
                    }.font(.callout)
                }
                if result.spaces.isEmpty { DiagnosticNote("未读取到可统计的目录。") }
                if result.skipped > 0 {
                    DiagnosticNote("未统计 \(result.skipped) 处缺失、已排除或受限的项目。部分设备信息可能不完整。")
                }
                Divider()
                devices(result)
                DiagnosticNote("统计时间 " + result.date.formatted(date: .abbreviated, time: .shortened)
                               + "。保留发布归档与调试符号，设备数据可能包含登录状态和数据库。")
            }
            HStack(spacing: 14) {
                Button("打开 Xcode", systemImage: "arrow.up.right.square") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode"),
                       NSWorkspace.shared.open(url) { return }
                    failed = true
                }.buttonStyle(.link)
                DiagnosticNote("在 Settings → Components 核对运行时，在 Devices and Simulators 管理设备。")
            }
        }
        .panelStyle()
        .alert("未能打开 Xcode，请在访达中确认安装位置", isPresented: $failed) { Button("好") {} }
    }

    private func devices(_ result: DeveloperInventory) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                DiagnosticNote("按设备引用的运行时分组。设备占用不含共享运行时，未统计无设备引用的运行时。")
                let groups = Dictionary(grouping: result.devices) { $0.runtime ?? "版本未知" }
                ForEach(groups.keys.sorted(), id: \.self) { key in
                    let list = groups[key] ?? []
                    Text(key.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "") + "  ·  \(list.count) 台")
                        .fontWeight(.semibold).foregroundStyle(Color.ocean)
                    ForEach(list) { device in
                        HStack {
                            Text(device.name).lineLimit(1).help(device.name)
                            Text(String(device.id.prefix(6))).foregroundStyle(Color.subtle)
                            Spacer()
                            Text(device.lastBoot.map { "上次启动 " + $0.formatted(date: .abbreviated, time: .omitted) }
                                 ?? "启动时间未知").foregroundStyle(Color.subtle)
                            Text(device.bytes.map(Units.bytes) ?? "—").frame(width: 90, alignment: .trailing)
                        }.font(.callout).monospacedDigit()
                    }
                }
            }.padding(.top, 8)
        } label: {
            Text("\(result.devices.count) 台模拟器  ·  引用 \(result.runtimeCount) 种已识别运行时").fontWeight(.medium)
        }
    }
}

private struct DeveloperStallPanel: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: DeveloperDiagnosticsController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DiagnosticHeading(title: "标记开发时卡顿", symbol: "timer", color: .iris) {
                if model.activity == .mark {
                    ProgressView().controlSize(.small)
                    Button("停止", action: model.cancel)
                } else {
                    Button(model.marks.isEmpty ? "标记并检测" : "再次检测", systemImage: "flag.fill") {
                        model.mark(store.monitor.pressure)
                    }.buttonStyle(AccentButtonStyle()).disabled(model.activity != nil || store.busy)
                }
            }
            DiagnosticNote("卡顿时标记当前时刻，采样约 6 秒，再在相同工作负载下复测。仅保留最近 8 次结果，退出后清除。")
            if model.markFailed { DiagnosticNote("采样被中断，请重新检测。") }
            if let recent = model.marks.first {
                Text(recent.report.headline).font(.headline)
                DiagnosticNote(recent.report.suggestion)
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Text("标记时间"); Text("CPU"); Text("压力"); Text("换入与换出"); Text("热状态"); Text("日志增长")
                    }.foregroundStyle(Color.subtle)
                    ForEach(model.marks) { mark in
                        GridRow {
                            Text(mark.date.formatted(date: .omitted, time: .standard))
                                .help(mark.date.formatted(date: .abbreviated, time: .standard))
                            Text(mark.report.cpu.map(Units.percent) ?? "—")
                            Text(mark.report.pressure?.rawValue ?? "—")
                            Text(mark.report.traffic.map { Units.bytes($0.bytes) } ?? "—")
                            Text(heat(mark.heat))
                            Text(mark.logChange.map(Units.bytes) ?? "—")
                        }
                    }
                }.font(.callout).monospacedDigit()
                DisclosureGroup("最近一次 · 每 2 秒的负载变化") {
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                        GridRow {
                            Text("相对标记时间"); Text("CPU"); Text("换入"); Text("换出")
                        }.foregroundStyle(Color.subtle)
                        ForEach(0..<min(recent.cpu.count, recent.swap.count), id: \.self) { i in
                            GridRow {
                                Text("\(i * 2)–\(i * 2 + 2) 秒")
                                Text(recent.cpu[i].map(Units.percent) ?? "—")
                                Text(recent.swap[i].map { Units.bytes(Int64(clamping: $0.incoming)) } ?? "—")
                                Text(recent.swap[i].map { Units.bytes(Int64(clamping: $0.outgoing)) } ?? "—")
                            }
                        }
                    }
                    .font(.callout).monospacedDigit().padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DiagnosticNote("交换量是整机采样期间的合计。日志仅比较 CoreSimulator.log 的长度。两者同时增长也无法确定卡顿原因。")
            }
            RecentEvents(monitor: store.monitor)
                .background(Color.canvas, in: RoundedRectangle(cornerRadius: 11))
            HStack(spacing: 18) {
                Button("检查高占用应用", systemImage: "gauge.with.dots.needle.33percent") {
                    store.diagnose()
                }.disabled(store.busy || model.activity != nil)
                Button("管理登录与后台", systemImage: "arrow.up.right.square") {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }.buttonStyle(.link)
        }.panelStyle()
    }

    private func heat(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "正常"
        case .fair: "稍热"
        case .serious: "偏高"
        case .critical: "很高"
        @unknown default: "—"
        }
    }
}

private struct BuildTimingPanel: View {
    @ObservedObject var model: DeveloperDiagnosticsController
    let blocked: Bool
    @State private var visible = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            DiagnosticHeading(title: "构建耗时对比", symbol: "chart.bar.fill", color: .mintLeaf) {
                if model.activity == .builds {
                    ProgressView().controlSize(.small)
                    Button("停止", action: model.cancel)
                } else {
                    if model.groups != nil { Button("清除记录", action: model.resetBuilds).buttonStyle(.link) }
                    Button(model.groups == nil ? "读取构建记录" : "重新读取", action: model.loadBuilds)
                        .buttonStyle(SoftButtonStyle()).disabled(blocked || model.activity != nil)
                }
            }
            DiagnosticNote("仅从本机默认 DerivedData 的构建索引读取时间等元数据，每个目录最多 64 条。不读日志正文，不触发编译。重新读取将清空分组选择。")
            if let groups = model.groups {
                if groups.isEmpty {
                    DiagnosticNote("未找到可用的构建时间。自定义路径、未完成的构建、受限目录或不兼容的索引会跳过。")
                } else {
                    Picker("工程与方案", selection: $model.chosen) {
                        ForEach(model.series, id: \.self) { series in
                            let scheme = series.scheme.isEmpty ? "方案未知" : series.scheme
                            Text(scheme + " · " + series.project.lastPathComponent)
                                .lineLimit(1).truncationMode(.middle).tag(Optional(series))
                        }
                    }.onChange(of: model.chosen) { _, _ in
                        model.choices = [:]
                        model.comparable = false
                        visible = 8
                    }
                    if let series = model.chosen, let builds = groups[series] {
                        comparison(rows: builds)
                    }
                }
            }
        }.panelStyle()
    }

    private func comparison(rows: [DeveloperBuild]) -> some View {
        let report = BuildComparison(builds: rows, choices: model.choices)
        return VStack(alignment: .leading, spacing: 10) {
            DiagnosticNote("请只选成功且可比较的记录。把首次重建单独标出，调整前后各选至少 3 次增量构建。")
            ForEach(rows.prefix(visible)) { build in
                HStack {
                    Text(build.started.formatted(date: .abbreviated, time: .standard))
                    Spacer()
                    Text(seconds(build.duration)).fontWeight(.semibold)
                    Picker("记录分组", selection: Binding(get: { model.choices[build.id] ?? .skip }, set: { phase in
                        model.choices[build.id] = phase
                        model.comparable = false
                    })) {
                        ForEach(BuildComparison.Phase.allCases, id: \.self) { phase in
                            Text(phase.rawValue).tag(phase)
                        }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 275)
                        .accessibilityLabel("选择 " + build.started.formatted() + " 的分组")
                }.font(.callout).monospacedDigit()
            }
            if rows.count > visible {
                Button("再显示 \(min(8, rows.count - visible)) 条") { visible += 8 }.buttonStyle(.link)
            }
            Divider()
            if !report.cold.isEmpty {
                DiagnosticNote("首次重建  " + report.cold.map(seconds).joined(separator: "、"))
            }
            HStack {
                Text("调整前 \(report.before.count) 次  ·  中位数 " + seconds(report.beforeMedian))
                Spacer()
                Text("调整后 \(report.after.count) 次  ·  中位数 " + seconds(report.afterMedian))
            }.monospacedDigit()
            if report.tooEarly {
                DiagnosticNote("请检查分组顺序，调整后的构建应晚于所有调整前的构建。")
            } else if let change = report.changePercent {
                Toggle("确认项目、目标、配置与电源条件一致，工作量相近", isOn: $model.comparable)
                    .toggleStyle(.checkbox)
                if model.comparable {
                    let direction = change < 0 ? "缩短" : "增加"
                    Text(abs(change) < 0.05 ? "本组构建中位数基本持平" :
                            "本组构建中位数" + direction + String(format: " %.1f%%", abs(change)))
                        .fontWeight(.semibold).foregroundStyle(Color.ink)
                    DiagnosticNote("实际构建还受代码改动、索引预热和后台任务影响。该差异只反映所选样本。")
                }
            } else {
                DiagnosticNote("待验证 · 暂无足够的可比样本。")
            }
        }
    }

    private func seconds(_ duration: Double?) -> String {
        duration.map { String(format: "%.2f 秒", $0) } ?? "—"
    }
}

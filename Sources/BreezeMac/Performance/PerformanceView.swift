import AppKit
import BreezeCore
import ServiceManagement
import SwiftUI

enum PerformanceSection: String, CaseIterable {
    case speed = "智能提速", apps = "应用占用", startup = "登录与后台", tools = "系统维护"
}

struct PerformanceView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var monitor: SystemMonitor
    @State private var failure = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PerformanceSummary(monitor: monitor)
                HStack {
                    Picker("视图", selection: $store.performanceSection) {
                        ForEach(PerformanceSection.allCases, id: \.self) { section in
                            Text(section.rawValue).tag(section)
                        }
                    }.pickerStyle(.segmented).labelsHidden()
                        .frame(maxWidth: 396).accessibilityLabel("性能视图")
                    Spacer()
                    switch store.performanceSection {
                    case .speed:
                        Button("浏览器标签整理", systemImage: "square.on.square") { store.browserSheet = true }
                    case .apps:
                        Button("打开活动监视器", systemImage: "arrow.up.right.square") {
                            openUtility("com.apple.ActivityMonitor")
                        }
                    case .startup:
                        Button("管理登录项与扩展", systemImage: "slider.horizontal.3") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    case .tools:
                        Button("打开磁盘工具", systemImage: "arrow.up.right.square") {
                            openUtility("com.apple.DiskUtility")
                        }
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 13, weight: .medium))
                switch store.performanceSection {
                case .speed: SpeedPanel(speed: store.speed, session: store.speed.session, store: store)
                case .apps: AppUsagePanel(speed: store.speed)
                case .startup: StartupPanel()
                case .tools: MaintenancePanel()
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 8)
            .padding(.bottom, 30)
        }
        .alert("无法打开系统工具", isPresented: $failure) {
            Button("好", role: .cancel) {}
        } message: { Text("请在访达的「应用程序 → 实用工具」中打开。") }
    }

    private func openUtility(_ identifier: String) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
           NSWorkspace.shared.open(url) { return }
        failure = true
    }
}

private struct PerformanceSummary: View {
    @ObservedObject var monitor: SystemMonitor

    private var heat: String {
        switch monitor.sample.heat {
        case .nominal: return "温度正常"
        case .fair: return "略有升温"
        case .serious: return "温度偏高"
        case .critical: return "温度很高"
        @unknown default: return ""
        }
    }
    private var hot: Bool { monitor.sample.heat == .serious || monitor.sample.heat == .critical }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                LiveMetric(name: "CPU", symbol: "cpu", color: hot ? .coral : .breeze,
                           value: monitor.cpuReady ? monitor.cpu : nil,
                           caption: "\(ProcessInfo.processInfo.activeProcessorCount) 核心  ·  \(heat)",
                           history: monitor.cpuHistory)
                separator
                LiveMetric(name: "内存", symbol: "memorychip", color: .iris,
                           value: monitor.memoryReady ? monitor.memoryPercent : nil,
                           caption: monitor.memoryReady ?
                               "\(memorySize(monitor.memoryUsed)) / \(memorySize(monitor.memoryTotal))" : "无法读取",
                           history: monitor.memoryHistory)
                separator
                LiveMetric(name: "磁盘", symbol: "internaldrive", color: .mintLeaf,
                           value: monitor.diskTotal > 0 ? monitor.diskPercent : nil,
                           caption: monitor.diskTotal > 0 ? "\(Units.bytes(monitor.diskFree)) 可用" : "无法读取",
                           history: monitor.diskHistory)
            }.padding(.vertical, 17)
            Divider().padding(.horizontal, 20)
            HStack(spacing: 12) {
                Image(systemName: monitor.alertSymbol ?? "waveform.path.ecg")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(monitor.alertSymbol == nil ? Color.breeze : Color.coral)
                Text(monitor.advice).font(.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    if let pressure = monitor.pressure { Text("压力\(pressure.rawValue)") }
                    if monitor.memoryReady { Text("压缩 \(memorySize(monitor.sample.compressed))") }
                    if let swap = monitor.sample.swap { Text("交换 \(memorySize(swap))") }
                }.monospacedDigit().foregroundStyle(Color.subtle).lineLimit(1).minimumScaleFactor(0.86)
                Button(monitor.baseline == nil ? "记录当前值" : "重新记录") { monitor.captureBaseline() }
                    .buttonStyle(.link).fixedSize()
                    .disabled(monitor.recentCPU == nil || !monitor.memoryReady || monitor.diskTotal == 0)
                    .help("采集至少 3 次后可记录当前值。仅在这次运行期间保留。")
            }
            .font(.system(size: 12))
            .padding(.horizontal, 20).padding(.vertical, 13)
            .help("内存占用为估算值，已扣除可回收的页面。压力和交换用量仅在系统提供时显示。")
            if let baseline = monitor.baseline {
                HStack(spacing: 12) {
                    Text("较 \(baseline.date.formatted(date: .omitted, time: .standard))")
                        .foregroundStyle(Color.subtle)
                    Spacer(minLength: 0)
                    if let average = monitor.recentCPU {
                        Text("CPU \(String(format: "%+.1f", average - baseline.cpu)) 个百分点")
                    }
                    if monitor.memoryReady {
                        Text("内存 \(delta(monitor.memoryUsed - baseline.memory, format: memorySize))")
                    }
                    if monitor.diskTotal > 0 {
                        Text("可用空间 \(delta(monitor.diskFree - baseline.free, format: Units.bytes))")
                    }
                    Button { monitor.clearBaseline() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Color.subtle)
                        .accessibilityLabel("清除本次对比").help("清除本次对比")
                }
                .padding(.horizontal, 20).padding(.bottom, 13)
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.85).foregroundStyle(Color.ink)
                .help("CPU 比较最近 3 次采样均值。后台活动也会影响数据。")
            }
        }.panelStyle(padding: 0)
    }

    private var separator: some View {
        Divider().frame(height: 88)
    }

    private func delta(_ difference: Int64, format: (Int64) -> String) -> String {
        if difference == 0 { return "不变" }
        return (difference > 0 ? "+" : "−") + format(abs(difference))
    }
}

func memorySize(_ bytes: Int64) -> String {
    bytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
}

private struct LiveMetric: View {
    let name: String
    let symbol: String
    let color: Color
    let value: Double?
    let caption: String
    let history: [Double]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inspectedIndex: Int?

    private var inspected: Int? {
        guard let index = inspectedIndex, history.indices.contains(index) else { return nil }
        return index
    }

    var body: some View {
        let number = inspected.map { history[$0] } ?? value
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium)).foregroundStyle(color)
                Text(name).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 4)
                Text(number.map(Units.percent) ?? "—")
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit().foregroundStyle(inspected == nil ? Color.ink : color)
                    .contentTransition(.numericText())
                    .animation(reduceMotion || inspected != nil ? nil : .easeOut(duration: 0.24), value: number)
            }
            GeometryReader { box in
                trace.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            guard !history.isEmpty else { return }
                            let fraction = min(1, max(0, (point.x - 6) / max(1, box.size.width - 12)))
                            inspectedIndex = Int((fraction * CGFloat(history.count - 1)).rounded())
                        case .ended: inspectedIndex = nil
                        }
                    }
            }.frame(height: 46).accessibilityHidden(true)
            HStack(spacing: 4) {
                if let index = inspected {
                    Text("采样 \(index + 1) / \(history.count)")
                    Spacer(minLength: 4)
                    if let peak = history.max() { Text("峰值 " + Units.percent(peak)) }
                } else { Text(caption) }
            }
            .font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.subtle)
        }
        .lineLimit(1).minimumScaleFactor(0.85)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
        .accessibilityHint("最近 \(history.count) 次采样，最高使用率 \(history.max().map(Units.percent) ?? "暂不可用")")
    }

    // The scale stays fixed at 0–100%. Only sampled observations get a marker.
    private var trace: some View {
        Canvas { context, size in
            let inset: CGFloat = 6
            let width = max(0, size.width - 2 * inset)
            let height = max(0, size.height - 2 * inset)
            let guide = Color.subtle.opacity(0.23)
            var midline = Path()
            midline.move(to: CGPoint(x: inset, y: size.height / 2))
            midline.addLine(to: CGPoint(x: width + inset, y: size.height / 2))
            context.stroke(midline, with: .color(guide), style: StrokeStyle(lineWidth: 0.7, dash: [2, 3]))
            guard !history.isEmpty else { return }
            let points: [CGPoint] = history.enumerated().map { index, amount in
                let fraction = history.count == 1 ? 1 : CGFloat(index) / CGFloat(history.count - 1)
                return CGPoint(x: inset + width * fraction, y: inset + height * (1 - CGFloat(amount) / 100))
            }
            guard let first = points.first, let last = points.last else { return }
            var line = Path()
            line.move(to: first)
            for (a, b) in zip(points, points.dropFirst()) {
                let x = (a.x + b.x) / 2
                line.addCurve(to: b, control1: CGPoint(x: x, y: a.y), control2: CGPoint(x: x, y: b.y))
            }
            var area = line
            area.addLine(to: CGPoint(x: last.x, y: size.height))
            area.addLine(to: CGPoint(x: first.x, y: size.height))
            area.closeSubpath()
            let top = points.map(\.y).min() ?? 0
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.32), color.opacity(0.015)]),
                        startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            let point = inspected.map { points[$0] } ?? last
            if inspected != nil {
                var rule = Path()
                rule.move(to: CGPoint(x: point.x, y: 0))
                rule.addLine(to: CGPoint(x: point.x, y: size.height))
                context.stroke(rule, with: .color(color.opacity(0.6)), lineWidth: 1)
            }
            context.fill(Path(ellipseIn: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)),
                         with: .color(color.opacity(0.16)))
            context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)),
                         with: .color(color))
        }
    }
}

private struct AppUsagePanel: View {
    @ObservedObject var speed: SpeedController
    private enum Sort: String, CaseIterable { case memory = "内存", cpu = "CPU", name = "应用名称" }
    @State private var running: [AppUsage] = []
    @State private var query = ""
    @State private var sort: Sort = .memory
    @State private var pending: AppUsage?
    @State private var message: String?
    @State private var loaded = false

    private var filtered: [AppUsage] {
        running.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            .sorted {
                if sort == .memory, $0.bytes != $1.bytes { return ($0.bytes ?? -1) > ($1.bytes ?? -1) }
                if sort == .cpu, $0.cpu != $1.cpu { return ($0.cpu ?? -1) > ($1.cpu ?? -1) }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("运行中的应用").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink)
                if loaded {
                    Text(query.isEmpty ? "\(running.count)" : "\(filtered.count) / \(running.count)")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle).monospacedDigit()
                }
                Spacer()
                PerformanceSearch(title: "搜索应用", query: $query)
                Picker("排序", selection: $sort) {
                    ForEach(Sort.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
                }.frame(width: 130)
            }
            .padding(.bottom, 8)
            Text("每 3 秒更新，包含可读取的子进程。单核满载为 100%，多核时可超过 100%。")
                .foregroundStyle(Color.subtle).font(.system(size: 12)).padding(.bottom, 12)
            if let message {
                HStack {
                    Text(message)
                    Spacer()
                    Button { self.message = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("隐藏提示")
                }.font(.system(size: 12)).foregroundStyle(Color.breeze).padding(.bottom, 8)
            }
            if !loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 95)
            } else if filtered.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: query.isEmpty ? "waveform.path.ecg" : "magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                    Text(query.isEmpty ? "无法读取运行中的应用，可打开活动监视器查看" : "未找到匹配的应用")
                }.frame(maxWidth: .infinity, minHeight: 108).foregroundStyle(Color.subtle)
            } else {
                HStack(spacing: 14) {
                    column("名称", sort: .name)
                    Spacer()
                    column("CPU", sort: .cpu).frame(width: 74, alignment: .trailing)
                    column("内存", sort: .memory).frame(width: 98, alignment: .trailing)
                    Color.clear.frame(width: 66, height: 1)
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.subtle)
                .padding(.bottom, 6)
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { item in
                        Divider()
                        appRow(item)
                    }
                }
            }
        }
        .panelStyle()
        .task { await refresh() }
        .alert("退出「\(pending?.name ?? "")」？", isPresented: Binding(get: { pending != nil },
            set: { if !$0 { pending = nil } }), presenting: pending) { app in
            Button("取消", role: .cancel) {}
            Button("请求退出", role: .destructive) {
                speed.relieveSingle(app)
                message = "请按应用提示保存。操作结果和重新打开入口见「智能提速」。"
            }
        } message: { _ in Text("请先保存工作。应用可以拒绝退出，此操作不会强制结束进程。") }
    }

    private func column(_ title: String, sort option: Sort) -> some View {
        Button { sort = option } label: {
            HStack(spacing: 4) {
                Text(title)
                if sort == option {
                    Image(systemName: option == .name ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
            }.foregroundStyle(sort == option ? Color.breeze : Color.subtle)
        }.buttonStyle(.plain).help("按" + option.rawValue + "排序")
    }

    @ViewBuilder private func appRow(_ item: AppUsage) -> some View {
        HStack(spacing: 14) {
            if let icon = item.app.icon {
                Image(nsImage: icon).resizable().frame(width: 30, height: 30)
            } else {
                Image(systemName: "app").frame(width: 30, height: 30)
            }
            Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(item.cpu.map { String(format: "%.1f%%", $0) } ?? "—").frame(width: 74, alignment: .trailing)
                .foregroundStyle((item.cpu ?? 0) > 90 ? Color.coral : Color.ink)
            Text(item.bytes.map(memorySize) ?? "—").frame(width: 98, alignment: .trailing)
            if let reason = speed.reason(item) {
                Text(reason).font(.system(size: 12)).foregroundStyle(Color.subtle).frame(width: 66)
            } else {
                Button("退出") { pending = item }
                    .buttonStyle(SoftButtonStyle()).frame(width: 66).disabled(speed.busy)
            }
        }
        .font(.system(size: 13)).foregroundStyle(Color.ink)
        .monospacedDigit().frame(height: 50)
        .lineLimit(1).minimumScaleFactor(0.85)
        .help("进程 \(item.id) · 系统组件与非应用程序目录中的程序仅供查看。")
    }

    @MainActor private func refresh() async {
        var old: UsageSnapshot?
        while !Task.isCancelled {
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier > 1
            }
            let ids = apps.map(\.processIdentifier)
            let now = await Task.detached(priority: .utility) { UsageSnapshot.collect(ids) }.value
            guard !Task.isCancelled else { return }
            running = apps.filter { !$0.isTerminated }.map { app in
                let usage = now.resources(app.processIdentifier, after: old)
                return AppUsage(app: app, name: app.localizedName ?? (app.bundleIdentifier ?? "应用"),
                                cpu: usage.cpu, bytes: usage.bytes, launch: app.launchDate,
                                canQuit: AppUsage.isUserApplication(app), id: app.processIdentifier)
            }
            loaded = true
            let wait: UInt64 = old == nil ? 650_000_000 : 3_000_000_000
            old = now
            do { try await Task.sleep(nanoseconds: wait) } catch { return }
        }
    }
}

struct PerformanceSearch: View {
    let title: String
    @Binding var query: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
            TextField(title, text: $query).textFieldStyle(.plain).focused($focused)
                .accessibilityLabel(title)
            if !query.isEmpty {
                Button {
                    query = ""
                    focused = true
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.subtle) }
                    .buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }.font(.system(size: 13))
            .padding(.horizontal, 10).frame(width: 178, height: 29)
            .background(Color.subtle.opacity(0.09), in: Capsule())
            .overlay {
                Capsule().strokeBorder(focused ? Color.breeze.opacity(0.7) : .clear, lineWidth: 2)
                    .allowsHitTesting(false)
            }
    }
}

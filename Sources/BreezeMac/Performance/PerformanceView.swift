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
            VStack(alignment: .leading, spacing: 18) {
                PerformanceSummary(monitor: monitor)
                HStack {
                    Picker("视图", selection: $store.performanceSection) {
                        ForEach(PerformanceSection.allCases, id: \.self) { section in
                            Text(section.rawValue).tag(section)
                        }
                    }.pickerStyle(.segmented).frame(width: 395).labelsHidden()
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
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.breeze)
                switch store.performanceSection {
                case .speed: SpeedPanel(speed: store.speed, session: store.speed.session, store: store)
                case .apps: AppUsagePanel(speed: store.speed)
                case .startup: StartupPanel()
                case .tools: MaintenancePanel()
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 4)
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
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                MetricTile(name: "CPU", icon: "cpu", tint: hot ? .coral : .breeze,
                           value: monitor.cpuReady ? Units.percent(monitor.cpu) : "—",
                           caption: "\(ProcessInfo.processInfo.activeProcessorCount) 核心  ·  \(heat)",
                           history: monitor.cpuHistory)
                MetricTile(name: "内存", icon: "memorychip", tint: .iris,
                           value: monitor.memoryReady ? Units.percent(monitor.memoryPercent) : "—",
                           caption: monitor.memoryReady ?
                              "\(memorySize(monitor.memoryUsed)) / \(memorySize(monitor.memoryTotal))" : "无法读取",
                           history: monitor.memoryHistory)
                MetricTile(name: "磁盘", icon: "internaldrive", tint: .ocean,
                           value: monitor.diskTotal > 0 ? Units.percent(monitor.diskPercent) : "—",
                           caption: monitor.diskTotal > 0 ? "\(Units.bytes(monitor.diskFree)) 可用" : "无法读取",
                           history: monitor.diskHistory)
            }
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg").font(.system(size: 16, weight: .medium))
                Text(monitor.advice).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink)
                Spacer(minLength: 4)
                if let pressure = monitor.pressure { Text("压力\(pressure.rawValue)") }
                if monitor.memoryReady { Text("压缩 \(memorySize(monitor.sample.compressed))") }
                if let swap = monitor.sample.swap { Text("交换 \(memorySize(swap))") }
                Divider().frame(height: 12)
                Button(monitor.baseline == nil ? "记录当前值" : "重新记录") { monitor.captureBaseline() }
                    .buttonStyle(.plain).fontWeight(.semibold)
                    .disabled(monitor.recentCPU == nil || !monitor.memoryReady || monitor.diskTotal == 0)
                    .help("采集至少 3 次后，可记录当前值并在退出应用或清理磁盘后回来查看变化。仅在本次运行期间保留。")
            }
            .font(.system(size: 12))
            .lineLimit(1).minimumScaleFactor(0.85)
            .padding(.horizontal, 16).frame(minHeight: 42)
            .foregroundStyle(Color.breeze)
            .background(Color.tide, in: RoundedRectangle(cornerRadius: 13))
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
                        .buttonStyle(.plain).foregroundStyle(Color.subtle).help("清除本次对比")
                }
                .padding(.horizontal, 8)
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.85).foregroundStyle(Color.ink)
                .help("CPU 比较最近 3 次采样均值。数据会受后台活动影响，只表示观测到的变化。")
            }
        }
    }

    private func delta(_ difference: Int64, format: (Int64) -> String) -> String {
        if difference == 0 { return "不变" }
        return (difference > 0 ? "+" : "−") + format(abs(difference))
    }
}

func memorySize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
}

private struct MetricTile: View {
    let name: String
    let icon: String
    let tint: Color
    let value: String
    let caption: String
    let history: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(name, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            HStack(spacing: 12) {
                Text(value).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Color.ink)
                trace.frame(minWidth: 32, maxWidth: .infinity, minHeight: 32, maxHeight: 32)
                    .accessibilityHidden(true)
            }
            Text(caption).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
        }
        .lineLimit(1).minimumScaleFactor(0.82)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelStyle(padding: 16)
        .accessibilityElement(children: .combine)
        .help("显示\(name)使用率及最近 \(history.count) 次采样")
    }

    private var trace: some View {
        Canvas { context, size in
            guard !history.isEmpty else { return }
            let points = history.enumerated().map { index, amount in
                CGPoint(x: 2 + (size.width - 5) * CGFloat(index) / CGFloat(max(1, history.count - 1)),
                        y: 3 + (size.height - 7) * (1 - amount / 100))
            }
            guard let first = points.first, let last = points.last else { return }
            var path = Path()
            path.move(to: first)
            for (a, b) in zip(points, points.dropFirst()) {
                let x = (a.x + b.x) / 2
                path.addCurve(to: b, control1: CGPoint(x: x, y: a.y), control2: CGPoint(x: x, y: b.y))
            }
            context.stroke(path, with: .color(tint), lineWidth: 1.8)
            path.addLine(to: CGPoint(x: last.x, y: size.height))
            path.addLine(to: CGPoint(x: first.x, y: size.height))
            path.closeSubpath()
            context.fill(path, with: .linearGradient(Gradient(colors: [tint.opacity(0.23), .clear]),
                                                      startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
            context.fill(Path(ellipseIn: CGRect(x: last.x - 2.6, y: last.y - 2.6, width: 5.2, height: 5.2)),
                         with: .color(tint))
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
                Text("\(running.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
                Spacer()
                TextField("搜索应用", text: $query).frame(width: 140)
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
                    Button { self.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.font(.system(size: 12)).foregroundStyle(Color.breeze).padding(.bottom, 8)
            }
            if !loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 95)
            } else if filtered.isEmpty {
                Text(query.isEmpty ? "未获取到运行中的应用，可打开活动监视器查看。" : "未找到匹配的应用")
                    .frame(maxWidth: .infinity, minHeight: 95).foregroundStyle(Color.subtle)
            } else {
                HStack(spacing: 14) {
                    Text("名称")
                    Spacer()
                    Text("CPU").frame(width: 74, alignment: .trailing)
                    Text("内存").frame(width: 98, alignment: .trailing)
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

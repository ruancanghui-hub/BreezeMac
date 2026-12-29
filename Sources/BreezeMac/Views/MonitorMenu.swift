import SwiftUI

struct MonitorMenu: View {
    @AppStorage("pressureIcon") private var alerts = true
    @ObservedObject var store: AppStore
    @ObservedObject var monitor: SystemMonitor
    @Environment(\.openWindow) private var open

    private func navigate(_ page: Page) {
        store.page = page
        open(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Button { navigate(.home) } label: {
                    HStack(spacing: 9) {
                        BrandIcon().frame(width: 27, height: 27)
                        Text("BreezeMac").font(.system(size: 16, weight: .bold, design: .rounded))
                    }
                }.buttonStyle(.plain).help("打开主窗口")
                Spacer()
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power").frame(width: 26, height: 26) }
                    .buttonStyle(.plain).disabled(store.moving).help("退出 BreezeMac").accessibilityLabel("退出 BreezeMac")
            }
            VStack(spacing: 16) {
                metric("CPU", "cpu", monitor.cpuReady ? Units.percent(monitor.cpu) : "—", monitor.cpu, .blue, .performance)
                metric("内存", "memorychip", monitor.memoryReady ? memorySize(monitor.memoryUsed) : "—", monitor.memoryPercent, .indigo, .performance)
                metric("磁盘", "internaldrive", monitor.diskTotal > 0 ? "可用 " + Units.bytes(monitor.diskFree) : "—", monitor.diskPercent, .teal, .map)
            }.panelStyle(padding: 15)
            Label(monitor.advice, systemImage: "waveform.path.ecg").font(.callout).foregroundStyle(Color.subtle)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                navigate(.home)
                store.start(.care)
            } label: {
                Label("一键省心清理", systemImage: "sparkles").frame(maxWidth: .infinity)
            }.buttonStyle(AccentButtonStyle()).disabled(store.busy)
                .help("将已退出应用的可重建旧缓存移入废纸篓，同时检查内存与网络。")
            HStack {
                Button("智能提速") { store.diagnose(); navigate(.performance) }.buttonStyle(SoftButtonStyle())
                Spacer()
                Button(store.active == nil ? "智能体检" : "查看进度") {
                    navigate(store.active?.page ?? .home)
                    if !store.busy { store.start(.smart) }
                }.buttonStyle(SoftButtonStyle())
            }
            Button {
                navigate(.network)
                store.network.quickRequested = true
            } label: {
                Label("一键网络加速", systemImage: "wifi").frame(maxWidth: .infinity)
            }.buttonStyle(SoftButtonStyle()).help("打开网络调优，按当前场景检查和加速。")
            Divider()
            Toggle("高负载时切换菜单栏图标", isOn: $alerts).font(.callout).toggleStyle(.switch)
                .controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(18).frame(width: 320).foregroundStyle(Color.ink).tint(.breeze)
    }

    private func metric(_ title: String, _ icon: String, _ value: String, _ ratio: Double, _ color: Color,
                        _ page: Page) -> some View {
        Button { navigate(page) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(color).font(.system(size: 17)).frame(width: 21)
                VStack(spacing: 6) {
                    HStack {
                        Text(title).fontWeight(.medium)
                        Spacer()
                        Text(value).monospacedDigit().foregroundStyle(Color.subtle)
                    }
                    GeometryReader { geo in
                        Capsule().fill(color.opacity(0.12)).overlay(alignment: .leading) {
                            Capsule().fill(color).frame(width: geo.size.width * max(0, min(1, ratio / 100)))
                        }
                    }.frame(height: 5)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help("打开" + page.rawValue)
    }
}

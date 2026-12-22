import AppKit
import BreezeCore
import SwiftUI

@MainActor
struct LoadedQualityPanel: View {
    let blocked: Bool
    @Binding var running: Bool
    let onCapacity: (LinkCapacity?) -> Void
    @State private var confirming = false
    @State private var active: LoadedQualityTest?
    @State private var task: Task<Void, Never>?
    @State private var latest: LoadedQuality?
    @State private var previous: LoadedQuality?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "speedometer", color: .iris)
                VStack(alignment: .leading, spacing: 4) {
                    Text("满载测速").font(.system(size: 15, weight: .semibold))
                    Text(active == nil
                         ? "测试上传、下载和网络繁忙时的响应。会消耗大量流量。"
                         : "正在使用系统工具上传和下载，最长 45 秒。")
                        .font(.system(size: 12)).foregroundStyle(Color.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if active != nil {
                    ProgressView().controlSize(.small)
                    Button("停止", action: stop).buttonStyle(SoftButtonStyle())
                } else {
                    Button(latest == nil ? "开始测速…" : "复测…") { confirming = true }
                        .buttonStyle(SoftButtonStyle()).fixedSize().disabled(blocked || running)
                }
            }
            if let message {
                Text(message).font(.system(size: 12)).foregroundStyle(Color.coral)
            } else if let latest, active == nil {
                Divider()
                HStack(spacing: 10) {
                    metric("下载", "Mbps", \.downloadMbps, latest)
                    metric("上传", "Mbps", \.uploadMbps, latest)
                    metric("负载响应", "RPM", \.rpm, latest)
                    metric("空闲时延", "ms", \.idleMilliseconds, latest)
                }
                Text(latest.suggestion).font(.system(size: 12)).foregroundStyle(Color.subtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .panelStyle()
        .alert("开始满载测速？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("开始测速", action: start).disabled(blocked || running)
        } message: {
            Text("macOS 会向测速服务器上传和下载测试数据，可能消耗数 GB 流量，暂时影响视频通话、游戏和同一网络的其他设备。建议避开手机热点和按量计费网络。可随时停止。")
        }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in stop() }
    }

    private func metric(_ name: String, _ unit: String, _ key: KeyPath<LoadedQuality, Double?>,
                        _ result: LoadedQuality) -> some View {
        func value(_ reading: LoadedQuality) -> String {
            guard let number = reading[keyPath: key] else { return "—" }
            if number > 0 && number < 0.1 { return "<0.1" }
            return number.formatted(.number.precision(.fractionLength(0...1)))
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(name) · \(unit)").foregroundStyle(Color.subtle)
            Text(value(result)).font(.system(size: 21, weight: .semibold, design: .rounded))
            if let previous { Text("上次 \(value(previous))").foregroundStyle(Color.subtle) }
        }
        .font(.system(size: 12)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func start() {
        guard !blocked, !running, active == nil else { return }
        let test = LoadedQualityTest()
        active = test
        running = true
        message = nil
        task = Task {
            defer {
                if active === test {
                    active = nil
                    running = false
                    task = nil
                }
            }
            do {
                let startLink = await NetworkLinkProbe.collect()
                try Task.checkCancellation()
                let result = try await test.measure()
                let endLink = await NetworkLinkProbe.collect()
                guard active === test else { return }
                onCapacity(LinkCapacity(quality: result, start: startLink, end: endLink))
                previous = latest
                latest = result
            } catch {
                guard active === test else { return }
                switch error {
                case LoadedQualityTest.Failure.unavailable:
                    message = "无法启动 macOS 测速工具。可先使用网页响应测试。"
                case LoadedQualityTest.Failure.timedOut:
                    message = "测速超过 45 秒，已停止。请检查连接后重试。"
                default:
                    message = "系统未返回有效测速结果。请检查网络或稍后重试。"
                }
            }
        }
    }

    private func stop() {
        guard let active else { return }
        self.active = nil
        active.cancel()
        task?.cancel()
        task = nil
        running = false
        message = "已停止测速。"
    }
}

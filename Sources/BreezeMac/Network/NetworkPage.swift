import SwiftUI
import BreezeCore

struct NetworkPage: View {
    @ObservedObject var model: NetworkController
    @ObservedObject var vpn: VPNRouteController
    @ObservedObject var speed: SpeedController
    let openBrowser: () -> Void
    @ObservedObject private var maintenance = MaintenanceSession.shared
    @State private var testingLoad = false
    @State private var testingTraffic = false
    @State private var confirmDNS = false
    @State private var details = false

    private var blocked: Bool { vpn.busy || testingLoad || testingTraffic || maintenance.running != nil }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                panels
            }
            .onChange(of: model.measuring) { _, now in
                if now { proxy.scrollTo("networkTop", anchor: .top) }
            }
        }
        .onChange(of: vpn.busy) { _, active in
            if !active && model.link == nil { model.readLink() }
        }
        .onAppear { model.enter(); runRequested() }
        .onChange(of: model.quickRequested) { _, _ in runRequested() }
        .sheet(item: $model.quickReview) { review in
            QuickReviewSheet(review: review, model: model, speed: speed, session: speed.session).tint(.breeze)
        }
        .onDisappear { model.leave() }
    }

    private func runRequested() {
        guard model.quickRequested else { return }
        model.quickRequested = false
        guard !blocked, !model.busy, !speed.busy, !speed.session.busy else { return }
        model.boost(model.goal, speed: speed, quick: true)
    }

    private var panels: some View {
        VStack(alignment: .leading, spacing: 16) {
            hero.id("networkTop")
            if let meter = model.quickResult?.meter, !model.measuring {
                QuickMeterView(meter: meter)
            }
            if let message = model.message {
                Label(message, systemImage: "info.circle").font(.callout).foregroundStyle(Color.subtle)
            }
            if !model.measuring {
                NetworkBoostActions(model: model, speed: speed, session: speed.session, blocked: blocked || model.busy)
                if let plan = model.plan {
                    NetworkBoostPanel(plan: plan, model: model, speed: speed, session: speed.session,
                                      blocked: blocked || model.busy).id(plan.id)
                }
            }
            if let result = model.current, !model.measuring {
                results(result)
            }
            if let plan = model.plan, plan.rows == nil {
                HStack(spacing: 14) {
                    Button("查看活动监视器") { model.openActivityMonitor() }
                    Button("整理浏览器标签", action: openBrowser)
                    Spacer()
                }.buttonStyle(.link).font(.callout).padding(.horizontal, 4)
            }
            VPNRoutePanel(vpn: vpn, blocked: model.busy || testingLoad || testingTraffic || maintenance.running != nil,
                          resetMeasurements: model.resetForRouteChange)
            linkCard
            TrafficPanel(speed: speed, session: speed.session,
                         blocked: vpn.busy || model.busy || testingLoad || maintenance.running != nil,
                         running: $testingTraffic,
                         recheck: model.current == nil ? nil : { model.start() })
            LoadedQualityPanel(blocked: vpn.busy || model.busy || testingTraffic || maintenance.running != nil,
                               running: $testingLoad, onCapacity: model.rememberCapacity)
        }
        .padding(.horizontal, 30).padding(.top, 8).padding(.bottom, 28)
        .alert("刷新 DNS 缓存并复测？", isPresented: $confirmDNS) {
            Button("取消", role: .cancel) {}
            Button("继续并授权") { model.repair() }.disabled(blocked || model.busy)
        } message: {
            Text("仅当其他网站也无法解析时再尝试。macOS 会要求管理员授权，清空本机解析缓存，首次访问可能更慢。不会更换 DNS 服务器。刷新成功后将重新检测 Apple 和 Microsoft 的网页响应。")
        }
    }

    private var headline: String {
        if model.repairing { return "正在刷新 DNS 缓存" }
        if let stage = model.boostStage { return stage }
        if let round = model.round {
            return round == 0 ? "正在读取网络状态" : "正在检测 · 第 \(round) 轮 / \(WebCheck.rounds)"
        }
        if let summary = model.quickResult { return summary.title }
        if let plan = model.plan, !plan.linkConsistent { return "网络状态已变化" }
        if let evidence = model.plan?.evidence { return evidence.rawValue }
        if let plan = model.plan, plan.canAct, let rows = plan.rows, !rows.isEmpty {
            return "发现 \(rows.count) 个持续占网的应用"
        }
        return model.current?.title ?? "网络智能提速"
    }

    private var guidance: String {
        if model.busy { return "请保持当前连接。只会处理已允许的项目。" }
        if let summary = model.quickResult { return summary.detail }
        if model.current == nil {
            switch model.goal {
            case .browsing: return "检查本机带宽和 VPN 线路，优先缩短网页等待时间。"
            case .call: return "优先释放上传带宽，会议期间保持当前 VPN 节点。"
            case .download: return "排查后台下载，获准后用实际下载速度验证 VPN 线路。"
            }
        }
        if let plan = model.plan {
            if !plan.linkConsistent { return "请在连接稳定后重新检测。本次不会建议退出应用。" }
            if plan.evidence != nil { return "对比两站网页响应中位数。站点负载、缓存和信号变化也会影响结果。" }
            if plan.canAct, let rows = plan.rows, !rows.isEmpty { return "先在原应用暂停传输，也可以勾选闲置应用，确认退出后自动复测。" }
        }
        return model.current?.advice ?? model.goal.hint
    }

    private var hero: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text(headline).font(.system(size: 25, weight: .bold)).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                Text(guidance)
                    .font(.system(size: 14)).foregroundStyle(Color.subtle).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.busy {
                    Picker("优先场景", selection: $model.goal) {
                        ForEach(NetworkGoal.allCases, id: \.self) { goal in Text(goal.rawValue).tag(goal) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 348)
                        .help(model.goal.hint)
                        .onChange(of: model.goal) { _, _ in model.clear() }
                }
                HStack(spacing: 12) {
                    if model.measuring {
                        ProgressView().controlSize(.small)
                        if vpn.busy && VPNRouteController.changeInFlight && !vpn.canCancel {
                            Text("正在核对线路，请稍候").font(.callout)
                        } else {
                            Button("停止") { model.cancel() }.buttonStyle(SoftButtonStyle())
                        }
                    } else if model.repairing {
                        ProgressView().controlSize(.small)
                        Text("请在 macOS 授权窗口中确认。").font(.callout)
                    } else {
                        Button { model.boost(model.goal, speed: speed, quick: true) } label: {
                            Label("一键智能加速", systemImage: "bolt.fill")
                                .frame(minHeight: 38)
                        }.buttonStyle(AccentButtonStyle()).disabled(blocked || speed.busy || speed.session.busy)
                            .help("检查网卡、应用与 VPN，按允许范围加速并验证。快捷键 ⇧⌘0。")
                        Button("仅测网页") { model.start() }.buttonStyle(SoftButtonStyle()).disabled(blocked)
                        if let report = model.current, let link = model.link, report.canRefreshDNS(on: link) {
                            Button("刷新 DNS 并复测…") { confirmDNS = true }
                                .buttonStyle(SoftButtonStyle()).disabled(blocked || model.updating)
                        }
                    }
                }.padding(.top, 4)
                HStack(spacing: 10) {
                    if let grant = model.quickGrant {
                        Text("已记住「\(grant.goal.rawValue)」授权 · 仅本次运行")
                        Button("清除授权") { model.forgetQuickGrant() }.buttonStyle(.link)
                            .disabled(model.busy || vpn.busy)
                    } else {
                        Text("Apple 和 Microsoft 各测 3 次。首次更改前请你确认。")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Color.subtle)
                .help("使用 HTTPS 请求响应头。仅经允许后试用候选线路或请求应用正常退出。")
            }
            Spacer(minLength: 0)
            SignalArtwork(measuring: model.measuring)
                .frame(width: 162, height: 134)
        }
        .padding(.vertical, 19).padding(.horizontal, 24)
        .background {
            ZStack {
                Color.panel
                LinearGradient(colors: [.clear, Color.breeze.opacity(0.05), Color.iris.opacity(0.13)],
                               startPoint: .leading, endPoint: .trailing)
                RadialGradient(colors: [Color.cyan.opacity(0.18), .clear],
                               center: UnitPoint(x: 0.8, y: 0.7), startRadius: 0, endRadius: 168)
            }
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .panelStyle(padding: 0)
    }

    private func results(_ result: NetworkAssessment) -> some View {
        let check = result.check
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("网页响应", systemImage: "globe").font(.system(size: 15, weight: .semibold))
                Text(check.date.formatted(date: .omitted, time: .standard)).foregroundStyle(Color.subtle)
                Spacer()
                Text("成功 \(check.successful) / \(check.readings.count)").monospacedDigit()
                    .foregroundStyle(check.successful == check.readings.count ? Color.mintLeaf : Color.coral)
                Button("清除结果") { model.clear() }.buttonStyle(.link).disabled(model.busy)
            }
            HStack(spacing: 18) {
                timing("响应总耗时", check.response, .breeze, "从发起请求到收到响应头，包含解析和建连。")
                Divider().frame(height: 47)
                timing("DNS 解析", check.lookup, .iris, "受系统缓存影响。代理连接或系统未返回时不显示。")
                Divider().frame(height: 47)
                timing("建立连接", check.connection, .ocean, "可能含 TLS 握手，代理连接或系统未返回时不显示。")
            }
            if let previous = model.previous, model.plan == nil {
                HStack(spacing: 10) {
                    Text("上次 \(previous.check.successful)/\(previous.check.readings.count) 成功 · \(ms(previous.check.response))")
                    if let delta = model.difference {
                        Text(deltaText(delta)).foregroundStyle(abs(delta) < 1 ? Color.subtle : delta < 0 ? Color.mintLeaf : Color.coral)
                            .fontWeight(.medium)
                    } else {
                        Text("样本或网络条件不一致，暂不比较耗时")
                    }
                }.font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.subtle)
            }
            Divider()
            DisclosureGroup(isExpanded: $details) {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(WebTarget.allCases) { target in
                        HStack {
                            Text(target.rawValue).frame(minWidth: 147, alignment: .leading)
                            ForEach(Array(check.site(target).readings.enumerated()), id: \.offset) { _, sample in
                                Text(sample.failure?.rawValue ?? ms(sample.responseMS))
                                    .foregroundStyle(sample.failure == nil ? Color.ink : Color.coral)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                    }
                    Text("响应含 DNS 和连接时间。系统缓存、代理和站点负载会影响结果，建议在同一网络下复测。")
                        .foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 8).font(.system(size: 12)).monospacedDigit()
            } label: {
                Text("各站明细 · 仅统计成功样本的中位数，缺失读数显示为横线")
                    .font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
        }.panelStyle()
    }

    private func timing(_ title: String, _ value: Double?, _ color: Color, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.subtle)
            Text(ms(value)).font(.system(size: 23, weight: .semibold, design: .rounded))
                .foregroundStyle(value == nil ? Color.subtle : color).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine).help(hint)
    }

    private func ms(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value < 1 ? "<1 ms" : String(format: "%.0f ms", value)
    }

    private func deltaText(_ delta: Double) -> String {
        if abs(delta) < 1 { return "本次变化小于 1 ms" }
        return "本次" + (delta < 0 ? "缩短 " : "增加 ") + ms(abs(delta))
    }

    private var linkCard: some View {
        let link = model.link ?? NetworkLinkSnapshot()
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                SymbolTile(symbol: link.interface == .wifi ? "wifi" : "network", color: .ocean)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.updating ? "正在读取本机连接" : link.title)
                        .font(.system(size: 15, weight: .semibold))
                    Text(model.updating ? "此步骤仅查看本机状态。" : link.advice).font(.system(size: 12))
                        .foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { model.readLink() } label: { Image(systemName: "arrow.clockwise").frame(width: 24, height: 24) }
                    .buttonStyle(.plain).foregroundStyle(Color.breeze).disabled(model.updating || model.busy || vpn.busy)
                    .accessibilityLabel("刷新本机网络状态").help("刷新本机网络状态")
                Button("网络设置") { model.openSettings() }.buttonStyle(SoftButtonStyle()).fixedSize()
            }
            Divider()
            HStack(spacing: 14) {
                field("连接", link.interface == .unknown ? "—" : link.interface.rawValue)
                if link.interface == .wifi && (link.rssi != nil || link.transmitMbps != nil) {
                    field("信号", link.rssi.map { "\($0) dBm" } ?? "—")
                    field("信噪比", link.signalToNoise.map { "\($0) dB" } ?? "—")
                    field("链路速率", link.transmitMbps.map { String(format: "%.0f Mbps", $0) } ?? "—")
                        .help("Mac 与无线接入点间的发送速率，实际互联网速度受多种因素影响。")
                } else {
                    if link.interface == .wifi {
                        field("无线信号", "暂不可读").help("系统未提供无线信号数据，可打开无线诊断。")
                    }
                    field("DNS 支持", link.supportsDNS.map { $0 ? "支持" : "未报告" } ?? "—")
                    field("低数据模式", link.isConstrained.map { $0 ? "已开" : "未开" } ?? "—")
                }
                field("系统代理", link.proxyEnabled.map { $0 ? "已配置" : "未开启" } ?? "暂不可读")
                    .help("检查默认网页、SOCKS、自动配置及发现开关，不判断 VPN 状态。")
                Button("无线诊断") { model.wirelessDiagnostics() }.buttonStyle(.link).fixedSize()
            }
        }.panelStyle()
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 12)).foregroundStyle(Color.subtle)
            Text(value).font(.system(size: 14, weight: .semibold)).monospacedDigit()
        }.lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }
}

/// Decorative signal mark, not a live gauge.
private struct SignalArtwork: View {
    let measuring: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { index in
                let side = CGFloat(92 + 30 * index)
                Circle().stroke(Color.breeze.opacity(0.14 - Double(index) * 0.035), lineWidth: 1)
                    .frame(width: side, height: side)
            }
            Circle().fill(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.21 : 0.75), .white.opacity(scheme == .dark ? 0.04 : 0.27)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Circle().stroke(.white.opacity(scheme == .dark ? 0.25 : 0.7), lineWidth: 1))
                .frame(width: 90, height: 90)
                .shadow(color: Color.breeze.opacity(0.16), radius: 12, y: 8)
            Image(systemName: "wifi").font(.system(size: 49, weight: .bold))
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.17, green: 0.76, blue: 1),
                                                         Color(red: 0.04, green: 0.39, blue: 0.93), .indigo],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                .symbolEffect(.variableColor.iterative, isActive: measuring && !still)
        }.accessibilityHidden(true)
    }
}

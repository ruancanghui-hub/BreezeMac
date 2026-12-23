import BreezeCore
import SwiftUI

struct VPNRoutePanel: View {
    @ObservedObject var vpn: VPNRouteController
    let blocked: Bool
    let resetMeasurements: () -> Void
    @State private var showingNodes = false
    @State private var query = ""
    @State private var approving = false
    @State private var undoing = false
    @State private var forgetting = false
    private var disabled: Bool { blocked || vpn.busy }
    private var reading: Bool { vpn.inventory != nil || vpn.outcome != nil || !vpn.manual.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "shield.lefthalf.filled", color: .iris)
                VStack(alignment: .leading, spacing: 4) {
                    Text("VPN 线路优选").font(.system(size: 15, weight: .semibold))
                    Text(summary).font(.system(size: 12)).foregroundStyle(Color.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                if vpn.busy {
                    ProgressView().controlSize(.small)
                    if vpn.canCancel {
                        Button("停止") { vpn.stop() }.buttonStyle(SoftButtonStyle())
                    }
                } else if !reading {
                    Button("手动对比") { vpn.measureManually() }.buttonStyle(.link)
                        .help("适用于其他 VPN。先测当前线路，在原应用手动切换后回来复测。").disabled(blocked)
                    Button("读取线路") { vpn.read() }.buttonStyle(SoftButtonStyle())
                        .help("只从本机正在运行的 Clash Verge 读取手动策略组，不发起外网测速。").disabled(blocked)
                } else if !vpn.canUndo {
                    Button("收起") { vpn.finish() }.buttonStyle(.link)
                }
            }
            if let message = vpn.message {
                Text(message).font(.callout).foregroundStyle(Color.subtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result = vpn.outcome {
                Divider()
                verdict(result)
            } else if let baseline = vpn.manual.first {
                Divider()
                response(baseline, vpn.manual.count == 2 ? vpn.manual.last : nil)
                if !vpn.busy {
                    HStack {
                        Text(vpn.manual.count == 1 ? "请在原 VPN 应用中换线路，保持 Wi-Fi 或网线不变。" : "网页耗时含解析、连接和站点响应。")
                            .font(.callout).foregroundStyle(Color.subtle)
                        Spacer()
                        Button(vpn.manual.count == 1 ? "切换后复测" : "重新对比") {
                            resetMeasurements()
                            vpn.measureManually()
                        }.buttonStyle(SoftButtonStyle()).disabled(disabled)
                    }
                }
            } else if let list = vpn.inventory {
                if let group = vpn.selected {
                    Divider()
                    configuration(list, group)
                    if let plan = vpn.plan { trials(plan) }
                } else {
                    Button("手动对比网页响应") { vpn.measureManually() }.buttonStyle(.link).disabled(disabled)
                }
            }
        }
        .panelStyle()
        .alert("试用推荐节点？", isPresented: $approving) {
            Button("取消", role: .cancel) {}
            Button("切换并验证") {
                if let plan = vpn.plan, !disabled {
                    resetMeasurements()
                    vpn.apply(plan)
                }
            }.disabled(disabled)
        } message: {
            if let plan = vpn.plan, let best = plan.recommended {
                Text("「\(plan.choice.group.name)」将从「\(plan.choice.group.current)」切到「\(best.name)」。出口 IP 和地区可能改变，通话或登录可能受影响。只使用你信任的节点。\n\n切换前后各测 6 次网页响应。两个站点未同时明显改善就尝试恢复。验证期间请保持应用开启。")
            }
        }
        .alert("恢复原节点？", isPresented: $undoing) {
            Button("取消", role: .cancel) {}
            Button("恢复") {
                resetMeasurements()
                vpn.undo()
            }.disabled(disabled)
        } message: {
            Text("将恢复「\(vpn.undoReceipt?.choice.group.current ?? "")」。若当前选择已改变，将保留你的新选择。")
        }
        .alert("结束本次对比？", isPresented: $forgetting) {
            Button("取消", role: .cancel) {}
            Button("结束对比") { vpn.finish() }
        } message: {
            Text("保留当前配置并清除本次恢复记录。以后仍可在 Clash Verge 手动选择原节点。")
        }
    }

    private var summary: String {
        if let progress = vpn.progress { return progress }
        if let result = vpn.outcome {
            switch result.status {
            case .retained: return "已保留新节点，可在本次运行期间恢复。"
            case .restored: return "未确认改善，已恢复试用前的节点。"
            case .unconfirmed: return "恢复未确认，请在 Clash Verge 中核对节点。"
            }
        }
        if !vpn.manual.isEmpty { return "手动对比 · 通过当前连接测试 Apple 和 Microsoft 的网页响应。" }
        if let list = vpn.inventory {
            let mode = list.mode == "global" ? "全局模式" : list.mode == "rule" ? "规则模式" : "直连模式"
            let tun = list.tun.map { $0 ? "TUN 已开启" : "TUN 未开启" } ?? "TUN 未知"
            return "Clash Verge  ·  \(mode)  ·  \(tun)"
        }
        return "比较 Clash Verge 节点的延迟和波动。其他 VPN 可手动对比。"
    }

    private func configuration(_ list: VergeInventory, _ group: VergeGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("策略组").font(.caption).foregroundStyle(Color.subtle)
                    Picker("策略组", selection: Binding(get: { group.name }, set: vpn.pickGroup)) {
                        ForEach(list.groups) { choice in Text(choice.name).tag(choice.name) }
                    }
                    .labelsHidden().frame(maxWidth: 210).disabled(disabled || list.groups.count == 1)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("当前节点").font(.caption).foregroundStyle(Color.subtle)
                    Text(group.current).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        .help(group.current)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button("候选 \(vpn.candidates.count)/3") { query = ""; showingNodes = true }
                    .buttonStyle(SoftButtonStyle()).disabled(disabled)
                    .popover(isPresented: $showingNodes) { nodePicker(group) }
            }
            if vpn.plan == nil {
                Text(vpn.candidates.isEmpty ? "请先选择信任的候选节点。" : vpn.candidates.joined(separator: "   ·   "))
                    .font(.callout).foregroundStyle(Color.ink).lineLimit(3)
                    .help(vpn.candidates.joined(separator: "\n"))
            }
            HStack(spacing: 12) {
                Text("每条线路向 Apple 和 Microsoft 各测试 3 次。仅测所选节点，比较时不切换。")
                    .font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("刷新", action: vpn.read).buttonStyle(.link).disabled(disabled)
                Button(vpn.plan == nil ? "比较线路" : "重新比较", action: vpn.compare)
                    .buttonStyle(SoftButtonStyle()).disabled(disabled || vpn.candidates.isEmpty)
            }
        }
    }

    private func nodePicker(_ group: VergeGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("选择信任的节点").font(.headline)
                Spacer()
                Button("清空") {
                    for node in vpn.candidates { vpn.toggle(node) }
                }.buttonStyle(.link)
                Button("完成") { showingNodes = false }.keyboardShortcut(.defaultAction)
            }
            TextField("搜索节点", text: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(group.nodes.filter { $0 != group.current &&
                        (query.isEmpty || $0.localizedCaseInsensitiveContains(query)) }, id: \.self) { node in
                        let on = vpn.candidates.contains(node)
                        Toggle(isOn: Binding(get: { on }, set: { _ in vpn.toggle(node) })) {
                            Text(node).lineLimit(2)
                        }.toggleStyle(.checkbox).disabled(!on && vpn.candidates.count >= 3)
                    }
                }
            }
            Text("已选 \(vpn.candidates.count)/3 · 初始顺序参考客户端最近的延迟记录。")
                .font(.callout).foregroundStyle(Color.subtle)
        }.padding(18).frame(width: 360, height: 340)
    }

    private func trials(_ plan: RoutePlan) -> some View {
        let best = plan.recommended
        return VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack(spacing: 8) {
                Text("节点").frame(maxWidth: .infinity, alignment: .leading)
                Text("响应中位数").frame(width: 92, alignment: .trailing)
                Text("最大波动").frame(width: 82, alignment: .trailing)
                    .help("各站三次耗时的最大值减最小值，取两站中较大的差值。")
                Text("成功").frame(width: 55, alignment: .trailing)
            }.font(.caption).foregroundStyle(Color.subtle)
            ForEach(plan.trials) { trial in
                let current = trial.name == plan.choice.group.current
                let recommended = plan.canTry && best?.id == trial.id
                HStack(spacing: 8) {
                    Text(trial.name).lineLimit(1).truncationMode(.middle).help(trial.name)
                    if current || recommended {
                        Text(current ? "当前" : "推荐").font(.caption.weight(.medium))
                            .foregroundStyle(current ? Color.subtle : Color.mintLeaf)
                    }
                    Spacer(minLength: 0)
                    Text(ms(trial.medianMS)).fontWeight(.semibold).frame(width: 92, alignment: .trailing)
                    Text(ms(trial.spreadMS)).frame(width: 82, alignment: .trailing)
                    Text("\(trial.successes)/6").frame(width: 55, alignment: .trailing)
                        .foregroundStyle(trial.complete ? Color.mintLeaf : Color.coral)
                }.monospacedDigit()
            }
            HStack {
                Text(recommendation(plan)).font(.callout).foregroundStyle(Color.subtle)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if plan.canTry {
                    Button("试用并验证…") { approving = true }
                        .buttonStyle(AccentButtonStyle()).disabled(disabled)
                }
            }
        }
    }

    private func recommendation(_ plan: RoutePlan) -> String {
        if plan.link.weakSignal { return "无线信号较弱，先靠近路由器或接入网线再测。" }
        if plan.choice.tun != true && plan.link.proxyEnabled != true {
            return "未确认 TUN 或系统代理在工作。仅显示节点数据，暂不切换。"
        }
        if plan.trials.allSatisfy({ !$0.complete }) { return "两站样本不足，请保留当前线路并稍后再测。" }
        if !plan.canTry { return "没有足够证据表明换节点会更快，保留当前选择。" }
        return "推荐节点在两个站点都更快。用本机网页复测，未确认改善时尝试恢复。"
    }

    private func ms(_ value: Int?) -> String { value.map { "\($0) ms" } ?? "—" }

    @ViewBuilder private func verdict(_ result: RouteOutcome) -> some View {
        let receipt = result.receipt
        Text("原节点「\(receipt.choice.group.current)」  →  试用「\(receipt.selected)」")
            .font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        if let old = result.priorMbps {
            HStack {
                Text("下载速度 · Mbps")
                Spacer()
                Text(String(format: "%.1f", old))
                Image(systemName: "arrow.right").foregroundStyle(Color.subtle)
                Text(result.trialMbps.map { String(format: "%.1f", $0) } ?? "—").fontWeight(.semibold)
            }.font(.callout).monospacedDigit()
        }
        if let after = result.after { response(result.before, after) }
        else { Text("未取得完整的切换后结果。").foregroundStyle(Color.subtle) }
        if vpn.canUndo {
            HStack {
                Text("可恢复到「\(vpn.undoReceipt?.choice.group.current ?? "")」· 仅本次运行").lineLimit(1).truncationMode(.middle).font(.callout).foregroundStyle(Color.subtle)
                Spacer()
                Button("结束对比") { forgetting = true }.buttonStyle(.link)
                Button("恢复原节点…") { undoing = true }.buttonStyle(SoftButtonStyle())
            }.disabled(disabled)
        }
    }

    private func response(_ before: NetworkAssessment, _ after: NetworkAssessment?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let after {
                let evidence = BoostEvidence.compare(before: before, after: after)
                Text(evidence == .insufficient ? "样本或连接条件有变化，无法比较。" : "网页响应 · " + evidence.rawValue)
                    .font(.callout.weight(.medium))
            }
            ForEach(WebTarget.allCases) { site in
                HStack {
                    Text(site.rawValue).foregroundStyle(Color.subtle)
                    Spacer()
                    Text(ms(before.check.site(site).response.map { Int($0.rounded()) }))
                    if let after {
                        Image(systemName: "arrow.right").foregroundStyle(Color.subtle)
                        Text(ms(after.check.site(site).response.map { Int($0.rounded()) }))
                            .fontWeight(.semibold)
                    }
                }.font(.callout).monospacedDigit()
            }
        }
    }
}

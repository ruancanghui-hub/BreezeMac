import SwiftUI
import BreezeCore

/// Keep recovery available even if the follow-up measurement was cancelled or failed.
struct NetworkBoostActions: View {
    @ObservedObject var model: NetworkController
    @ObservedObject var speed: SpeedController
    @ObservedObject var session: ReliefSession
    let blocked: Bool

    var body: some View {
        let entries = session.reopenable.filter { model.quitIDs.contains($0.eventID) }
        if !entries.isEmpty || !model.actionNotes.isEmpty {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(model.actionNotes.enumerated()), id: \.offset) { _, note in
                        Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    if !entries.isEmpty {
                        Text("可重开 " + entries.map(\.name).joined(separator: "、"))
                            .font(.callout).foregroundStyle(Color.subtle)
                    }
                }
                Spacer()
                if !entries.isEmpty {
                    Button("重开这组应用") { model.restore(speed) }
                        .buttonStyle(SoftButtonStyle()).disabled(blocked || session.busy || speed.busy)
                        .help("重开本次运行中由网络智能提速退出的应用，无法保证恢复进度。")
                }
            }.panelStyle()
        }
    }
}

struct NetworkBoostPanel: View {
    let plan: NetworkBoostPlan
    @ObservedObject var model: NetworkController
    @ObservedObject var speed: SpeedController
    @ObservedObject var session: ReliefSession
    let blocked: Bool
    @State private var selected = Set<pid_t>()
    @State private var confirming = false
    @State private var showAll = false

    private var rows: [AppTrafficProbe.Row] { plan.rows ?? [] }
    private var choice: [AppTrafficProbe.Row] { rows.filter { selected.contains($0.id) } }
    private var disabled: Bool { blocked || speed.busy || session.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let old = plan.baseline, let evidence = plan.evidence {
                comparison(old, evidence)
                Divider()
            }
            HStack {
                Image(systemName: "bolt.horizontal.circle.fill").foregroundStyle(Color.breeze)
                Text("\(plan.policy.goal.rawValue) · 持续占网").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(plan.policy.calibrated ? "参考近期测速" : "按场景筛选")
                    .font(.callout).foregroundStyle(Color.subtle)
                    .help("采用连续两段中较低的收发速率。仅用于排序和筛选，无法判断应用是否闲置。")
            }
            Text(explanation).font(.callout).foregroundStyle(Color.subtle)
                .fixedSize(horizontal: false, vertical: true)
            if !rows.isEmpty {
                TimelineView(.periodic(from: .now, by: 3)) { _ in
                    VStack(spacing: 9) {
                        ForEach(showAll ? rows : Array(rows.prefix(5))) { item in
                            Divider()
                            row(item)
                        }
                    }
                }
                if rows.count > 5 {
                    Button(showAll ? "收起" : "查看全部 \(rows.count) 项") { showAll.toggle() }.buttonStyle(.link)
                }
            }
            if plan.canAct || !rows.isEmpty {
                HStack(spacing: 12) {
                    Button("手动调整后复测") { run([]) }
                        .buttonStyle(SoftButtonStyle()).disabled(disabled)
                        .help("在原应用暂停同步后，重新检测应用流量和两个站点。")
                    Spacer()
                    if plan.canAct && !rows.isEmpty {
                        Text("已选 \(choice.count) / 3").font(.callout).foregroundStyle(Color.subtle)
                        Button("退出并复测…") { confirming = true }
                            .buttonStyle(AccentButtonStyle()).disabled(choice.isEmpty || disabled)
                    }
                }
            }
        }
        .panelStyle()
        .alert("退出所选应用并复测？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("确认退出并复测") { run(selected) }.disabled(disabled || choice.isEmpty)
        } message: {
            let names = choice.map(\.item.name).joined(separator: "、")
            Text("所选应用为「\(names)」。请先保存工作，确保没有重要传输、会议或同步。将重新核对占用，只请求仍在持续传输的应用正常退出。确认有应用退出后，重新测量流量和两个站点。重开无法恢复未保存的工作。")
        }
    }

    private func run(_ ids: Set<pid_t>) {
        guard !disabled, ids.count <= 3 else { return }
        model.boost(plan.policy.goal, speed: speed, reviewing: plan.id, selected: ids)
    }

    private var explanation: String {
        if plan.rows == nil { return "未取得可比的应用流量。可在活动监视器的「网络」中查看收发数据，暂停传输后再复测。" }
        if rows.isEmpty { return "可读取的应用中，没有连续两段都达到筛选标准的传输。建议保留当前应用。" }
        if !plan.canAct { return "当前连接或网页检测异常。先排查上方提示，以下流量仅供参考。" }
        return "按当前场景筛选两段都在持续传输的应用。请保留工作中的应用，只勾选确认闲置的项目。"
    }

    private func row(_ candidate: AppTrafficProbe.Row) -> some View {
        let item = candidate.item
        let reason = AppTrafficProbe.reason(candidate, speed: speed)
        let locked = !plan.canAct || reason != nil || disabled
        let binding = Binding<Bool>(get: { selected.contains(candidate.id) }, set: { value in
            if !value { selected.remove(candidate.id) }
            else if !locked && selected.count < 3 { selected.insert(candidate.id) }
        })
        return HStack(spacing: 10) {
            Toggle(item.name, isOn: binding).labelsHidden().toggleStyle(.checkbox)
                .disabled(!binding.wrappedValue && (locked || selected.count >= 3))
            if let icon = item.app.icon {
                Image(nsImage: icon).resizable().frame(width: 25, height: 25)
            }
            Text(item.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            direction(candidate.rate.received, icon: "arrow.down", tint: .breeze)
            direction(candidate.rate.sent, icon: "arrow.up", tint: .iris)
            if let id = item.app.bundleIdentifier {
                let pinned = speed.pins.contains(id)
                Button { speed.togglePin(id); selected.remove(candidate.id) } label: {
                    Image(systemName: pinned ? "shield.fill" : "shield")
                        .foregroundStyle(pinned ? Color.breeze : Color.subtle)
                }.buttonStyle(.plain).disabled(disabled || !item.canQuit)
                    .help(pinned ? "移除保护" : "保护此应用，后续提速时跳过")
                    .accessibilityLabel(pinned ? "移除保护" : "保护此应用")
            }
            Text(reason ?? (plan.canAct ? "可选" : "仅查看"))
                .font(.callout).foregroundStyle(Color.subtle)
                .frame(width: 84, alignment: .trailing)
        }.frame(minHeight: 29)
    }

    private func direction(_ value: Double, icon: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(value < 1 ? (value > 0 ? "<1 B/s" : "0 B/s") : Units.bytes(Int64(min(value, 1e18))) + "/s")
        }.font(.callout).monospacedDigit().frame(width: 103, alignment: .trailing)
    }

    private func comparison(_ old: NetworkAssessment, _ evidence: BoostEvidence) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("网页响应对比").font(.system(size: 15, weight: .semibold))
                Spacer()
                if plan.closedCount > 0 { Text("已确认退出 \(plan.closedCount) 个应用").foregroundStyle(Color.subtle) }
            }
            if evidence == .insufficient {
                Text("样本不全、间隔过长或连接有变化。无法据此判断提速效果。").font(.callout).foregroundStyle(Color.subtle)
            } else {
                ForEach(WebTarget.allCases) { site in
                    if let a = old.check.site(site).response, let b = plan.report.check.site(site).response {
                        HStack {
                            Text(site.rawValue).frame(width: 155, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                bar(a / max(a,b), .secondary.opacity(0.4))
                                bar(b / max(a,b), .breeze)
                            }.frame(maxWidth: .infinity)
                            Text(String(format: "%.0f → %.0f ms", a, b)).frame(minWidth: 144, alignment: .trailing)
                        }.monospacedDigit()
                    }
                }
                if let before = plan.priorObserved, let after = plan.observed {
                    HStack {
                        Text("应用收发合计").foregroundStyle(Color.subtle)
                        Spacer()
                        Text(rateText(before.total) + " → " + rateText(after.total)).monospacedDigit()
                    }.font(.callout).help("只统计可核实的持续流量。应用数量可能不同，未包含系统全部收发数据。")
                }
                Text("灰色为调整前，蓝色为复测。条形越短，等待越少。")
                    .font(.callout).foregroundStyle(Color.subtle)
            }
        }
    }

    private func rateText(_ rate: Double) -> String {
        Units.bytes(Int64(min(max(rate, 0), 1e18))) + "/s"
    }

    private func bar(_ ratio: Double, _ tint: Color) -> some View {
        GeometryReader { box in
            Capsule().fill(tint).frame(width: max(1, box.size.width * ratio))
        }.frame(height: 5).accessibilityHidden(true)
    }
}

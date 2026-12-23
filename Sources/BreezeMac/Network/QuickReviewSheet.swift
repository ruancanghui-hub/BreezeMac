import BreezeCore
import SwiftUI

/// One explicit scope per session. Nothing is quit by default.
struct QuickReviewSheet: View {
    let review: QuickReview
    @ObservedObject var model: NetworkController
    @ObservedObject var speed: SpeedController
    @ObservedObject var session: ReliefSession
    @ObservedObject private var maintenance = MaintenanceSession.shared
    @State private var apps = Set<pid_t>()
    @State private var group: VergeGroup?
    @State private var nodes: [String] = []
    @State private var remember = false
    @State private var compare = false
    @State private var editing = false
    @State private var query = ""
    private var valid: Bool {
        (!apps.isEmpty || compare) && (!compare || (group != nil && !nodes.isEmpty)) &&
        !speed.busy && !session.busy && !model.busy && maintenance.running == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 13) {
                SymbolTile(symbol: "bolt.fill", color: .breeze)
                VStack(alignment: .leading, spacing: 4) {
                    Text("允许哪些加速操作？").font(.system(size: 21, weight: .bold))
                    Text("\(review.goal.rawValue) · 只会处理本次选中的项目。").foregroundStyle(Color.subtle)
                }
            }
            if let inventory = review.inventory, !inventory.groups.isEmpty {
                routes(inventory)
            }
            if !review.apps.isEmpty { applications }
            if review.goal != .download {
                Toggle("本次打开期间记住选择，下次点击时自动执行", isOn: $remember)
                    .toggleStyle(.checkbox)
                    .help("只允许同一场景、所选节点和仍在运行的同一应用实例。退出 BreezeMac 后清除。")
            }
            HStack {
                Button("仅查看结果", action: model.declineQuick).buttonStyle(.link)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    model.approveQuick(review, apps: apps, group: compare ? group?.name : nil,
                                       nodes: compare ? nodes : [], remember: remember, speed: speed)
                } label: {
                    Label("允许并加速", systemImage: "bolt.fill").frame(minHeight: 35)
                }.buttonStyle(AccentButtonStyle()).disabled(!valid)
            }
        }
        .padding(24).frame(width: 555)
        .interactiveDismissDisabled()
        .onAppear {
            if let list = review.inventory, list.groups.count == 1, let only = list.groups.first {
                select(only)
                compare = list.mode == "global" && review.goal == .browsing
            }
        }
    }

    private func select(_ item: VergeGroup) {
        group = item
        nodes = Array(item.nodes.filter { $0 != item.current }.prefix(3))
    }

    private func routes(_ inventory: VergeInventory) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle("比较并试用更快的 VPN 节点", isOn: $compare)
                .toggleStyle(.checkbox).font(.headline)
            if inventory.groups.count > 1 {
                Picker("策略组", selection: Binding(get: { group?.name ?? "" }, set: { name in
                    if let option = inventory.groups.first(where: { $0.name == name }) { select(option) }
                })) {
                    Text("选择要调整的手动组").tag("").disabled(true)
                    ForEach(inventory.groups) { option in Text(option.name).tag(option.name) }
                }
            }
            if let group {
                HStack {
                    Text("\(group.name) · 当前为 \(group.current)").lineLimit(1).truncationMode(.middle)
                        .help(group.current)
                    Spacer()
                    Button("修改候选") { query = ""; editing = true }.buttonStyle(.link)
                        .popover(isPresented: $editing) { choices(group) }
                }
                ForEach(nodes, id: \.self) { name in
                    Label(name, systemImage: "arrow.triangle.branch").lineLimit(1)
                        .truncationMode(.middle).help(name)
                }
                if nodes.isEmpty { Text("请选择至少一个信任的候选节点。").foregroundStyle(Color.coral) }
            }
            Text("仅选择你信任的节点。切换可能改变出口 IP、影响通话或登录。复测未确认改善时会尝试恢复，期间请保持应用开启。")
                .font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            if review.goal == .download {
                Text("勾选后，试用前后最多各做一次系统下载测速，可能消耗数 GB 流量并影响其他设备。请避开热点和计费网络。")
                    .font(.callout).foregroundStyle(Color.coral).fixedSize(horizontal: false, vertical: true)
            }
        }.panelStyle(padding: 15)
    }

    private func choices(_ group: VergeGroup) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text("选择候选节点 · \(nodes.count)/3").font(.headline)
                Spacer()
                Button("清空") { nodes = [] }.buttonStyle(.link)
                Button("完成") { editing = false }
            }
            TextField("搜索节点", text: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(group.nodes.filter { name in
                        name != group.current && (query.isEmpty || name.localizedCaseInsensitiveContains(query))
                    }, id: \.self) { name in
                        Toggle(name, isOn: Binding(get: { nodes.contains(name) }, set: { state in
                            nodes.removeAll { $0 == name }
                            if state && nodes.count < 3 { nodes.append(name) }
                        })).toggleStyle(.checkbox).disabled(!nodes.contains(name) && nodes.count >= 3)
                    }
                }
            }
        }.padding(18).frame(width: 360, height: 320)
    }

    private var applications: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("释放带宽 · 退出所选应用").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(review.apps) { row in
                        Toggle(isOn: Binding(get: { apps.contains(row.id) }, set: { state in
                            if state && apps.count < 3 { apps.insert(row.id) } else { apps.remove(row.id) }
                        })) {
                            HStack {
                                Text(row.item.name).lineLimit(1)
                                Spacer()
                                Text(Units.bytes(Int64(min(1e18, row.rate.total))) + "/s")
                                    .monospacedDigit().foregroundStyle(Color.subtle)
                            }
                        }.toggleStyle(.checkbox)
                            .disabled(!apps.contains(row.id) && apps.count >= 3)
                    }
                }.padding(.vertical, 3)
            }.frame(height: min(CGFloat(review.apps.count) * 25 + 6, 82))
            Text("默认不退出。请先保存工作，最多选 3 个闲置应用。即使重开，也可能无法恢复未完成的传输。")
                .font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
        }.panelStyle(padding: 15)
    }
}

struct QuickMeterView: View {
    let meter: LinkTraffic

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("本机网卡流量", systemImage: "waveform.path.ecg")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text("采样期间的平均用量，不代表最高网速")
                    .font(.callout).foregroundStyle(Color.subtle)
            }
            HStack(spacing: 15) {
                reading("接收", String(format: "%.2f Mbps", meter.receivedBps * 8 / 1e6), .breeze)
                Divider()
                reading("发送", String(format: "%.2f Mbps", meter.sentBps * 8 / 1e6), .iris)
                Divider()
                reading("新增接口错误", "\(meter.errors)", meter.errors == 0 ? .mintLeaf : .coral)
            }.frame(height: 45)
        }.panelStyle()
        .help("仅读取物理接口计数器，不重复计算隧道流量。接口错误不能用来推算互联网丢包率。")
    }

    private func reading(_ name: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(Color.subtle)
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

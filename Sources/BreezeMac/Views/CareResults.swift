import SwiftUI
import BreezeCore

struct CareOutcome: View {
    @ObservedObject var store: AppStore
    let receipt: CareReceipt

    var body: some View {
        let batch = store.records.filter { $0.careID == receipt.id }
        let pending = batch.filter(\.canRestore)
        let request = CacheReleaseRequest(id: receipt.id, entries: pending)
        VStack(alignment: .leading, spacing: 8) {
            if pending.isEmpty {
                Text(outcome(batch)).font(.system(size: 16, weight: .medium))
                Text(batch.isEmpty ? "运行中的应用、近期缓存和个人资料均保留。" : "可在下方复测可用空间，或查看清理记录。")
                    .font(.callout).foregroundStyle(Color.subtle)
                HStack(spacing: 16) {
                    Button("回到首页") { store.showingCare = false }.buttonStyle(AccentButtonStyle())
                    Button("全面体检") { store.start(.smart) }.buttonStyle(.link).disabled(store.busy)
                }.padding(.top, 9)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Units.bytes(request.bytes))
                        .font(.system(size: 27, weight: .semibold, design: .rounded)).foregroundStyle(Color.breeze)
                    Text("已移入废纸篓 · \(pending.count) 组").foregroundStyle(Color.subtle)
                }.lineLimit(1).minimumScaleFactor(0.85)
                Text("仍占用磁盘空间。可放回，或只永久删除本批缓存。")
                    .font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Button("释放本批空间…") { store.confirmRelease = request }.buttonStyle(AccentButtonStyle())
                    Button("放回本批") { store.restore(pending) }.buttonStyle(SoftButtonStyle())
                    Button("返回") { store.showingCare = false }.buttonStyle(.link)
                }.disabled(store.busy).padding(.top, 8)
            }
        }.padding(.top, 10)
    }

    private func outcome(_ entries: [TrashRecord]) -> String {
        if entries.isEmpty { return receipt.issues.isEmpty ? "没有符合条件的旧缓存" : "本次没有确认移入的缓存" }
        let removed = entries.filter { $0.releasedAt != nil }
        let restored = entries.filter(\.restored).count
        if entries.contains(where: { $0.partialRemoval == true }) { return "部分缓存未能完整删除" }
        if removed.isEmpty { return "已放回 \(restored) 组缓存" }
        let size = Units.bytes(removed.reduce(0) { $0 + $1.bytes })
        return "已删除 \(size) 缓存" + (restored > 0 ? "，已放回 \(restored) 组" : "")
    }
}

struct CareResults: View {
    @ObservedObject var store: AppStore
    let receipt: CareReceipt
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("检查结果").font(.system(size: 18, weight: .semibold))
                Spacer()
                Text((receipt.automatic ? "闲时清理  ·  " : "") + receipt.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.callout).foregroundStyle(Color.subtle)
                Button("清理记录") { store.page = .history }.buttonStyle(.link).padding(.leading, 6)
            }
            VStack(spacing: 0) {
                row("internaldrive.fill", .mintLeaf, "磁盘", receipt.difference, "同一磁盘的可用空间变化包含其他应用的读写。", "复测空间") {
                    store.refreshCapacity()
                }
                Divider().padding(.leading, 70)
                let memory = receipt.readings.memory
                row("memorychip.fill", memory.attention ? .coral : .iris, "内存", memory.title, memory.detail, "智能提速") {
                    store.diagnose()
                }
                Divider().padding(.leading, 70)
                let link = receipt.readings.network
                row("wifi", link.attention ? .coral : .ocean, "网络", link.title, link.detail, "网络加速") {
                    store.network.quickRequested = true
                    store.page = .network
                }
            }.panelStyle(padding: 0)
            if let issue = receipt.issues.first {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(Color.coral)
                    .font(.callout).textSelection(.enabled)
            }
            DisclosureGroup(isExpanded: $details) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("仅检查已退出应用中至少 \(SafeCache.minimumDays) 天未更新的指定缓存。重新访问时可能需下载资源。")
                    ForEach(Array((receipt.protected + receipt.issues.dropFirst()).enumerated()), id: \.offset) { Text($0.element) }
                    ForEach(store.records.filter { $0.careID == receipt.id }) { entry in
                        HStack {
                            Text(Units.compact(entry.original)).lineLimit(1).truncationMode(.middle).help(entry.original.path)
                            Spacer()
                            Text(Units.bytes(entry.bytes)).monospacedDigit()
                            Text(entry.restored ? "已放回" : entry.releasedAt != nil ? "已删除" : entry.partialRemoval == true ? "部分删除" : "已移入")
                        }
                    }
                }.font(.callout).foregroundStyle(Color.subtle).padding(.top, 5).frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("查看明细与保留原因").font(.system(size: 13, weight: .medium))
            }
            HStack {
                Label("Mac 空闲时，每周将可重建的旧缓存移入废纸篓", systemImage: "clock.arrow.circlepath")
                    .font(.callout).foregroundStyle(Color.subtle)
                Spacer()
                Toggle("闲时清理", isOn: $store.weeklyCare).toggleStyle(.switch).controlSize(.small)
            }.padding(.vertical, 4)
        }
    }

    private func row(_ icon: String, _ color: Color, _ name: String, _ title: String,
                     _ detail: String, _ action: String, tap: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            SymbolTile(symbol: icon, color: color, side: 38)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 9) {
                    Text(name).font(.system(size: 14, weight: .semibold))
                    Text(title).monospacedDigit().font(.system(size: 14, weight: .medium))
                        .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
                }
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 5)
            Button(action, action: tap).buttonStyle(SoftButtonStyle()).fixedSize().disabled(store.busy)
                .help(name == "网络" ? "联网检测，按当前场景和本次已授权的范围加速" : action)
        }.padding(.horizontal, 18).padding(.vertical, 15)
    }
}

struct CacheReleaseSheet: View {
    let request: CacheReleaseRequest
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("永久删除本批 \(Units.bytes(request.bytes)) 缓存？", systemImage: "trash")
                .font(.system(size: 19, weight: .semibold))
            Text("仅处理下方 \(request.entries.count) 组缓存，保留废纸篓里的其他项目。删除后无法放回。文件有变化或无法读取时会跳过，磁盘可用空间以复测为准。")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(Color.subtle).lineSpacing(3)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(request.entries) { entry in
                        HStack {
                            Text(Units.compact(entry.original)).lineLimit(1).truncationMode(.middle).help(entry.original.path)
                            Spacer()
                            Text(Units.bytes(entry.bytes)).monospacedDigit().fixedSize()
                        }.frame(height: 40)
                    }
                }.padding(.horizontal, 12)
            }.frame(height: min(240, CGFloat(request.entries.count) * 40))
                .background(Color.ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Spacer()
                Button("取消") { store.confirmRelease = nil }.buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
                Button("仅删除本批", role: .destructive) {
                    store.confirmRelease = nil
                    store.release(request)
                }.buttonStyle(.borderedProminent).tint(.red).controlSize(.large).disabled(store.busy)
            }
        }.padding(26).frame(width: 590).foregroundStyle(Color.ink)
    }
}

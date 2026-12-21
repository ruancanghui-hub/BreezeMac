import AppKit
import SwiftUI

@MainActor
struct AppUpdatesView: View {
    @ObservedObject var checker: VersionChecker
    let apps: [InstalledApp]
    @State private var confirmCheck = false
    @State private var selection: VersionOffer?

    private var storeCount: Int { apps.filter { $0.storeReceipt && AppDiscovery.accepts($0.identifier) }.count }
    private var activeSources: Bool { storeCount > 0 || checker.brew != nil }
    private var notice: String {
        var details = [String]()
        if storeCount > 0 {
            details.append("将把 \(storeCount) 款商店应用的标识和地区（\(checker.country)）发送给 Apple 查询公开版本，不发送文件、账号或收据。")
        }
        if checker.brew != nil {
            details.append("将调用本机 Homebrew 查询过期的 Cask，可能从 Homebrew 联网读取元数据。")
        }
        return details.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                SymbolTile(symbol: "arrow.down.app", color: .ocean, side: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text("可检查的来源").font(.headline)
                    Text("\(storeCount) 款商店应用 · " + (checker.brew != nil ? "已发现 Homebrew" : "未发现 Homebrew"))
                        .foregroundStyle(Color.subtle)
                }
                Spacer()
                Button("打开 App Store") { checker.openStore() }.buttonStyle(SoftButtonStyle())
                if checker.activity != nil {
                    Button("停止检查") { checker.stopChecking() }.buttonStyle(SoftButtonStyle())
                } else if activeSources {
                    Button("检查更新") { confirmCheck = true }.buttonStyle(AccentButtonStyle()).disabled(checker.busy)
                }
            }
            if let activity = checker.activity ?? checker.installing.map({ "正在升级 \($0)，请保持应用开启…" }) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(activity).foregroundStyle(Color.breeze)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let status = checker.status {
                Text(status).foregroundStyle(Color.subtle).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let note = checker.note {
                Text(note).foregroundStyle(Color.ink).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10).background(Color.tide, in: RoundedRectangle(cornerRadius: 10))
            }
            Divider()
            if checker.offers.isEmpty {
                ContentUnavailableView(checker.busy ? "正在处理版本信息" :
                    (checker.status == nil ? (activeSources ? "等待检查更新" : "未找到可自动检查的来源") : "当前没有可显示的更新"),
                    systemImage: "arrow.triangle.2.circlepath",
                    description: Text("商店版本以当前地区为准。通过官网下载的应用，请在各自菜单中检查更新。"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(checker.offers) { offer in
                            HStack(spacing: 12) {
                                SymbolTile(symbol: offer.storeID == nil ? "shippingbox" : "app.badge", color: .breeze)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(offer.name).font(.headline)
                                    Text((offer.storeID == nil ? "Homebrew" : "App Store") + " · " + offer.current + " → " + offer.available)
                                        .foregroundStyle(Color.subtle).lineLimit(1)
                                }
                                Spacer()
                                if let id = offer.storeID {
                                    Button("前往商店") { checker.openStore(id: id) }.buttonStyle(SoftButtonStyle())
                                } else {
                                    Button("更新…") { selection = offer }.buttonStyle(SoftButtonStyle()).disabled(checker.busy)
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            Text("商店更新由 App Store 安装。Homebrew 使用本机版本目录检查，自动更新类 Cask 可能不会列出。")
                .font(.callout).foregroundStyle(Color.subtle).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).panelStyle()
        .alert("联网检查更新？", isPresented: $confirmCheck) {
            Button("取消", role: .cancel) {}
            Button("检查") { checker.check(apps) }
        } message: { Text(notice) }
        .alert("使用 Homebrew 更新？", isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } }),
               presenting: selection) { item in
            Button("取消", role: .cancel) {}
            Button("开始更新") { checker.upgrade(item) }
        } message: { item in
            Text("请先保存工作并退出 \(item.name)。Homebrew 将执行 brew upgrade --cask \(item.name)，可能同时更新依赖。此安装不能从清理历史撤销。")
        }
    }
}

import BreezeCore
import SwiftUI

/// Search only navigation labels. Typing never queries the user's files or browser.
struct FeatureSearch: View {
    @ObservedObject var store: AppStore
    let close: () -> Void
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var typing: Bool

    private enum Destination: Hashable {
        case page(Page)
        case kind(Kind)
        case targeted, buildCache, speed, browser, mail, startup, permissions, screen, maintenance

        var name: String {
            switch self {
            case .page(let p): p.rawValue
            case .kind(let k): k.title
            case .targeted: "创作与开发缓存"
            case .buildCache: "构建清理"
            case .speed: "智能提速"
            case .browser: "浏览器标签整理"
            case .mail: "收件箱整理"
            case .startup: "登录与后台"
            case .permissions: "应用权限"
            case .screen: "屏幕清洁模式"
            case .maintenance: "系统维护与快照"
            }
        }
        var subtitle: String {
            switch self {
            case .page(.home): "一键省心清理、缓存与内存检查"
            case .page(.developer): "深度清理、Flutter、Xcode、模拟器与卡顿"
            case .page(.network): "Wi-Fi、DNS、网速与延迟"
            case .page(.map): "磁盘总览、系统数据与容器镜像"
            case .page(.apps): "深度卸载、关联文件与后台组件"
            case .page: "前往页面"
            case .kind(let k): k.info
            case .targeted: "定向清理媒体与开发工具缓存"
            case .buildCache: "Flutter build、Xcode 和 Dart 缓存"
            case .speed: "检测 CPU、内存、后台进程与启动配置"
            case .browser: "重复页和 Chrome 标签暂存"
            case .mail: "Apple 邮件"
            case .startup: "管理开机启动项"
            case .permissions: "隐私与安全性"
            case .screen: "擦拭屏幕前临时黑屏"
            case .maintenance: "DNS、Spotlight 和本地快照"
            }
        }
        var symbol: String {
            switch self {
            case .page(let p): p.symbol
            case .kind(let k): k.symbol
            case .targeted: "film.stack.fill"
            case .buildCache: "hammer.fill"
            case .speed: "bolt.fill"
            case .browser: "square.on.square"
            case .mail: "envelope"
            case .startup: "power"
            case .permissions: "lock.shield"
            case .screen: "display"
            case .maintenance: "wrench.adjustable"
            }
        }
    }

    private var matches: [Destination] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [Destination] = [.speed, .targeted, .buildCache, .browser, .startup, .mail, .maintenance, .permissions, .screen]
        items += Page.allCases.map { .page($0) }
        items += (Kind.cleaning + Kind.files + [.privacy]).map { .kind($0) }
        return items.filter {
            if $0 == .speed {
                return term.isEmpty || ($0.name + $0.subtitle + " 卡顿 电脑慢 变快 加速 优化 系统精简 后台开销 程序坞 动效 低电量").localizedCaseInsensitiveContains(term)
            }
            if case .kind = $0, store.busy { return false }
            if ($0 == .buildCache || $0 == .targeted) && store.busy { return false }
            if $0 == .targeted { return (term.isEmpty || ($0.name + $0.subtitle + " 旧版本 残留 渲染 剪辑 设计 Adobe Camera Raw Homebrew Gradle 媒体缓存").localizedCaseInsensitiveContains(term)) }
            if $0 == .page(.map) { return term.isEmpty || ($0.name + $0.subtitle + " 可视化 定位 磁盘占用 Docker 大文件").localizedCaseInsensitiveContains(term) }
            if $0 == .page(.apps) { return term.isEmpty || ($0.name + $0.subtitle + " 彻底卸载应用 卸载残留 启动项 重置 更新").localizedCaseInsensitiveContains(term) }
            let aliases = $0 == .page(.developer) ? " 开发者深度清理 日志 构建 缓存 空间 保护 项目 Gradle Node Docker" : $0 == .page(.network) ? " wifi VPN vpn TUN Clash Verge 线路优选 节点 分流 网络智能提速 一键智能加速 一键网络加速 网络提速 网络加速 视频会议 下载 断网 代理 带宽 占网 网卡 上网慢" : ""
            return term.isEmpty || ($0.name + " " + $0.subtitle + aliases).localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        let entries = matches
        VStack(spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
                TextField("搜索功能", text: $query).textFieldStyle(.plain)
                    .font(.system(size: 15)).focused($typing)
                    .onChange(of: query) { _, _ in selection = 0 }
                    .onSubmit { if entries.indices.contains(selection) { activate(entries[selection]) } }
                    .onKeyPress(.upArrow) {
                        selection = max(0, selection - 1)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        selection = max(0, min(entries.count - 1, selection + 1))
                        return .handled
                    }
                Button(action: close) { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.subtle) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭搜索")
            }.padding(8)
            Divider()
            if entries.isEmpty {
                Text("未找到相关功能").foregroundStyle(Color.subtle).frame(height: 80)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(entries.enumerated()), id: \.element) { index, item in
                                Button { activate(item) } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: item.symbol).frame(width: 21).foregroundStyle(Color.breeze)
                                        Text(item.name).fontWeight(.medium)
                                        Spacer()
                                        Text(item.subtitle).font(.caption).foregroundStyle(Color.subtle).lineLimit(1)
                                    }.padding(.horizontal, 9).frame(height: 38).contentShape(Rectangle())
                                        .background(selection == index ? Color.tide : .clear,
                                                    in: RoundedRectangle(cornerRadius: 10))
                                }.buttonStyle(.plain).id(index)
                            }
                        }
                    }.frame(height: min(CGFloat(entries.count) * 38, 304))
                        .onChange(of: selection) { _, value in reader.scrollTo(value) }
                }
            }
        }.padding(12).frame(width: 360)
            .onAppear { typing = true }
            .onExitCommand(perform: close)
    }

    private func activate(_ item: Destination) {
        close()
        DispatchQueue.main.async {
            switch item {
            case .page(let page):
                if page == .home { store.checkDate = nil; store.showingCare = false }
                if page == .map { store.openDiskLens(); return }
                if page == .apps { store.openUninstaller(); return }
                store.page = page
            case .kind(let kind): store.open(kind)
            case .buildCache: store.openBuildCache()
            case .targeted: store.openTargetedCaches()
            case .speed: store.diagnose()
            case .browser: store.browserSheet = true
            case .mail: store.mailSheet = true
            case .startup: store.performanceSection = .startup; store.page = .performance
            case .permissions: store.inspector.tab = 2; store.page = .protection
            case .screen: store.showScreenCare = true
            case .maintenance: store.performanceSection = .tools; store.page = .performance
            }
        }
    }
}

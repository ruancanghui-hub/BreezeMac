import SwiftUI
import BreezeCore
import ServiceManagement

struct Toolbox: View {
    @ObservedObject var store: AppStore
    @State private var query = ""
    private var items: [Kind] { Kind.cleaning + Kind.files + [.space, .application, .privacy, .threat] }
    private func matches(_ title: String) -> Bool { query.isEmpty || title.localizedCaseInsensitiveContains(query) }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("查找工具，例如照片、浏览器、缓存", text: $query)
                .textFieldStyle(.roundedBorder).controlSize(.large)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 12) {
                        button("浏览器标签整理", "查重复网页，暂存 Chrome 标签", "rectangle.on.rectangle", .ocean) { store.browserSheet = true }
                        button("收件箱整理", "按发件人汇总 Apple 邮件", "envelope.badge", .coral) { store.mailSheet = true }
                        button("登录项与后台活动", "管理随系统登录启动的程序", "power", .breeze) { SMAppService.openSystemSettingsLoginItems() }
                        button("屏幕清洁模式", "黑屏擦拭，连按两次 Esc 退出", "display", .iris) { store.showScreenCare = true }
                        button("系统维护与快照", "刷新 DNS、查看本地快照", "wrench.adjustable", .breeze) { store.performanceSection = .tools; store.page = .performance }
                        button("应用权限", "检查隐私与安全性设置", "lock.shield", .ocean) { store.inspector.tab = 2; store.page = .protection }
                    }
                    KindGrid(options: items.filter { matches($0.title + $0.info) }) { store.open($0) }
                    if !query.isEmpty {
                        Button("查看全部工具") { query = "" }.buttonStyle(SoftButtonStyle())
                    }
                }.padding(.bottom, 24)
            }.disabled(store.busy)
        }.padding(.horizontal, 30)
    }
    @ViewBuilder private func button(_ title: String, _ subtitle: String, _ icon: String, _ tint: Color,
                                     _ action: @escaping () -> Void) -> some View {
        if matches(title + subtitle) {
            Button(action: action) {
                HStack(spacing: 14) {
                    SymbolTile(symbol: icon, color: tint, side: 42)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                        Text(subtitle).foregroundStyle(Color.subtle).font(.callout).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.subtle)
                }.panelStyle(padding: 16).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}

struct Preferences: View {
    @ObservedObject var store: AppStore
    @AppStorage("showMenu") private var menu = true
    @AppStorage("smartDownloads") private var downloads = true
    @AppStorage("largeMB") private var threshold = 100
    @AppStorage("oldDays") private var days = 180
    @State private var selection: URL?
    var body: some View {
        Form {
            Section("常规") {
                Toggle("在菜单栏显示实时监控", isOn: $menu)
                Toggle("智能体检时查找下载目录的重复文件", isOn: $downloads)
                Picker("大文件至少", selection: $threshold) {
                    ForEach([10, 50, 100, 500, 1000, 5000], id: \.self) { Text("\($0) MB") }
                }
                Picker("旧文件未修改时间", selection: $days) {
                    ForEach([30, 90, 180, 365, 730], id: \.self) { Text("\($0) 天") }
                }
            }
            Section("排除项") {
                if store.excluded.isEmpty {
                    Text("添加不想扫描或清理的文件和文件夹。").foregroundStyle(Color.subtle)
                } else {
                    List(store.excluded, id: \.self, selection: $selection) { url in
                        Text(Units.compact(url)).lineLimit(1).truncationMode(.middle).help(url.path)
                    }.frame(height: 100)
                }
                HStack {
                    Button("添加…") {
                        let additions = store.pickFolders(files: true)
                        if !additions.isEmpty { store.changeExclusions(store.excluded + additions) }
                    }
                    Button("移除") {
                        if let selection { store.changeExclusions(store.excluded.filter { $0 != selection }) }
                        selection = nil
                    }.disabled(selection == nil)
                    Spacer()
                    Text("重新扫描时生效").font(.caption).foregroundStyle(Color.subtle)
                }.disabled(store.busy)
            }
            Section("隐私与权限") {
                Text("智能体检在本机完成。访问受保护位置时，macOS 可能要求授权。更新查询和读取浏览器、邮件信息需要你手动发起。")
                    .foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                Button("查看完全磁盘访问权限") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
            }
        }.formStyle(.grouped).frame(width: 520, height: 540)
    }
}

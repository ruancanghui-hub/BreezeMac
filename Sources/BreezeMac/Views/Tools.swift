import SwiftUI
import BreezeCore
import ServiceManagement

/// The same inset row links a tool within the app or opens a macOS settings pane.
struct UtilityLinkRow: View {
    let title: String
    var detail: String? = nil
    let icon: String
    let tint: Color
    var external = false
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SymbolTile(symbol: icon, color: tint, side: detail == nil ? 31 : 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14, weight: .medium))
                    if let detail {
                        Text(detail).font(.system(size: 12)).foregroundStyle(Color.subtle)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: external ? "arrow.up.forward" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(hovering && enabled ? Color.breeze : Color.subtle.opacity(0.68))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(minHeight: detail == nil ? 49 : 57)
            .background(hovering && enabled ? Color.breeze.opacity(0.07) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityHint(external ? "前往系统设置" : "打开工具")
    }
}

@MainActor
struct Toolbox: View {
    @ObservedObject var store: AppStore
    @State private var query = ""
    @State private var category: Category = .all

    private enum Category: String, CaseIterable {
        case all = "全部", everyday = "日常工具", files = "文件整理", cleanup = "系统清理", management = "应用与安全"
    }

    private struct Tool: Identifiable {
        let title, detail, icon: String
        let color: Color
        var external = false
        let action: () -> Void
        var id: String { title }
    }

    private struct Grouping: Identifiable {
        let id: Category
        let items: [Tool]
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func tools(_ kinds: [Kind]) -> [Tool] {
        kinds.map { item in
            Tool(title: item.title, detail: item.info, icon: item.symbol, color: item.color) {
                store.open(item)
            }
        }
    }

    private var sections: [Grouping] {
        let everyday: [Tool] = [
            Tool(title: "网络调优", detail: "一键智能加速、VPN 选线与测速", icon: "wifi", color: .breeze) {
                store.page = .network
            },
            Tool(title: "浏览器标签整理", detail: "查找重复网页，暂存 Chrome 标签", icon: "rectangle.on.rectangle", color: .ocean) {
                store.browserSheet = true
            },
            Tool(title: "收件箱整理", detail: "按发件人汇总 Apple 邮件", icon: "envelope.badge", color: .iris) {
                store.mailSheet = true
            },
            Tool(title: "登录项与后台活动", detail: "管理登录时自动启动的程序", icon: "power", color: .coral, external: true) {
                SMAppService.openSystemSettingsLoginItems()
            },
            Tool(title: "屏幕清洁模式", detail: "黑屏擦拭，连按两次 Esc 退出", icon: "display", color: .breeze) {
                store.showScreenCare = true
            },
            Tool(title: "系统维护与快照", detail: "刷新 DNS、查看本地快照", icon: "wrench.adjustable", color: .subtle) {
                store.performanceSection = .tools
                store.page = .performance
            },
            Tool(title: "应用权限", detail: "检查隐私与安全性设置", icon: "lock.shield", color: .mintLeaf) {
                store.inspector.tab = 2
                store.page = .protection
            }
        ]
        let groups = [
            Grouping(id: .everyday, items: everyday),
            Grouping(id: .files, items: tools(Kind.files)),
            Grouping(id: .cleanup, items: [
                Tool(title: "创作与开发缓存", detail: "定向清理媒体渲染和开发工具旧缓存", icon: "film.stack.fill", color: .iris) {
                    store.openTargetedCaches()
                },
                Tool(title: "构建清理", detail: "清理 Flutter、Xcode 和 Dart 构建缓存", icon: "hammer.fill", color: .mintLeaf) {
                    store.openBuildCache()
                }
            ] + tools(Kind.cleaning)),
            Grouping(id: .management, items: tools([.space, .application, .privacy, .threat]))
        ]
        return groups.compactMap { group in
            guard category == .all || group.id == category else { return nil }
            let filtered = group.items.filter {
                term.isEmpty || (group.id.rawValue + $0.title + $0.detail).localizedStandardContains(term)
            }
            return filtered.isEmpty ? nil : Grouping(id: group.id, items: filtered)
        }
    }

    var body: some View {
        let results = sections
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 18) {
                Picker("工具分类", selection: $category) {
                    ForEach(Category.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 436)
                Spacer(minLength: 0)
                search
            }
            if results.isEmpty {
                ContentUnavailableView {
                    Label("没有找到工具", systemImage: "magnifyingglass")
                } description: {
                    Text("试试「照片」「浏览器」或「缓存」，也可以在全部工具中查找。")
                } actions: {
                    Button("查看全部工具") { category = .all; query = "" }.buttonStyle(SoftButtonStyle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    if results.count == 1, let first = results.first {
                        group(first, wide: true)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 18, alignment: .top),
                                            GridItem(.flexible(), alignment: .top)], spacing: 20) {
                            ForEach(results) { section in group(section, wide: false) }
                        }
                    }
                }
                .contentMargins(.bottom, 28, for: .scrollContent)
                .disabled(store.busy)
                .id(category.rawValue + term)
            }
        }
        .padding(.horizontal, 30).padding(.top, 8)
    }

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle).accessibilityHidden(true)
            TextField("搜索工具", text: $query)
                .textFieldStyle(.plain)
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.subtle)
                }.buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10).frame(minWidth: 156, maxWidth: 226, minHeight: 30)
        .background(Color.subtle.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func group(_ section: Grouping, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(section.id.rawValue).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text("\(section.items.count)").font(.system(size: 12)).foregroundStyle(Color.subtle).monospacedDigit()
            }.padding(.leading, 3)
            VStack(spacing: 0) {
                ForEach(section.items) { item in
                    if item.id != section.items.first?.id { Divider().padding(.leading, 56).padding(.trailing, 10) }
                    UtilityLinkRow(title: item.title, detail: item.detail, icon: item.icon, tint: item.color,
                                   external: item.external, action: item.action)
                }
            }.panelStyle(padding: wide ? 9 : 6)
        }
    }
}

struct Preferences: View {
    @ObservedObject var store: AppStore
    @AppStorage("showMenu") private var menu = true
    @AppStorage("pressureIcon") private var alerts = true
    @AppStorage("smartDownloads") private var downloads = true
    @AppStorage("largeMB") private var threshold = 100
    @AppStorage("oldDays") private var days = 180
    @State private var selection: URL?
    @State private var settingsError = false

    var body: some View {
        Form {
            Section("菜单栏") {
                Toggle("显示实时监控", isOn: $menu)
                Toggle("高负载时切换菜单栏图标", isOn: $alerts).disabled(!menu)
            }
            Section {
                Toggle("每周空闲时将旧缓存移入废纸篓", isOn: $store.weeklyCare)
            } header: {
                Text("省心清理")
            } footer: {
                Text("轻风运行期间，Mac 空闲至少 5 分钟且负载较低时，最多每 7 天清理一次。只移动已退出应用中至少 3 天未更新的可重建缓存。不会永久删除、退出应用或调整网络。")
                    .foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            }
            Section("扫描与筛选") {
                Toggle("智能体检时查找下载目录的重复文件", isOn: $downloads)
                Picker("大文件下限", selection: $threshold) {
                    ForEach([10, 50, 100, 500, 1000, 5000], id: \.self) { Text("\($0) MB") }
                }
                Picker("旧文件未修改时间", selection: $days) {
                    ForEach([30, 90, 180, 365, 730], id: \.self) { Text("\($0) 天") }
                }
            }
            Section("排除项") {
                if store.excluded.isEmpty {
                    Label("添加不想扫描或清理的文件和文件夹。", systemImage: "folder.badge.minus")
                        .foregroundStyle(Color.subtle)
                } else {
                    List(store.excluded, id: \.self, selection: $selection) { url in
                        Label(Units.compact(url), systemImage: url.hasDirectoryPath ? "folder" : "doc")
                            .lineLimit(1).truncationMode(.middle).help(url.path)
                    }
                    .frame(height: 100)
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
            Section {
                Button {
                    let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
                    settingsError = !NSWorkspace.shared.open(url)
                } label: {
                    HStack {
                        Label("查看完全磁盘访问权限", systemImage: "lock.shield")
                        Spacer()
                        Image(systemName: "arrow.up.forward").font(.caption)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Color.breeze)
            } header: {
                Text("隐私与权限")
            } footer: {
                Text("智能体检在本机完成。访问受保护位置时，macOS 可能要求授权。更新查询和读取浏览器、邮件信息需要你手动发起。")
                    .foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped).toggleStyle(.switch)
        .frame(width: 540, height: 596)
        .alert("无法打开系统设置", isPresented: $settingsError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请在「系统设置」的「隐私与安全性」中查看「完全磁盘访问权限」。")
        }
    }
}

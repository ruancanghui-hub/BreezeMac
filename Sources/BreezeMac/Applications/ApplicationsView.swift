import AppKit
import BreezeCore
import SwiftUI

@MainActor
struct ApplicationsView: View {
    @ObservedObject private var store: AppStore
    @ObservedObject private var inventory: AppInventory
    @ObservedObject private var updates: VersionChecker
    @State private var tab: Tab = .installed

    private enum Tab: String, CaseIterable {
        case installed = "卸载与重置"
        case traces = "卸载残留"
        case versions = "应用更新"
    }

    init(store: AppStore) {
        self.store = store
        self.inventory = store.inventory
        self.updates = store.inventory.updates
    }

    var body: some View {
        VStack(spacing: 17) {
            HStack(spacing: 12) {
                Picker("功能", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 306)
                Spacer()
                if inventory.reading || inventory.measured < inventory.apps.count {
                    ProgressView().controlSize(.small)
                }
                Text(inventory.summary).font(.system(size: 12)).foregroundStyle(Color.subtle)
                Button {
                    Task { await inventory.refresh(excluding: store.excluded) }
                } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(SoftButtonStyle())
                .disabled(updates.busy || inventory.reading || inventory.checkingLeftovers)
                .help("重新读取应用和占用空间")
            }
            if !inventory.inspected {
                ContentUnavailableView(inventory.reading ? "正在读取应用程序" : "暂无应用列表",
                                       systemImage: "square.grid.2x2",
                                       description: Text("扫描系统和个人「应用程序」目录，跳过符号链接和忽略项。"))
            } else {
                switch tab {
                case .installed:
                    AppBrowser(inventory: inventory, excluded: store.excluded, review: store.review)
                case .traces:
                    LeftoversView(inventory: inventory, review: store.review)
                case .versions:
                    AppUpdatesView(checker: updates, apps: inventory.apps)
                }
            }
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 30)
        .padding(.top, 8).padding(.bottom, 24)
        .task(id: store.excluded) {
            if inventory.needsRefresh(excluding: store.excluded) {
                await inventory.refresh(excluding: store.excluded)
            }
        }
    }
}

@MainActor
private struct AppBrowser: View {
    @ObservedObject var inventory: AppInventory
    let excluded: [URL]
    let review: ([Candidate]) -> Void
    @State private var selected: String?
    @State private var query = ""
    @State private var bySize = false
    @State private var removable = false

    private var records: [InstalledApp] {
        var rows = inventory.apps.filter {
            (!removable || !$0.isProtected) && (query.isEmpty ||
            $0.name.localizedCaseInsensitiveContains(query) || $0.identifier.localizedCaseInsensitiveContains(query))
        }
        if bySize { rows.sort { ($0.size ?? -1) > ($1.size ?? -1) } }
        return rows
    }

    var body: some View {
        let filtered = records
        let active = filtered.first(where: { $0.id == selected }) ?? filtered.first
        HStack(spacing: 16) {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
                    TextField("名称或应用标识", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(Color.subtle).help("清除搜索")
                    }
                    Menu {
                        Picker("排序", selection: $bySize) {
                            Text("按名称").tag(false)
                            Text("按占用空间").tag(true)
                        }
                        Divider()
                        Toggle("隐藏受保护的应用", isOn: $removable)
                    } label: {
                        Image(systemName: bySize || removable ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("筛选和排序")
                }
                .padding(.horizontal, 12).frame(height: 34)
                .background(Color.canvas, in: RoundedRectangle(cornerRadius: 10))
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(filtered) { app in
                            Button { selected = app.id } label: {
                                HStack(spacing: 10) {
                                    ApplicationIcon(url: app.location, side: 34)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(app.name).fontWeight(.medium).lineLimit(1)
                                        Text(app.version.isEmpty ? "本机应用" : app.version).font(.caption).foregroundStyle(Color.subtle).lineLimit(1)
                                    }
                                    Spacer(minLength: 2)
                                    if app.isProtected {
                                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(Color.subtle)
                                    }
                                    Text(app.size.map(Units.bytes) ?? "—")
                                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.subtle)
                                        .lineLimit(1).fixedSize()
                                }
                                .padding(.horizontal, 10).frame(height: 54)
                                .background(active?.id == app.id ? Color.tide : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 12))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).help(app.location.path)
                        }
                    }
                }
                Text("显示 \(filtered.count) 款 · 空间按磁盘占用估算")
                    .font(.caption).foregroundStyle(Color.subtle)
            }
            .frame(minWidth: 244, maxWidth: 320, maxHeight: .infinity)
            .panelStyle(padding: 12)

            if let active {
                AppDetails(app: active, excluded: excluded, inventory: inventory, review: review)
                    .id(active.id)
                    .frame(minWidth: 296, maxWidth: .infinity, maxHeight: .infinity)
                    .panelStyle()
            } else {
                ContentUnavailableView("没有匹配的应用", systemImage: "magnifyingglass",
                                       description: Text("检查搜索内容和筛选条件。")).panelStyle()
            }
        }
    }
}

private struct ApplicationIcon: View {
    let url: URL
    let side: CGFloat
    @State private var icon: NSImage?
    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable() }
            else { SymbolTile(symbol: "app", color: .indigo, side: side * 0.8) }
        }
        .frame(width: side, height: side)
        .task(id: url) {
            let bundleURL = url
            let data = await Task.detached(priority: .utility) { Self.localIcon(bundleURL) }.value
            guard !Task.isCancelled else { return }
            icon = data.flatMap(NSImage.init(data:)) ?? NSWorkspace.shared.icon(forFile: url.path)
        }
    }

    // Prefer the app's own icon when Launch Services can only return a generic tile.
    nonisolated private static func localIcon(_ url: URL) -> Data? {
        guard let entry = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              !entry.isEmpty, !entry.contains("/"), entry != ".", entry != ".." else { return nil }
        let filename = entry.lowercased().hasSuffix(".icns") ? entry : entry + ".icns"
        let path = url.appendingPathComponent("Contents/Resources").appendingPathComponent(filename)
        guard path.resolvingSymlinksInPath().path == path.path,
              let values = try? path.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let bytes = values.fileSize, bytes <= 8 * 1024 * 1024 else { return nil }
        return try? Data(contentsOf: path, options: .mappedIfSafe)
    }
}

@MainActor
private struct AppDetails: View {
    let app: InstalledApp
    let excluded: [URL]
    @ObservedObject var inventory: AppInventory
    let review: ([Candidate]) -> Void
    @State private var related: [Candidate]?
    @State private var selected = Set<String>()
    @State private var running = false

    private var chosen: [Candidate] { (related ?? []).filter { selected.contains($0.id) } }
    private var notificationCenter: NotificationCenter { NSWorkspace.shared.notificationCenter }
    private var multipleCopies: Bool { inventory.apps.filter { $0.identifier == app.identifier }.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ApplicationIcon(url: app.location, side: 60)
                VStack(alignment: .leading, spacing: 5) {
                    Text(app.name).font(.system(size: 19, weight: .semibold)).lineLimit(1)
                    Text((app.storeReceipt ? "App Store" : "本机应用") + (app.version.isEmpty ? "" : " · " + app.version))
                        .font(.callout).foregroundStyle(Color.subtle).lineLimit(1)
                    Text(app.identifier).font(.caption).foregroundStyle(Color.subtle)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                RevealItem(url: app.location)
            }
            Divider()
            if app.isProtected {
                ContentUnavailableView("已保护此应用", systemImage: "lock.shield",
                                       description: Text("Apple 应用、当前工具和标识不明的应用仅可查看。"))
            } else {
                HStack {
                    Text("关联文件").font(.headline)
                    Spacer()
                    if related == nil { ProgressView().controlSize(.small) }
                    else if !selected.isEmpty {
                        Text("已选 " + Units.bytes(chosen.reduce(0) { $0 + $1.bytes }))
                            .font(.callout).foregroundStyle(Color.breeze)
                    }
                }
                ScrollView {
                    if let related, related.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: multipleCopies ? "lock.shield" : "folder")
                                .font(.system(size: 35, weight: .light)).foregroundStyle(Color.subtle.opacity(0.68))
                            Text(multipleCopies ? "共享数据已受保护" : "没有关联文件").font(.headline)
                            Text(multipleCopies ? "找到了多个标识相同的应用副本。" : "未找到可访问且标识匹配的文件。")
                                .foregroundStyle(Color.subtle).font(.callout)
                        }.frame(maxWidth: .infinity).padding(.top, 60)
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(related ?? []) { item in
                                RelatedRow(item: item, selected: $selected, showID: false)
                            }
                        }
                    }
                }
                Divider()
                if running {
                    Label("应用或其后台组件正在运行，请先退出。", systemImage: "pause.circle")
                        .foregroundStyle(Color.coral).font(.callout)
                } else {
                    Text("重置仅移走勾选的数据，卸载还会移走应用本体。应用数据可能包含文档，请先在访达核对。")
                        .foregroundStyle(Color.subtle).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("重置所选数据…") { submit(uninstall: false) }
                        .buttonStyle(SoftButtonStyle()).disabled(chosen.isEmpty)
                    Spacer()
                    Button("卸载…", role: .destructive) { submit(uninstall: true) }
                        .buttonStyle(.bordered).controlSize(.large).tint(.red)
                }
                .disabled(running || inventory.updates.installing != nil)
            }
        }
        .task(id: excluded) {
            running = app.isRunning
            selected.removeAll()
            related = await inventory.related(to: app, excluding: excluded)
        }
        .onReceive(notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            running = app.isRunning
        }
        .onReceive(notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            running = app.isRunning
        }
    }

    private func submit(uninstall: Bool) {
        running = app.isRunning
        guard !running, !app.isProtected else { return }
        var items = chosen
        if uninstall {
            let info = app.size == nil ? "应用本体 · 大小未知" : "应用本体 · " + app.version
            items.insert(Candidate(url: app.location, kind: .application, bytes: app.size ?? 0,
                                   detail: info, ownerBundleID: app.identifier), at: 0)
        }
        if !items.isEmpty { review(items) }
    }
}

private struct RevealItem: View {
    let url: URL
    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } label: {
            Image(systemName: "folder").foregroundStyle(Color.breeze).frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("在访达中显示 " + url.path)
        .accessibilityLabel("在访达中显示")
    }
}

private struct RelatedRow: View {
    let item: Candidate
    @Binding var selected: Set<String>
    let showID: Bool

    var body: some View {
        HStack(spacing: 9) {
            Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { value in
                if value { selected.insert(item.id) } else { selected.remove(item.id) }
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(showID ? item.name : item.detail).fontWeight(.medium).lineLimit(1)
                    Text(showID ? item.detail : Units.compact(item.url))
                        .font(.caption).foregroundStyle(Color.subtle).lineLimit(1).truncationMode(.middle)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.checkbox)
            Text(Units.bytes(item.bytes)).font(.callout).foregroundStyle(Color.subtle).fixedSize()
            RevealItem(url: item.url)
        }
        .frame(minHeight: 46).help(item.url.path)
    }
}

@MainActor
private struct LeftoversView: View {
    @ObservedObject var inventory: AppInventory
    let review: ([Candidate]) -> Void
    @State private var selected = Set<String>()
    var body: some View {
        let checked = (inventory.leftovers ?? []).filter { selected.contains($0.id) }
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                SymbolTile(symbol: "archivebox", color: .iris, side: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text("查找旧缓存与日志").font(.headline)
                    Text("仅列出目录和对应偏好设置超过 90 天未改动、未发现已安装应用的项目。后台工具仍可能需要它们，请逐项检查。")
                        .font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if inventory.checkingLeftovers {
                    ProgressView().controlSize(.small)
                    Button("取消") { inventory.stopLeftovers() }.buttonStyle(SoftButtonStyle())
                } else {
                    Button(inventory.leftovers == nil ? "开始检查" : "重新检查") {
                        selected.removeAll()
                        inventory.searchLeftovers()
                    }.buttonStyle(SoftButtonStyle())
                }
            }
            Divider()
            if let items = inventory.leftovers, !items.isEmpty {
                ScrollView {
                    LazyVStack {
                        ForEach(items) { item in RelatedRow(item: item, selected: $selected, showID: true) }
                    }
                }
                Divider()
                HStack {
                    Text("已选 \(checked.count) 项 · \(Units.bytes(checked.reduce(0) { $0 + $1.bytes }))").foregroundStyle(Color.subtle)
                    Spacer()
                    Button("核对所选…") { review(checked) }.buttonStyle(AccentButtonStyle()).disabled(checked.isEmpty)
                }
            } else {
                ContentUnavailableView(inventory.checkingLeftovers ? "正在核对应用标识…" :
                                       (inventory.leftovers == nil ? "点击「开始检查」查找疑似残留" : "未发现符合条件的残留"),
                                       systemImage: inventory.leftovers == nil ? "magnifyingglass" : "checkmark.circle")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).panelStyle()
    }
}

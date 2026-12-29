import SwiftUI
import BreezeCore

@MainActor struct ProtectionView: View {
    @ObservedObject private var store: AppStore
    @ObservedObject private var inspector: ThreatInspector
    @State private var enableAV = false
    @State private var privacySelection: Set<String> = []
    @State private var readingPrivacy = false
    @State private var settingsError = false

    init(store: AppStore) {
        self.store = store
        self.inspector = store.inspector
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Picker("防护工具", selection: $inspector.tab) {
                    Text("安全检查").tag(0)
                    Text("隐私痕迹").tag(1)
                    Text("应用权限").tag(2)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 312)
                Spacer()
                if inspector.tab == 0 {
                    if inspector.refreshing {
                        ProgressView().controlSize(.small).accessibilityLabel("正在更新防护状态")
                    } else {
                        Button { Task { await inspector.refresh() } } label: {
                            Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
                        }.buttonStyle(.plain).foregroundStyle(Color.subtle)
                            .help("更新防护状态").accessibilityLabel("更新防护状态")
                    }
                }
                Button { openSettings("") } label: {
                    Label("系统设置", systemImage: "arrow.up.forward.square")
                }.buttonStyle(SoftButtonStyle())
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    switch inspector.tab {
                    case 1: privacy
                    case 2: permissions
                    default:
                        overview
                        inspection
                        if let report = inspector.report { findings(report) }
                    }
                }
                .padding(.bottom, 28)
            }
            .id(inspector.tab)
            .scrollContentBackground(.hidden)
        }
        .padding(.horizontal, 30).padding(.top, 8)
        .task {
            if inspector.statuses.isEmpty { await inspector.refresh() }
        }
        .alert("无法打开系统设置", isPresented: $settingsError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请在「系统设置」的「隐私与安全性」里查看对应项目。")
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.ink)
            .accessibilityAddTraits(.isHeader)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("系统防护状态")
            HStack(spacing: 0) {
                if inspector.statuses.isEmpty {
                    Text(inspector.refreshing ? "正在读取系统防护状态…" : "等待读取系统防护状态")
                        .foregroundStyle(Color.subtle)
                }
                ForEach(inspector.statuses) { item in
                    if item.id != inspector.statuses.first?.id { Divider().frame(height: 47) }
                    let tint: Color = item.active.map { $0 ? .mintLeaf : .coral } ?? .subtle
                    VStack(spacing: 6) {
                        Image(systemName: item.icon).font(.system(size: 22, weight: .medium))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(tint).frame(height: 25).padding(.bottom, 3)
                        Text(item.name).font(.system(size: 13, weight: .medium))
                        Text(item.label).font(.system(size: 12))
                            .foregroundStyle(item.active == false ? Color.coral : Color.subtle)
                            .lineLimit(1).minimumScaleFactor(0.84).help(item.label)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 83)
            .panelStyle(padding: 14)
        }
    }

    private var inspection: some View {
        let hasAntivirus = LocalAV.executable != nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                heading("按需检查")
                Spacer()
                if inspector.busy {
                    ProgressView().controlSize(.small)
                    Text(inspector.progress).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.subtle)
                    Button("取消", action: inspector.cancel).buttonStyle(SoftButtonStyle())
                } else if inspector.interrupted {
                    Text("检查已取消").font(.callout).foregroundStyle(Color.subtle)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    SymbolTile(symbol: "checkmark.shield.fill", color: .breeze, side: 39)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("快速检查").font(.system(size: 14, weight: .semibold))
                        Text("检查应用目录顶层的签名信息，以及启动项的目标路径。")
                            .foregroundStyle(Color.subtle)
                    }
                    Spacer()
                    Button("开始检查") {
                        Task { await inspector.quickScan(excluded: store.generalExclusions) }
                    }.buttonStyle(AccentButtonStyle()).disabled(inspector.busy)
                }
                .padding(.vertical, 14)
                Divider().padding(.leading, 53)
                HStack(spacing: 14) {
                    SymbolTile(symbol: "folder.badge.questionmark", color: .iris, side: 39)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("检查下载项目").font(.system(size: 14, weight: .semibold))
                        Text("选择文件或文件夹，复查应用主程序签名及可运行脚本。")
                            .foregroundStyle(Color.subtle)
                    }
                    Spacer()
                    Button("选择项目…", action: chooseLocation).buttonStyle(SoftButtonStyle()).disabled(inspector.busy)
                }
                .padding(.vertical, 14)
                if hasAntivirus {
                    Toggle("对所选项目额外运行本机 ClamAV 病毒库检查", isOn: $enableAV)
                        .toggleStyle(.checkbox).disabled(inspector.busy)
                        .padding(.leading, 53).padding(.bottom, 14)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 2).font(.system(size: 13))
            .panelStyle(padding: 0)
            if !hasAntivirus {
                Label("未检测到 clamscan。安装 ClamAV 并更新本机病毒库后，可对所选项目查毒。", systemImage: "info.circle")
                    .font(.system(size: 12)).foregroundStyle(Color.subtle)
                    .padding(.horizontal, 3)
            }
        }
    }

    @ViewBuilder private func findings(_ report: ProtectionReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                heading(report.findings.isEmpty ? "检查结果" : "\(report.findings.count) 项待复核")
                Spacer()
                Text(report.stats).font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
            if let location = report.location {
                Text(Units.compact(location)).lineLimit(1).truncationMode(.middle)
            }
            ForEach(report.notes, id: \.self) { Text($0) }
            Text("签名与启动项检查不判定病毒。未签名、本地签名或脚本也可能来自可信开发者。")
            if !report.unresolved.isEmpty {
                DisclosureGroup("本机无法离线验证 \(report.unresolved.count) 项证书链") {
                    ForEach(report.unresolved, id: \.self) { url in
                        HStack {
                            Text(Units.compact(url)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            reveal(url)
                        }
                    }
                }
            }
        }
        .font(.system(size: 13)).foregroundStyle(Color.subtle)
        if !report.findings.isEmpty {
            let items = report.findings.sorted { $0.positive && !$1.positive }
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    if item.id != items.first?.id { Divider().padding(.leading, 48) }
                    HStack(spacing: 12) {
                        SymbolTile(symbol: item.positive ? "exclamationmark.shield" : "doc.text.magnifyingglass",
                                   color: item.positive ? .red : .coral, side: 36)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.url.lastPathComponent).font(.system(size: 14, weight: .medium))
                                .lineLimit(1).truncationMode(.middle)
                            Text(item.reason).font(.system(size: 12)).foregroundStyle(Color.subtle)
                        }
                        Spacer()
                        reveal(item.url)
                        if let candidate = item.candidate {
                            Button("复核移除") { store.review([candidate]) }.buttonStyle(SoftButtonStyle())
                        }
                    }
                    .help(Units.compact(item.url)).padding(.vertical, 11)
                }
            }
            .padding(.horizontal, 11).panelStyle(padding: 5)
        }
    }

    private func chooseLocation() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.resolvesAliases = false
        panel.prompt = "检查"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let root = panel.url else { return }
        Task { await inspector.check(location: root, antivirus: enableAV, excluded: store.generalExclusions) }
    }

    @ViewBuilder private var privacy: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    heading("浏览记录与最近文稿")
                    Text("选择检查范围，找到记录后再逐项决定是否移除。").foregroundStyle(Color.subtle)
                }
                Spacer()
                if readingPrivacy { ProgressView().controlSize(.small) }
                Button(inspector.privacy == nil ? "检查记录" : "重新检查") {
                    Task {
                        readingPrivacy = true
                        privacySelection = []
                        await inspector.inspectPrivacy(excluded: store.generalExclusions)
                        readingPrivacy = false
                    }
                }
                .buttonStyle(AccentButtonStyle()).disabled(readingPrivacy || inspector.sources.isEmpty)
            }
            VStack(spacing: 0) {
                ForEach(PrivacyTrace.Source.allCases) { source in
                    if source != PrivacyTrace.Source.allCases.first { Divider().padding(.leading, 43) }
                    HStack(spacing: 12) {
                        SymbolTile(symbol: source == .recent ? "doc.text" : "globe",
                                   color: source == .recent ? .iris : .ocean, side: 31)
                        Text(source.rawValue).font(.system(size: 14, weight: .medium))
                        Spacer()
                        Text(source.description).font(.system(size: 12)).foregroundStyle(Color.subtle)
                        Toggle(source.rawValue, isOn: Binding(
                            get: { inspector.sources.contains(source) },
                            set: { enabled in
                                if enabled { inspector.sources.insert(source) } else { inspector.sources.remove(source) }
                                privacySelection = []
                            }
                        )).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(.breeze)
                            .disabled(readingPrivacy)
                    }
                    .frame(minHeight: 49)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 10).panelStyle(padding: 6)
            Text("请先退出浏览器。只按文件列出记录，不读取网址，不移除密码、Cookie 或文稿原件。移除 History 会清空该配置的本机浏览和下载记录，同步服务可能重新写入。")
                .font(.system(size: 12)).foregroundStyle(Color.subtle).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Safari 可在「历史记录」菜单中按时间范围清除记录。")
                    .foregroundStyle(Color.subtle)
                Spacer()
                Button("打开 Safari") {
                    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
                        NSWorkspace.shared.openApplication(at: app, configuration: .init())
                    }
                }.buttonStyle(SoftButtonStyle())
            }
        }
        if let result = inspector.privacy {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(result.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle").foregroundStyle(Color.subtle)
                }
                let selected = result.entries.filter { privacySelection.contains($0.id) }
                HStack {
                    heading(result.entries.isEmpty ? "暂无可处理的记录" : "\(result.entries.count) 项记录")
                    Spacer()
                    if !selected.isEmpty {
                        Text("已选 \(selected.count) 项 · \(Units.bytes(selected.reduce(0) { $0 + $1.bytes }))")
                            .foregroundStyle(Color.subtle)
                        Button("复核移除") { store.review(selected) }.buttonStyle(AccentButtonStyle())
                    }
                }
                if !result.entries.isEmpty {
                    LazyVStack(spacing: 0) {
                        ForEach(result.entries) { entry in
                            if entry.id != result.entries.first?.id { Divider().padding(.leading, 22) }
                            HStack(spacing: 12) {
                                Toggle(entry.detail, isOn: Binding(
                                    get: { privacySelection.contains(entry.id) },
                                    set: { if $0 { privacySelection.insert(entry.id) } else { privacySelection.remove(entry.id) } }
                                )).toggleStyle(.checkbox).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(Units.bytes(entry.bytes)).foregroundStyle(Color.subtle).monospacedDigit()
                                reveal(entry.url)
                            }
                            .help(Units.compact(entry.url)).frame(minHeight: 42)
                        }
                    }.padding(.horizontal, 10).panelStyle(padding: 6)
                }
            }
        }
    }

    private struct Permission: Identifiable {
        let title, icon, id: String
        let color: Color
        init(_ title: String, _ icon: String, _ anchor: String, _ color: Color) {
            self.title = title
            self.icon = icon
            self.id = anchor
            self.color = color
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("在系统设置里查看哪些应用能访问你的数据。更改权限后，部分应用需要重新启动。")
                .foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 18) {
                permissionsGroup("文件与个人数据", links: [
                    Permission("完全磁盘访问", "internaldrive", "Privacy_AllFiles", .subtle),
                    Permission("文件与文件夹", "folder.fill", "Privacy_FilesAndFolders", .ocean),
                    Permission("照片", "photo.on.rectangle", "Privacy_Photos", .iris),
                    Permission("定位服务", "location.fill", "Privacy_LocationServices", .breeze),
                    Permission("相机", "camera.fill", "Privacy_Camera", .mintLeaf)
                ])
                permissionsGroup("录制与控制", links: [
                    Permission("麦克风", "mic.fill", "Privacy_Microphone", .coral),
                    Permission("屏幕与系统录音", "display", "Privacy_ScreenCapture", .iris),
                    Permission("辅助功能", "figure.wave", "Privacy_Accessibility", .breeze),
                    Permission("输入监控", "keyboard", "Privacy_ListenEvent", .subtle),
                    Permission("自动化", "gearshape.2", "Privacy_Automation", .ocean)
                ])
            }
        }
    }

    private func permissionsGroup(_ title: String, links: [Permission]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(title)
            VStack(spacing: 0) {
                ForEach(links) { link in
                    if link.id != links.first?.id { Divider().padding(.leading, 53).padding(.trailing, 10) }
                    UtilityLinkRow(title: link.title, icon: link.icon, tint: link.color, external: true) {
                        openSettings(link.id)
                    }.help("前往系统设置")
                }
            }.panelStyle(padding: 6)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openSettings(_ anchor: String) {
        let suffix = anchor.isEmpty ? "" : "?" + anchor
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security" + suffix)!
        settingsError = !NSWorkspace.shared.open(url)
    }

    private func reveal(_ url: URL) -> some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
            Image(systemName: "folder").frame(width: 26, height: 26).foregroundStyle(Color.subtle)
        }.buttonStyle(.plain).help("在访达中显示").accessibilityLabel("在访达中显示")
    }
}

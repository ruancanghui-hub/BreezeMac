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
        VStack(alignment: .leading, spacing: 16) {
            Picker("防护工具", selection: $inspector.tab) {
                Text("安全检查").tag(0)
                Text("隐私痕迹").tag(1)
                Text("应用权限").tag(2)
            }
            .labelsHidden().pickerStyle(.segmented)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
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
            .scrollContentBackground(.hidden)
        }
        .padding(.horizontal, 30)
        .task {
            if inspector.statuses.isEmpty { await inspector.refresh() }
        }
        .alert("无法打开系统设置", isPresented: $settingsError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请在「系统设置」的「隐私与安全性」里查看对应项目。")
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("系统防护状态").font(.system(size: 16, weight: .semibold))
                Spacer()
                if inspector.refreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await inspector.refresh() } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                    }.buttonStyle(.plain).foregroundStyle(Color.subtle).help("更新防护状态")
                }
                Button("系统设置") { openSettings("") }.buttonStyle(SoftButtonStyle())
            }
            HStack(alignment: .top, spacing: 0) {
                ForEach(inspector.statuses) { item in
                    let tint: Color = item.active.map { $0 ? .breeze : .coral } ?? .subtle
                    VStack(spacing: 6) {
                        Image(systemName: item.icon).font(.system(size: 20, weight: .medium))
                            .foregroundStyle(tint).frame(height: 24).padding(.bottom, 3)
                        Text(item.name).font(.system(size: 13, weight: .medium))
                        Text(item.label).font(.system(size: 12)).foregroundStyle(tint)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 72)
        }.panelStyle()
    }

    private var inspection: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 14) {
                SymbolTile(symbol: "shield.lefthalf.filled", color: .breeze, side: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text(inspector.busy ? inspector.progress : "快速检查").font(.system(size: 16, weight: .semibold))
                    Text("检查应用目录顶层的签名信息，以及启动项的目标路径。")
                        .font(.system(size: 13)).foregroundStyle(Color.subtle)
                }
                Spacer()
                if inspector.busy {
                    ProgressView().controlSize(.small)
                    Button("取消") { inspector.cancel() }.buttonStyle(SoftButtonStyle())
                } else {
                    Button("开始检查") {
                        Task { await inspector.quickScan(excluded: store.excluded) }
                    }.buttonStyle(AccentButtonStyle())
                }
            }
            Divider()
            HStack(spacing: 14) {
                SymbolTile(symbol: "folder.badge.questionmark", color: .ocean, side: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text("检查下载项目").font(.system(size: 16, weight: .semibold))
                    Text("选择文件或文件夹，复查应用主程序签名及可运行脚本。")
                        .font(.system(size: 13)).foregroundStyle(Color.subtle)
                }
                Spacer()
                Button("选择项目…", action: chooseLocation).buttonStyle(SoftButtonStyle()).disabled(inspector.busy)
            }
            if LocalAV.executable != nil {
                Toggle("对所选项目额外运行本机 ClamAV 病毒库检查", isOn: $enableAV)
                    .toggleStyle(.checkbox).disabled(inspector.busy).font(.system(size: 13))
            } else {
                Label("未检测到 clamscan。安装 ClamAV 并更新本机病毒库后，可对所选项目查毒。", systemImage: "info.circle")
                    .font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
        }.panelStyle()
        .overlay(alignment: .bottomLeading) {
            if inspector.interrupted {
                Text("检查已取消").font(.caption).foregroundStyle(Color.subtle).offset(y: 18)
            }
        }
    }

    @ViewBuilder private func findings(_ report: ProtectionReport) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(report.findings.isEmpty ? "检查结果" : "\(report.findings.count) 项待复核")
                    .font(.system(size: 16, weight: .semibold))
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
        .font(.system(size: 13)).foregroundStyle(Color.subtle).padding(.horizontal, 3)
        ForEach(report.findings.sorted { $0.positive && !$1.positive }) { item in
            HStack(spacing: 12) {
                SymbolTile(symbol: item.positive ? "exclamationmark.shield" : "doc.text.magnifyingglass",
                           color: item.positive ? .red : .coral)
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
            .help(Units.compact(item.url)).panelStyle(padding: 13)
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
        Task { await inspector.check(location: root, antivirus: enableAV, excluded: store.excluded) }
    }

    @ViewBuilder private var privacy: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "eye.slash", color: .iris, side: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text("浏览记录与最近文稿").font(.system(size: 16, weight: .semibold))
                    Text("选择检查范围，找到记录后再逐项决定是否移除。").foregroundStyle(Color.subtle)
                }
                Spacer()
                if readingPrivacy { ProgressView().controlSize(.small) }
                Button(inspector.privacy == nil ? "检查记录" : "重新检查") {
                    Task {
                        readingPrivacy = true
                        privacySelection = []
                        await inspector.inspectPrivacy(excluded: store.excluded)
                        readingPrivacy = false
                    }
                }
                .buttonStyle(AccentButtonStyle()).disabled(readingPrivacy || inspector.sources.isEmpty)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(PrivacyTrace.Source.allCases) { source in
                    Toggle(isOn: Binding(
                        get: { inspector.sources.contains(source) },
                        set: { enabled in
                            if enabled { inspector.sources.insert(source) } else { inspector.sources.remove(source) }
                            privacySelection = []
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.rawValue).font(.system(size: 14, weight: .semibold))
                            Text(source.description).font(.system(size: 12)).foregroundStyle(Color.subtle)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch).controlSize(.small).tint(.breeze)
                    .padding(14).background(Color.canvas, in: RoundedRectangle(cornerRadius: 12))
                    .disabled(readingPrivacy)
                }
            }
            Text("请先退出浏览器。只按文件列出记录，不读取网址，不移除密码、Cookie 或文稿原件。移除 History 会清空该配置的本机浏览和下载记录，同步服务可能重新写入。")
                .font(.system(size: 13)).foregroundStyle(Color.subtle).lineSpacing(3)
            Divider()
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
        }.panelStyle()
        if let result = inspector.privacy {
            ForEach(result.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").foregroundStyle(Color.subtle)
            }
            let selected = result.entries.filter { privacySelection.contains($0.id) }
            HStack {
                Text(result.entries.isEmpty ? "暂无可处理的记录" : "\(result.entries.count) 项记录")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                if !selected.isEmpty {
                    Text("已选 \(selected.count) 项 · \(Units.bytes(selected.reduce(0) { $0 + $1.bytes }))")
                        .foregroundStyle(Color.subtle)
                    Button("复核移除") { store.review(selected) }.buttonStyle(AccentButtonStyle())
                }
            }
            ForEach(result.entries) { entry in
                HStack(spacing: 12) {
                    Toggle(entry.detail, isOn: Binding(
                        get: { privacySelection.contains(entry.id) },
                        set: { if $0 { privacySelection.insert(entry.id) } else { privacySelection.remove(entry.id) } }
                    )).toggleStyle(.checkbox).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Units.bytes(entry.bytes)).foregroundStyle(Color.subtle).monospacedDigit()
                    reveal(entry.url)
                }
                .help(Units.compact(entry.url)).panelStyle(padding: 13)
            }
        }
    }

    @ViewBuilder private var permissions: some View {
        Text("在系统设置里查看哪些应用能访问你的数据。更改权限后，部分应用需要重新启动。")
            .foregroundStyle(Color.subtle)
        let links = [
            ("folder.badge.gearshape", "完全磁盘访问", "Privacy_AllFiles"),
            ("doc.on.doc", "文件与文件夹", "Privacy_FilesAndFolders"),
            ("camera", "相机", "Privacy_Camera"),
            ("mic", "麦克风", "Privacy_Microphone"),
            ("rectangle.inset.filled.and.person.filled", "屏幕与系统录音", "Privacy_ScreenCapture"),
            ("figure.wave", "辅助功能", "Privacy_Accessibility"),
            ("keyboard", "输入监控", "Privacy_ListenEvent"),
            ("location", "定位服务", "Privacy_LocationServices"),
            ("photo.on.rectangle", "照片", "Privacy_Photos"),
            ("gearshape.2", "自动化", "Privacy_Automation")
        ]
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            ForEach(links, id: \.2) { symbol, title, anchor in
                Button { openSettings(anchor) } label: {
                    HStack(spacing: 12) {
                        SymbolTile(symbol: symbol, color: .breeze, side: 36)
                        Text(title).font(.system(size: 14, weight: .medium))
                        Spacer()
                        Image(systemName: "arrow.up.forward").foregroundStyle(Color.subtle)
                    }.panelStyle(padding: 14).contentShape(Rectangle())
                }.buttonStyle(.plain).help("前往系统设置")
            }
        }
    }

    private func openSettings(_ anchor: String) {
        let suffix = anchor.isEmpty ? "" : "?" + anchor
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security" + suffix)!
        settingsError = !NSWorkspace.shared.open(url)
    }

    private func reveal(_ url: URL) -> some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
            Image(systemName: "folder").frame(width: 26, height: 26).foregroundStyle(Color.subtle)
        }.buttonStyle(.plain).help("在访达中显示")
    }
}

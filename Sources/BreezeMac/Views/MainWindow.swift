import SwiftUI
import BreezeCore

struct MainWindow: View {
    @ObservedObject var store: AppStore
    @State private var sidebarVisible = true
    @State private var showingSearch = false
    @State private var history: [Page] = []
    @State private var next: [Page] = []
    @State private var traveling = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                Sidebar(store: store, toggle: toggle)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                header.zIndex(1)
                GeometryReader { frame in
                    content.frame(width: min(frame.size.width, 1240), height: frame.size.height)
                        .frame(maxWidth: .infinity)
                        .id(store.page)
                }
            }
        }
        .foregroundStyle(Color.ink)
        .background { BreezeBackdrop(home: store.page == .home) }
        .ignoresSafeArea()
        .onChange(of: store.page) { old, _ in
            if traveling { traveling = false; return }
            history.append(old)
            if history.count > 40 { history.removeFirst() }
            next.removeAll()
        }
        .sheet(item: $store.confirmRelease) { request in CacheReleaseSheet(request: request, store: store) }
        .sheet(item: $store.reviewPlan) { plan in MoveReview(plan: plan, store: store) }
        .sheet(isPresented: $store.browserSheet) { BrowserCareView().tint(.breeze) }
        .sheet(isPresented: $store.mailSheet) { MailCareView().tint(.breeze) }
        .alert(item: $store.feedback) { feedback in
            Alert(title: Text(feedback.title), message: Text(feedback.message), dismissButton: .default(Text("知道了")))
        }
        .alert("开始擦拭屏幕？", isPresented: $store.showScreenCare) {
            Button("取消", role: .cancel) {}
            Button("开始") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { ScreenCare.shared.start() }
            }
        } message: {
            Text("所有屏幕将变黑，应用内的普通按键和鼠标输入暂停。连续按两次 Esc 退出，或等待 2 分钟。系统快捷键仍然有效。")
        }
    }

    private func toggle() {
        withAnimation(still ? nil : .snappy(duration: 0.25)) { sidebarVisible.toggle() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if !sidebarVisible {
                SidebarSwitch(toggle: toggle).padding(.leading, 67)
            }
            HStack(spacing: 0) {
                Button {
                    guard let page = history.popLast() else { return }
                    traveling = true
                    next.append(store.page)
                    store.page = page
                } label: { ToolbarGlyph("chevron.left", width: 32) }
                .keyboardShortcut("[", modifiers: .command)
                .accessibilityLabel("返回").help("返回 (⌘[)").disabled(history.isEmpty)
                Button {
                    guard let page = next.popLast() else { return }
                    traveling = true
                    history.append(store.page)
                    store.page = page
                } label: { ToolbarGlyph("chevron.right", width: 32) }
                .keyboardShortcut("]", modifiers: .command)
                .accessibilityLabel("前进").help("前进 (⌘])").disabled(next.isEmpty)
            }
            .padding(.horizontal, 3).controlSurface(Capsule())
            if store.page != .home {
                Text(store.page.rawValue).font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            if store.moving {
                ProgressView().controlSize(.small)
                Text(store.moveStatus).font(.callout).monospacedDigit()
                Button("停止") { store.stopMoving() }.buttonStyle(SoftButtonStyle())
            } else if let operation = store.active, operation.page != store.page {
                Button("返回扫描进度") { store.page = operation.page }.buttonStyle(SoftButtonStyle())
            }
            HStack(spacing: 1) {
                Button { showingSearch.toggle() } label: { ToolbarGlyph("magnifyingglass") }
                    .accessibilityLabel("搜索功能").help("搜索功能 (⌘K)")
                    .keyboardShortcut("k", modifiers: .command)
                    .popover(isPresented: $showingSearch, arrowEdge: .bottom) {
                        FeatureSearch(store: store) { showingSearch = false }
                    }
                SettingsLink { ToolbarGlyph("gearshape") }
                    .accessibilityLabel("设置").help("扫描设置与排除项 (⌘,)")
            }.padding(.horizontal, 3).controlSurface(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 30).frame(height: 68)
        .background(WindowDragArea())
    }

    @ViewBuilder var content: some View {
        switch store.page {
        case .home: Dashboard(store: store, monitor: store.monitor, inspector: store.inspector, inventory: store.inventory)
        case .cleanup: CleaningPage(store: store)
        case .developer: DeveloperPage(store: store, model: store.developer)
        case .performance: PerformanceView(store: store, monitor: store.monitor)
        case .network: NetworkPage(model: store.network, vpn: store.network.vpn, speed: store.speed) { store.browserSheet = true }
        case .protection: ProtectionView(store: store)
        case .apps: ApplicationsView(store: store)
        case .files: FilePage(store: store)
        case .map: SpacePage(store: store)
        case .history: HistoryPage(store: store)
        case .tools: Toolbox(store: store)
        }
    }
}


private struct WindowDragArea: NSViewRepresentable {
    final class Area: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> NSView { Area() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct SidebarSwitch: View {
    let toggle: () -> Void
    var body: some View {
        Button(action: toggle) { ToolbarGlyph("sidebar.left") }
            .buttonStyle(.plain)
            .keyboardShortcut("s", modifiers: [.command, .control])
            .accessibilityLabel("显示或隐藏侧栏").help("显示或隐藏侧栏 (⌃⌘S)")
    }
}

private struct ToolbarGlyph: View {
    let name: String
    var width: CGFloat
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    init(_ name: String, width: CGFloat = 36) { self.name = name; self.width = width }

    var body: some View {
        Image(systemName: name).font(.system(size: 15, weight: .medium))
            .foregroundStyle(Color.ink.opacity(enabled ? 0.83 : 0.35))
            .frame(width: width, height: 35)
            .background(hovered && enabled ? Color.ink.opacity(0.065) : .clear, in: Circle().inset(by: 2))
            .contentShape(Rectangle()).onHover { hovered = $0 }
    }
}

struct BreezeBackdrop: View {
    var home: Bool
    var body: some View {
        GeometryReader { geometry in
            let length = min(geometry.size.width, 1400)
            ZStack {
                Color.canvas
                if home {
                    RadialGradient(colors: [.adaptive(0xDBF3FF, 0x163A51), .clear],
                                   center: .init(x: 0.58, y: 0.15), startRadius: 0, endRadius: length * 0.44)
                    RadialGradient(colors: [.adaptive(0xDBDEFF, 0x31325C), .clear],
                                   center: .init(x: 0.91, y: 0.1), startRadius: 0, endRadius: length * 0.41)
                    RadialGradient(colors: [.adaptive(0xE9F2FF, 0x19263B), .clear],
                                   center: .init(x: 0.22, y: 0), startRadius: 0, endRadius: length * 0.48)
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct Sidebar: View {
    @ObservedObject var store: AppStore
    let toggle: () -> Void
    @State private var hovered: Page?
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var still
    @Namespace private var focus

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                SidebarSwitch(toggle: toggle)
            }.frame(height: 48).background(WindowDragArea())
            HStack(spacing: 9) {
                BrandIcon().frame(width: 32, height: 32)
                Text("BreezeMac").font(.system(size: 19, weight: .bold, design: .rounded))
            }.padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 13)
            row(.home)
            section("管理", pages: [.cleanup, .developer, .protection, .performance, .network, .apps, .files])
            section("更多", pages: [.map, .tools, .history])
            Spacer(minLength: 14)
            DriveStatus(monitor: store.monitor) { store.openDiskLens() }
        }
        .padding(.horizontal, 12).padding(.bottom, 18)
        .frame(width: 209).frame(maxHeight: .infinity)
        .background {
            let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
            if opaque { shape.fill(Color.panel) }
            else if #available(macOS 26, *) {
                shape.fill(Color.panel.opacity(0.53))
                    .glassEffect(.regular, in: shape)
                    .overlay(shape.strokeBorder(Color.surfaceLine, lineWidth: 0.65))
                    .shadow(color: Color.black.opacity(0.035), radius: 8, y: 3)
            } else {
                shape.fill(.regularMaterial)
                    .overlay(shape.strokeBorder(Color.surfaceLine, lineWidth: 0.6))
            }
        }
        .padding([.leading, .vertical], 10)
    }

    private func section(_ label: String, pages: [Page]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.subtle).padding(.leading, 12).padding(.bottom, 5)
                .accessibilityAddTraits(.isHeader)
            ForEach(pages) { page in row(page) }
        }.padding(.top, 12)
    }

    private func row(_ page: Page) -> some View {
        let selected = store.page == page
        return Button { store.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol).font(.system(size: 15, weight: .medium))
                    .frame(width: 21).foregroundStyle(selected ? Color.breeze : Color.ink.opacity(0.75))
                Text(page.rawValue).font(.system(size: 14, weight: selected ? .semibold : .regular))
                Spacer()
                if store.active?.page == page { ProgressView().controlSize(.small) }
            }.foregroundStyle(selected ? Color.breeze : Color.ink)
                .padding(.horizontal, 12).frame(height: 33)
                .background {
                    if selected {
                        Capsule().fill(Color.breeze.opacity(0.13)).matchedGeometryEffect(id: "selected", in: focus)
                    } else if hovered == page {
                        Capsule().fill(Color.ink.opacity(0.055))
                    }
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .onHover { inside in hovered = inside ? page : nil }
            .animation(still ? nil : .easeInOut(duration: 0.17), value: selected)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum FeatherArtwork {
    static let picture: NSImage? = {
        if let url = Bundle.main.url(forResource: "Feather", withExtension: "png") { return NSImage(contentsOf: url) }
        guard Bundle.main.bundleURL.pathExtension != "app" else { return nil }
        return NSImage(contentsOf: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Artwork/Feather.png"))
    }()
}

struct BrandIcon: View {
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size.width
            let shape = RoundedRectangle(cornerRadius: size * 0.245, style: .continuous)
            ZStack {
                shape.fill(LinearGradient(colors: [Color(red: 0.20, green: 0.76, blue: 1),
                                                   Color(red: 0.12, green: 0.36, blue: 0.94),
                                                   Color(red: 0.28, green: 0.15, blue: 0.77)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                if let image = FeatherArtwork.picture {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: size * 0.86)
                        .rotationEffect(.degrees(-12))
                } else {
                    Image(systemName: "wind").foregroundStyle(.white)
                }
            }.frame(width: size, height: size)
                .overlay(shape.strokeBorder(.white.opacity(0.34), lineWidth: 1))
                .shadow(color: .blue.opacity(0.19), radius: 3, y: 2)
        }.accessibilityHidden(true)
    }
}

private struct DriveStatus: View {
    @ObservedObject var monitor: SystemMonitor
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "internaldrive.fill").symbolRenderingMode(.hierarchical)
                    Text("启动磁盘").fontWeight(.medium)
                    Spacer()
                    if monitor.diskTotal > 0 {
                        Text(Units.percent(monitor.diskPercent)).foregroundStyle(Color.subtle).monospacedDigit()
                    }
                }.font(.system(size: 13))
                GeometryReader { rect in
                    Capsule().fill(Color.ink.opacity(0.09)).overlay(alignment: .leading) {
                        Capsule().fill(Color.breeze)
                            .frame(width: rect.size.width * min(1, max(0, monitor.diskPercent / 100)))
                    }
                }.frame(height: 5)
                Text(monitor.diskTotal > 0 ? "可用 " + Units.bytes(monitor.diskFree) : "正在读取容量")
                    .font(.system(size: 12)).foregroundStyle(Color.subtle)
            }.padding(.horizontal, 11).padding(.vertical, 5).contentShape(Rectangle())
        }.buttonStyle(.plain).help("查看空间透视")
    }
}

import SwiftUI
import BreezeCore

struct MainWindow: View {
    @ObservedObject var store: AppStore
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(store: store)
            Rectangle().fill(Color.hair.opacity(0.8)).frame(width: 1)
            VStack(spacing: 0) {
                header
                GeometryReader { frame in
                    content.frame(width: frame.size.width, height: frame.size.height).id(store.page)
                }
            }.background(Color.canvas)
        }
        .foregroundStyle(Color.ink)
        .ignoresSafeArea()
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

    var header: some View {
        HStack(spacing: 14) {
            Text(store.page.rawValue).font(.system(size: 23, weight: .bold))
            if store.page == .home && store.checkDate == nil, let date = store.latest {
                Text("上次体检 " + date.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(Color.subtle)
            }
            Spacer()
            if store.moving {
                ProgressView().controlSize(.small)
                Text("正在核对并移动…").font(.callout)
            } else if let operation = store.active, operation.page != store.page {
                Button("返回扫描进度") { store.page = operation.page }.buttonStyle(SoftButtonStyle())
            } else if store.page == .home {
                Label("本地体检", systemImage: "lock.shield").foregroundStyle(Color.subtle).font(.system(size: 13))
                    .help("体检在本机执行，不上传文件。")
            } else if store.page == .tools {
                Text("按需使用").font(.callout).foregroundStyle(Color.subtle)
            }
            SettingsLink {
                Image(systemName: "slider.horizontal.3").font(.system(size: 16, weight: .medium))
                    .frame(width: 34, height: 34)
                    .background(Color.panel, in: .circle).overlay(Circle().strokeBorder(Color.hair, lineWidth: 0.8))
            }.buttonStyle(.plain).help("扫描设置与排除项")
        }.padding(.horizontal, 30).frame(height: 80)
    }

    @ViewBuilder var content: some View {
        switch store.page {
        case .home: Dashboard(store: store, monitor: store.monitor, inspector: store.inspector, inventory: store.inventory)
        case .cleanup: CleaningPage(store: store)
        case .performance: PerformanceView(monitor: store.monitor, maintenance: store.showMaintenance)
        case .protection: ProtectionView(store: store)
        case .apps: ApplicationsView(store: store)
        case .files: FilePage(store: store)
        case .map: SpacePage(store: store)
        case .history: HistoryPage(store: store)
        case .tools: Toolbox(store: store)
        }
    }
}

private struct Sidebar: View {
    @ObservedObject var store: AppStore
    @State private var hovered: Page?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                BrandIcon().frame(width: 34, height: 34)
                Text("BreezeMac").font(.system(size: 20, weight: .bold, design: .rounded))
            }.padding(.leading, 9).padding(.top, 49).padding(.bottom, 23)
            ForEach(Page.allCases) { page in
                if page == .map {
                    Rectangle().fill(Color.hair).frame(height: 1).padding(.horizontal, 11).padding(.vertical, 14)
                }
                let selected = store.page == page
                Button {
                    store.page = page
                } label: {
                    HStack(spacing: 13) {
                        Image(systemName: page.symbol).font(.system(size: 16, weight: .medium)).frame(width: 22)
                        Text(page.rawValue).font(.system(size: 14, weight: selected ? .semibold : .medium))
                        Spacer()
                        if store.active?.page == page { ProgressView().controlSize(.small) }
                    }.foregroundStyle(selected ? Color.breeze : Color.ink.opacity(0.83))
                        .padding(.horizontal, 14).frame(height: 41)
                        .background(selected ? Color.tide : hovered == page ? Color.subtle.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: 11))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .onHover { inside in hovered = inside ? page : nil }
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 15)
            DriveCard(monitor: store.monitor) { store.page = .map }
        }.padding(.horizontal, 16).padding(.bottom, 22)
            .frame(width: 208).background(Color.panel)
    }
}

struct BrandIcon: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.20, green: 0.84, blue: 0.76), Color(red: 0.0, green: 0.52, blue: 0.53), Color(red: 0.04, green: 0.40, blue: 0.57)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Image(systemName: "wind").font(.system(size: 20, weight: .bold)).foregroundStyle(.white))
            .shadow(color: Color.breeze.opacity(0.22), radius: 4, y: 3)
    }
}

private struct DriveCard: View {
    @ObservedObject var monitor: SystemMonitor
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 9) {
                Label("启动磁盘", systemImage: "internaldrive").font(.system(size: 13, weight: .semibold))
                GeometryReader { rect in
                    Capsule().fill(Color.hair).overlay(alignment: .leading) {
                        Capsule().fill(Color.breeze).frame(width: rect.size.width * min(1, max(0, monitor.diskPercent / 100)))
                    }
                }.frame(height: 5)
                Text(monitor.diskTotal > 0 ? "\(Units.bytes(monitor.diskFree)) 可用" : "正在读取容量")
                    .font(.system(size: 12)).foregroundStyle(Color.subtle)
            }.padding(13).background(Color.canvas, in: RoundedRectangle(cornerRadius: 13))
        }.buttonStyle(.plain).help("分析文件夹占用")
    }
}

import SwiftUI
import BreezeCore

struct Dashboard: View {
    @ObservedObject var store: AppStore
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var inspector: ThreatInspector
    @ObservedObject var inventory: AppInventory
    @Environment(\.colorScheme) private var scheme
    @AppStorage("smartDownloads") private var downloads = true
    @State private var hovering: Kind?
    private var scanning: Bool { store.active == .smart }
    private var checked: Bool { store.checkDate != nil && !scanning }
    private var suggested: [Candidate] { store.cleaning?.items.filter(\.suggested) ?? [] }

    var body: some View {
        GeometryReader { frame in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero(height: checked ? 186 : min(310, max(215, frame.size.height - 397)))
                    if checked {
                        sectionHeading("体检结果", detail: "查看各项详情后再决定是否处理")
                        scanResults
                    } else {
                        sectionHeading("实时状态", detail: monitor.advice)
                        HStack(spacing: 14) {
                            meter("CPU 负载", monitor.cpu, monitor.cpuReady, "cpu", .breeze, "处理器")
                            meter("内存占用", monitor.memoryPercent, monitor.memoryReady, "memorychip", .iris,
                                  "\(memorySize(monitor.memoryUsed)) / \(memorySize(monitor.memoryTotal))")
                            meter("磁盘占用", monitor.diskPercent, monitor.diskTotal > 0, "internaldrive", .ocean,
                                  "\(Units.bytes(monitor.diskTotal - monitor.diskFree)) / \(Units.bytes(monitor.diskTotal))")
                        }
                        HStack {
                            Text("常用工具").font(.system(size: 17, weight: .semibold))
                            Spacer()
                            Button { store.page = .tools } label: {
                                HStack(spacing: 4) { Text("全部工具"); Image(systemName: "chevron.right").font(.caption) }
                            }.buttonStyle(.plain).foregroundStyle(Color.breeze)
                        }.padding(.top, 26).padding(.bottom, 13)
                        HStack(spacing: 14) {
                            ForEach([Kind.developer, .duplicate, .large, .application]) { kind in
                                Button { store.open(kind) } label: {
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack {
                                            SymbolTile(symbol: kind.symbol, color: kind.color, side: 34)
                                            Spacer()
                                            Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(hovering == kind ? kind.color : Color.subtle.opacity(0.6))
                                        }
                                        Text(kind == .application ? "应用管理" : kind.title)
                                            .font(.system(size: 14, weight: .semibold)).padding(.top, 4)
                                        Text(kind.info).font(.system(size: 12)).foregroundStyle(Color.subtle).lineLimit(1)
                                            .minimumScaleFactor(0.85)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                        .panelStyle(padding: 15).contentShape(Rectangle())
                                        .offset(y: hovering == kind ? -2 : 0)
                                }.buttonStyle(.plain).disabled(store.busy)
                                    .onHover { inside in withAnimation(.easeOut(duration: 0.16)) { hovering = inside ? kind : nil } }
                            }
                        }
                    }
                }.padding(.horizontal, 30).padding(.bottom, 24)
            }
        }
    }

    private func sectionHeading(_ title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 17, weight: .semibold))
            HStack(spacing: 6) {
                Circle().fill(Color.breeze).frame(width: 6, height: 6)
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
            Spacer()
        }.padding(.top, 26).padding(.bottom, 13)
    }

    private func hero(height: CGFloat) -> some View {
        GeometryReader { size in
            ZStack(alignment: .leading) {
                LinearGradient(colors: [.adaptive(0xE1F7F2, 0x173F40), .adaptive(0xE2F5F8, 0x1C414F), .adaptive(0xCEEBFC, 0x183858)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(Color.white.opacity(scheme == .dark ? 0.05 : 0.22))
                    .frame(width: size.size.width * 0.50)
                    .position(x: size.size.width * 0.81, y: size.size.height * 0.06)
                if let image = HeroArt.picture {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: size.size.width * (checked ? 0.46 : 0.51), height: height - 6)
                        .rotationEffect(.degrees(-3))
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 13)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(scanning ? "正在体检…" : checked ? "体检完成" : "给 Mac 来次体检")
                        .font(.system(size: checked ? 28 : 32, weight: .bold))
                        .foregroundStyle(Color.adaptive(0x123F45, 0xEBFFFC))
                    if scanning {
                        Text(store.status).lineLimit(1).truncationMode(.middle).font(.system(size: 14))
                            .padding(.top, 11).foregroundStyle(Color.subtle)
                        ProgressView(value: Double(store.step + 1), total: 5).frame(width: 230).padding(.top, 14)
                        Button("取消扫描") { store.cancel() }.buttonStyle(SoftButtonStyle()).padding(.top, 16)
                    } else if checked {
                        Text(suggested.isEmpty ? "没有建议移除的旧缓存或日志" : "建议核对 \(suggested.count) 项旧缓存与日志，约 \(Units.bytes(suggested.total))")
                            .font(.system(size: 14)).padding(.top, 9)
                        HStack(spacing: 15) {
                            Button(suggested.isEmpty ? "查看清理详情" : "复核建议项") {
                                if suggested.isEmpty { store.page = .cleanup }
                                else { store.review(suggested) }
                            }.buttonStyle(AccentButtonStyle()).disabled(store.busy)
                            Button("重新体检") { store.start(.smart) }.buttonStyle(.plain).foregroundStyle(Color.breeze).disabled(store.busy)
                            Button("智能提速") { store.diagnose() }.buttonStyle(.plain).foregroundStyle(Color.breeze)
                        }.padding(.top, 18)
                    } else {
                        Text(downloads ? "检查缓存、应用安全和系统负载，\n找出下载目录里的重复文件。" : "检查缓存、应用安全和系统负载，\n查找值得整理的项目。")
                            .font(.system(size: 15)).lineSpacing(5)
                            .foregroundStyle(Color.adaptive(0x456571, 0xBED2D9)).fixedSize(horizontal: false, vertical: true).padding(.top, 12)
                        HStack(spacing: 12) {
                            Button { store.start(.smart) } label: {
                                Label("开始扫描", systemImage: "sparkles").font(.system(size: 16, weight: .semibold))
                                    .frame(width: 104, height: 46)
                            }.buttonStyle(AccentButtonStyle()).disabled(store.busy)
                            Button { store.diagnose() } label: {
                                Label("智能提速", systemImage: "bolt.fill").font(.system(size: 15, weight: .semibold))
                                    .frame(width: 100, height: 46)
                            }.buttonStyle(SoftButtonStyle()).background(.regularMaterial, in: Capsule())
                                .help("用约 6 秒定位持续繁忙的应用和内存交换，检测不会关闭应用。")
                        }.padding(.top, 23)
                    }
                }.padding(.leading, 34).frame(width: size.size.width * 0.52, alignment: .leading)
            }
            .frame(width: size.size.width, height: height).clipShape(RoundedRectangle(cornerRadius: 24))
        }.frame(height: height)
    }

    private func meter(_ name: String, _ percent: Double, _ ready: Bool, _ icon: String, _ color: Color, _ info: String) -> some View {
        Button { store.page = .performance } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.subtle)
                    Text(ready ? Units.percent(percent) : "—").font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(icon == "cpu" ? "\(ProcessInfo.processInfo.activeProcessorCount) 核心" : ready ? info : "正在采样")
                        .lineLimit(1).font(.system(size: 11)).foregroundStyle(Color.subtle).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 0)
                ZStack {
                    Circle().stroke(color.opacity(0.12), lineWidth: 6)
                    Circle().trim(from: 0, to: min(1, max(0, percent / 100)))
                        .stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90)).animation(.easeInOut(duration: 0.5), value: percent)
                    Image(systemName: icon).font(.system(size: 19, weight: .medium)).foregroundStyle(color)
                }.frame(width: 54, height: 54).padding(.trailing, 3)
            }.panelStyle(padding: 17).contentShape(Rectangle())
        }.buttonStyle(.plain).help("查看性能优化与负载趋势")
    }

    private var scanResults: some View {
        VStack(spacing: 0) {
            result(.cleanup, "\(store.cleaning?.items.count ?? 0) 项 · 可复核 \(Units.bytes(store.cleaning?.items.actionable.total ?? 0))") {
                store.cleanFilter = nil
                store.page = .cleanup
            }
            result(.protection, inspector.summary) { store.inspector.tab = 0; store.page = .protection }
            result(.performance, monitor.advice) { store.page = .performance }
            result(.apps, inventory.summary) { store.page = .apps }
            result(.files, store.smartCopies.map { "下载目录 · \($0) 份重复副本" } ?? "本次未检查下载目录") { store.showCopies() }
        }.panelStyle(padding: 10)
    }
    private func result(_ p: Page, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                SymbolTile(symbol: p.symbol, color: p.color, side: 34)
                Text(p.rawValue).font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(detail).lineLimit(1).foregroundStyle(Color.subtle)
                Image(systemName: "chevron.right").foregroundStyle(Color.subtle)
            }.padding(.horizontal, 12).frame(height: 58).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private enum HeroArt {
    static let picture: NSImage? = {
        let url = Bundle.main.url(forResource: "Breeze", withExtension: "png")
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Artwork/Breeze.png")
        return NSImage(contentsOf: url)
    }()
}

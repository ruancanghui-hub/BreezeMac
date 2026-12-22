import SwiftUI
import BreezeCore

struct Dashboard: View {
    @ObservedObject var store: AppStore
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var inspector: ThreatInspector
    @ObservedObject var inventory: AppInventory
    @AppStorage("smartDownloads") private var downloads = true
    @Environment(\.accessibilityReduceMotion) private var still
    private var scanning: Bool { store.active == .smart }
    private var checked: Bool { store.checkDate != nil && !scanning }
    private var suggested: [Candidate] { store.cleaning?.items.filter(\.suggested) ?? [] }

    var body: some View {
        GeometryReader { frame in
            let margin = max(34, frame.size.width * 0.051)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero(height: min(checked ? 292 : 375, max(236, frame.size.height - (checked ? 384 : 398))))
                    if checked {
                        heading("体检结果") {
                            Button("返回概览") { store.checkDate = nil }
                        }
                        scanResults
                    } else {
                        heading("实时状态") {
                            Button { store.page = .performance } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(statusColor).frame(width: 7, height: 7)
                                    Text(monitor.advice).foregroundStyle(Color.subtle)
                                }
                            }.help("查看性能与负载记录")
                        }
                        status
                        heading("常用工具") {
                            Button { store.page = .tools } label: {
                                HStack(spacing: 4) {
                                    Text("全部工具")
                                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                                }
                            }
                        }.padding(.top, 25)
                        shortcuts
                    }
                }.padding(.horizontal, margin).padding(.bottom, 28)
                    .animation(still ? nil : .easeInOut(duration: 0.25), value: checked)
            }
        }
    }

    private var statusColor: Color {
        if !monitor.cpuReady || !monitor.memoryReady { return .subtle }
        return monitor.alertSymbol != nil || monitor.cpu > 80 || monitor.diskPercent > 95 ||
            (monitor.pressure == nil && monitor.memoryPercent > 90) ? .orange : .green
    }

    private func heading<T: View>(_ title: String, @ViewBuilder action: () -> T) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            action().buttonStyle(.plain).foregroundStyle(Color.breeze).font(.system(size: 13))
        }.padding(.bottom, 13).padding(.horizontal, 2)
    }

    private func hero(height: CGFloat) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                FeatherScene(scanning: scanning, checked: checked)
                    .frame(width: width * 0.54, height: height)
                    .position(x: width * 0.725, y: height * 0.445)
                VStack(alignment: .leading, spacing: 0) {
                    Text(scanning ? "正在体检" : checked ? "体检完成" : "智能体检")
                        .font(.system(size: height < 260 ? 35 : 40, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    if scanning {
                        let stages = downloads ? 4 : 3
                        Text(store.status).lineLimit(1).truncationMode(.middle)
                            .font(.system(size: 15)).foregroundStyle(Color.subtle).padding(.top, 12)
                        HStack(spacing: 6) {
                            ForEach(0..<stages, id: \.self) { stage in
                                Capsule().fill(stage <= store.step ? Color.breeze : Color.ink.opacity(0.10))
                                    .frame(height: 5)
                            }
                        }.frame(maxWidth: 302).padding(.vertical, 18)
                            .accessibilityLabel("第 \(min(stages, store.step + 1)) 步，共 \(stages) 步")
                        Button("取消扫描") { store.cancel() }.buttonStyle(SoftButtonStyle())
                    } else if checked {
                        Text(suggested.isEmpty ? "没有建议移除的旧缓存或日志。" : "建议复核 \(suggested.count) 项旧缓存与日志，共 \(Units.bytes(suggested.total))。")
                            .font(.system(size: 15)).foregroundStyle(Color.subtle).padding(.top, 10)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 16) {
                            Button(suggested.isEmpty ? "清理详情" : "复核建议项") {
                                if suggested.isEmpty { store.page = .cleanup }
                                else { store.review(suggested) }
                            }.buttonStyle(AccentButtonStyle()).disabled(store.busy)
                            Button("重新体检") { store.start(.smart) }.disabled(store.busy)
                            Button("智能提速") { store.diagnose() }
                        }.buttonStyle(.plain).foregroundStyle(Color.breeze).padding(.top, 20)
                    } else {
                        Text(downloads ? "检查系统缓存、应用安全与性能，\n找出下载文件夹中的重复文件。" : "检查系统缓存、应用安全与性能，\n找出值得整理的项目。")
                            .font(.system(size: 15)).lineSpacing(5)
                            .foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 12)
                        HStack(spacing: 13) {
                            Button { store.start(.smart) } label: {
                                Text("开始扫描").font(.system(size: 15, weight: .semibold)).frame(width: 102, height: 44)
                            }.buttonStyle(AccentButtonStyle()).disabled(store.busy)
                                .help("在本机体检，不自动移走文件 (⌘R)")
                            Button { store.diagnose() } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "bolt.fill").font(.system(size: 14)).foregroundStyle(Color.breeze)
                                    Text("智能提速").font(.system(size: 15, weight: .medium))
                                }.frame(width: 128, height: 44).contentShape(Capsule())
                            }.buttonStyle(.plain).controlSurface(Capsule())
                                .help("采样约 6 秒，查看卡顿原因 (⇧⌘B)")
                        }.padding(.top, 24)
                        if let last = store.latest {
                            Text("上次体检 " + last.formatted(.relative(presentation: .named)))
                                .font(.system(size: 12)).foregroundStyle(Color.subtle).padding(.top, 13)
                        }
                    }
                }.frame(width: width * 0.49, alignment: .leading)
                    .offset(y: -height * 0.045)
            }.frame(width: width, height: height)
        }.frame(height: height)
    }

    private var status: some View {
        HStack(spacing: 0) {
            meter("CPU 负载", value: monitor.cpu, ready: monitor.cpuReady, symbol: "cpu",
                  tint: .blue, detail: "\(ProcessInfo.processInfo.activeProcessorCount) 核心") { store.page = .performance }
            Divider().frame(height: 68)
            meter("内存占用", value: monitor.memoryPercent, ready: monitor.memoryReady, symbol: "memorychip",
                  tint: .indigo, detail: "\(memorySize(monitor.memoryUsed)) / \(memorySize(monitor.memoryTotal))") {
                store.performanceSection = .apps
                store.page = .performance
            }
            Divider().frame(height: 68)
            meter("磁盘占用", value: monitor.diskPercent, ready: monitor.diskTotal > 0, symbol: "internaldrive",
                  tint: .teal, detail: "\(Units.bytes(monitor.diskTotal - monitor.diskFree)) / \(Units.bytes(monitor.diskTotal))") {
                store.page = .map
            }
        }.panelStyle(padding: 0)
    }

    private func meter(_ title: String, value: Double, ready: Bool, symbol: String,
                       tint: Color, detail: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 15) {
                ZStack {
                    Circle().stroke(tint.opacity(0.135), lineWidth: 6)
                    Circle().trim(from: 0, to: min(1, max(0, ready ? value / 100 : 0)))
                        .stroke(AngularGradient(colors: [tint, tint.opacity(0.65), tint], center: .center),
                                style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(still ? nil : .easeInOut(duration: 0.55), value: value)
                    Image(systemName: symbol).foregroundStyle(tint).font(.system(size: 21, weight: .medium))
                }.frame(width: 60, height: 60).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(ready ? Units.percent(value) : "—")
                        .font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(ready ? detail : "正在采样").font(.system(size: 12)).foregroundStyle(Color.subtle)
                        .lineLimit(1).minimumScaleFactor(0.78)
                }
            }.padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 116).contentShape(Rectangle())
        }.buttonStyle(OverviewAction()).accessibilityElement(children: .combine)
    }

    private var shortcuts: some View {
        Grid(horizontalSpacing: 16, verticalSpacing: 0) {
            GridRow {
                shortcut(.developer, "hammer.fill", .blue)
                shortcut(.duplicate, "doc.on.doc.fill", .indigo)
            }
            GridRow {
                Divider().padding(.leading, 72).padding(.trailing, 14).gridCellUnsizedAxes(.horizontal)
                Divider().padding(.leading, 72).padding(.trailing, 14).gridCellUnsizedAxes(.horizontal)
            }
            GridRow {
                shortcut(.large, "externaldrive.fill", .teal)
                shortcut(.application, "square.grid.2x2.fill", .orange)
            }
        }.panelStyle(padding: 0)
    }

    private func shortcut(_ kind: Kind, _ symbol: String, _ color: Color) -> some View {
        Button { store.open(kind) } label: {
            HStack(spacing: 13) {
                SymbolTile(symbol: symbol, color: color, side: 38)
                VStack(alignment: .leading, spacing: 4) {
                    Text(kind == .application ? "应用管理" : kind.title).font(.system(size: 14, weight: .semibold))
                    Text(kind.info).font(.system(size: 12)).foregroundStyle(Color.subtle).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.subtle.opacity(0.65))
            }.padding(.horizontal, 21).frame(maxWidth: .infinity, minHeight: 72).contentShape(Rectangle())
        }.buttonStyle(OverviewAction()).disabled(store.busy)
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
        }.panelStyle(padding: 5)
    }

    private func result(_ p: Page, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                SymbolTile(symbol: p.symbol, color: p.color, side: 34)
                Text(p.rawValue).font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(detail).lineLimit(1).foregroundStyle(Color.subtle)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.subtle)
            }.padding(.horizontal, 14).frame(height: 57).contentShape(Rectangle())
        }.buttonStyle(OverviewAction())
    }
}

private struct OverviewAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.ink.opacity(configuration.isPressed ? 0.075 : hovering && enabled ? 0.04 : 0))
                    .padding(4)
            }
            .onHover { hovering = $0 }.opacity(enabled ? 1 : 0.55)
    }
}

/// The illustration is static at rest. Only an active scan drives the moving light.
private struct FeatherScene: View {
    var scanning: Bool
    var checked: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            ZStack {
                Ellipse().fill(.radialGradient(colors: [.blue.opacity(0.17), .blue.opacity(0.065), .clear],
                                                  center: .center, startRadius: 0, endRadius: w * 0.39))
                    .frame(width: w * 0.8, height: w * 0.8)
                    .scaleEffect(x: 1, y: 0.125)
                    .offset(x: -3, y: h * 0.398)
                if let feather = FeatherArtwork.picture {
                    Image(nsImage: feather).resizable().interpolation(.high).scaledToFit()
                        .frame(width: w, height: h * 0.99)
                        .rotationEffect(.degrees(checked ? -3 : 0))
                        .shadow(color: .blue.opacity(scheme == .dark ? 0.08 : 0.13), radius: 16, y: 14)
                        .overlay {
                            if scanning && !still {
                                TimelineView(.animation(minimumInterval: 1 / 24)) { timeline in
                                    let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.5) / 2.5
                                    Circle().fill(.white).frame(width: 11, height: 11)
                                        .shadow(color: .cyan, radius: 5)
                                        .opacity(sin(phase * .pi))
                                        .position(x: w * (0.13 + phase * 0.75), y: h * (0.79 - phase * 0.58))
                                }
                            }
                        }
                }
            }.frame(width: w, height: h)
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}

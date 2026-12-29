import SwiftUI
import Charts
import BreezeCore

struct SpacePage: View {
    @ObservedObject var store: AppStore
    private let palette: [Color] = [.breeze, .teal, .iris, .coral, .pink, .cyan, .subtle]
    private var canGoBack: Bool { store.mapTrail.count > 1 }

    private func choose() {
        if let dir = store.pickFolders(multiple: false).first { store.measure([dir]) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Picker("空间分析范围", selection: $store.showDiskLens) {
                Text("磁盘总览").tag(true)
                Text("文件夹分析").tag(false)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 264).disabled(store.active == .map)
            if store.showDiskLens {
                DiskLensView(store: store)
            } else {
                folderView
            }
        }.padding(.horizontal, 30).padding(.top, 8).padding(.bottom, 20)
    }

    @ViewBuilder private var folderView: some View {
            if !store.mapTrail.isEmpty { location }
            if store.active == .map {
                ScanProgress(store: store)
            } else if let data = store.storage {
                if let message = data.warnings.first {
                    Button {
                        store.feedback = Feedback(title: "统计提示", message: data.warnings.joined(separator: "\n"))
                    } label: {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.coral)
                            Text(message).font(.callout).lineLimit(1).foregroundStyle(Color.subtle)
                            Spacer()
                            Text("详情").foregroundStyle(Color.breeze)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if data.items.total > 0 {
                    chart(data.items)
                    HStack {
                        Text("本地占用").font(.system(size: 15, weight: .semibold))
                        Text("\(data.items.count) 项").foregroundStyle(Color.subtle)
                        Spacer()
                        Text("点按文件夹逐层查看，文件可在访达中定位").font(.callout).foregroundStyle(Color.subtle)
                    }.padding(.top, 3)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(data.items) { item in
                                if item.id != data.items.first?.id { Divider().padding(.leading, 51) }
                                fileRow(item)
                            }
                        }
                    }.clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous)).panelStyle(padding: 0)
                } else {
                    ContentUnavailableView("没有可统计的本地文件", systemImage: "chart.pie",
                                           description: Text("试试其他文件夹，或确认当前目录的访问权限。"))
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        DiskOverview(monitor: store.monitor)
                        HStack {
                            Text("分析文件夹").font(.system(size: 15, weight: .semibold))
                            Spacer()
                            Button("选择文件夹", action: choose).buttonStyle(AccentButtonStyle())
                        }.padding(.top, 24).padding(.bottom, 11)
                        VStack(spacing: 0) {
                            shortcut("构建清理", detail: "Flutter、Xcode 和 Dart 缓存", symbol: "hammer.fill",
                                     color: .mintLeaf, action: store.openBuildCache)
                            Divider().padding(.leading, 64)
                            shortcut("查看下载目录", detail: "安装包、压缩包和其他下载项目", symbol: "arrow.down.circle.fill",
                                     color: .breeze, url: AppStore.downloads)
                            Divider().padding(.leading, 64)
                            shortcut("查看个人目录", detail: "文稿、照片和其他个人文件", symbol: "house.fill",
                                     color: .iris, url: FileManager.default.homeDirectoryForCurrentUser)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous)).panelStyle(padding: 0)
                        Text("也可以选择外接磁盘，比较各子文件夹和文件的占比。")
                            .font(.callout).foregroundStyle(Color.subtle).padding(.top, 12)
                    }.padding(.bottom, 8)
                }.disabled(store.busy)
            }
            ScanNote(text: "按分配的磁盘块估算。跳过隐藏项、应用包内部、云端占位和无权访问的路径。")
    }

    private var location: some View {
        HStack(spacing: 12) {
            Button { store.measure(Array(store.mapTrail.dropLast())) } label: {
                Image(systemName: "chevron.backward").frame(width: 10)
            }
            .buttonStyle(SoftButtonStyle()).disabled(!canGoBack || store.busy)
            .help("返回上层文件夹").accessibilityLabel("返回上层文件夹")
            Text(store.mapTrail.last.map(Units.compact) ?? "选择文件夹或外接磁盘").lineLimit(1)
                .truncationMode(.middle).font(.system(size: 15, weight: .semibold))
                .help(store.mapTrail.last?.path ?? "")
            Spacer()
            Button("重新统计") { store.measure(store.mapTrail) }.buttonStyle(SoftButtonStyle()).disabled(store.busy)
            Button("选择文件夹", action: choose).buttonStyle(AccentButtonStyle()).disabled(store.busy)
        }
    }

    private func shortcut(_ title: String, detail: String, symbol: String, color: Color, url: URL) -> some View {
        shortcut(title, detail: detail, symbol: symbol, color: color, action: { store.measure([url]) })
            .help(Units.compact(url))
    }

    private func shortcut(_ title: String, detail: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                SymbolTile(symbol: symbol, color: color, side: 34)
                Text(title).font(.system(size: 14, weight: .medium))
                Spacer()
                Text(detail).font(.body).foregroundStyle(Color.subtle)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.subtle)
            }.frame(height: 62).padding(.horizontal, 16).contentShape(Rectangle())
        }.buttonStyle(ScanRowStyle())
    }

    private func fileRow(_ item: Candidate) -> some View {
        let folder = item.url.hasDirectoryPath
        return Button {
            if folder { store.measure(store.mapTrail + [item.url]) }
            else { Finder.show(item.url) }
        } label: {
            HStack(spacing: 13) {
                Image(systemName: folder ? "folder.fill" : "doc.fill")
                    .foregroundStyle(folder ? Color.ocean : Color.subtle)
                    .font(.system(size: 16)).frame(width: 22)
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(Units.bytes(item.bytes)).monospacedDigit().foregroundStyle(Color.subtle)
                Image(systemName: folder ? "chevron.right" : "magnifyingglass")
                    .font(.caption).foregroundStyle(Color.subtle).frame(width: 14)
            }.padding(.horizontal, 16).frame(height: 45).contentShape(Rectangle())
        }.buttonStyle(ScanRowStyle()).disabled(store.busy)
            .contextMenu {
                Button("在访达中显示") { Finder.show(item.url) }
                if folder {
                    Button("查找其中的大文件") {
                        store.roots = [item.url]
                        store.open(.large)
                        store.start(.file(.large))
                    }.disabled(store.busy)
                }
            }
    }

    private func chart(_ rows: [Candidate]) -> some View {
        let values = rows.prefix(6).map(\.bytes) + [rows.dropFirst(6).reduce(0) { $0 + $1.bytes }]
        let total = values.reduce(0,+)
        return HStack(spacing: 38) {
            Chart {
                ForEach(values.indices, id: \.self) { i in
                    if values[i] > 0 {
                        SectorMark(angle: .value("占用", values[i]), innerRadius: .ratio(0.78),
                                   angularInset: values[i] == total ? 0 : 1.3)
                            .cornerRadius(values[i] == total ? 0 : 4).foregroundStyle(palette[i])
                            .accessibilityLabel(i == 6 ? "其他" : rows[i].name)
                            .accessibilityValue(Units.bytes(values[i]))
                    }
                }
            }.overlay {
                VStack(spacing: 4) {
                    Text(Units.bytes(total)).font(.system(size: 20, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.8).frame(width: 120)
                    Text("已统计").font(.caption).foregroundStyle(Color.subtle)
                }
            }.frame(width: 178, height: 178)
            VStack(spacing: 9) {
                ForEach(values.indices, id: \.self) { i in
                    if values[i] > 0 {
                        HStack {
                            Circle().fill(palette[i]).frame(width: 9, height: 9)
                            Text(i == 6 ? "其他" : rows[i].name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(Units.bytes(values[i])).monospacedDigit()
                            Text(Units.percent(100 * Double(values[i]) / Double(total)))
                                .foregroundStyle(Color.subtle).frame(width: 46, alignment: .trailing)
                        }.font(.system(size: 13))
                    }
                }
            }
        }.padding(.horizontal, 18).panelStyle()
    }
}

private struct DiskOverview: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        let ready = monitor.diskTotal > 0
        HStack(spacing: 34) {
            ZStack {
                Circle().stroke(Color.breeze.opacity(0.12), lineWidth: 16)
                Circle().trim(from: 0, to: ready ? min(1, max(0, monitor.diskPercent / 100)) : 0)
                    .stroke(AngularGradient(colors: [.teal, .breeze, .iris], center: .center,
                                            startAngle: .zero, endAngle: .degrees(max(1, monitor.diskPercent * 3.6))),
                            style: StrokeStyle(lineWidth: 16, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 5) {
                    Text(ready ? Units.percent(monitor.diskPercent) : "—")
                        .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("已使用").font(.callout).foregroundStyle(Color.subtle)
                }
            }.frame(width: 152, height: 152).padding(8)
            VStack(alignment: .leading, spacing: 11) {
                Label("启动磁盘", systemImage: "internaldrive").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.subtle)
                Text(ready ? "\(Units.bytes(monitor.diskFree)) 可用" : "正在读取容量")
                    .font(.system(size: 26, weight: .semibold)).monospacedDigit()
                if ready {
                    Text("共 \(Units.bytes(monitor.diskTotal))，已使用 \(Units.bytes(monitor.diskTotal - monitor.diskFree))")
                        .foregroundStyle(Color.subtle).monospacedDigit()
                }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 20).padding(.vertical, 7).panelStyle()
    }
}


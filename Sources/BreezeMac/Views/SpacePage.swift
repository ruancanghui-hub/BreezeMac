import SwiftUI
import Charts
import BreezeCore

struct SpacePage: View {
    @ObservedObject var store: AppStore
    private let palette: [Color] = [.breeze, .ocean, .iris, .coral, .pink, .cyan, .subtle]
    private var canGoBack: Bool { store.mapTrail.count > 1 }

    func choose() {
        if let dir = store.pickFolders(multiple: false).first { store.measure([dir]) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                Button { store.measure(Array(store.mapTrail.dropLast())) } label: { Image(systemName: "chevron.backward").frame(width: 10) }
                    .buttonStyle(SoftButtonStyle()).disabled(!canGoBack || store.busy)
                Text(store.mapTrail.last.map(Units.compact) ?? "选择文件夹或外接磁盘").lineLimit(1)
                    .truncationMode(.middle).font(.system(size: 15, weight: .semibold))
                Spacer()
                if !store.mapTrail.isEmpty {
                    Button("重新统计") { store.measure(store.mapTrail) }.buttonStyle(SoftButtonStyle()).disabled(store.busy)
                }
                Button("选择文件夹", action: choose).buttonStyle(AccentButtonStyle()).disabled(store.busy)
            }
            if store.active == .map { ScanProgress(store: store) }
            else if let data = store.storage {
                if let message = data.warnings.first { Text(message).font(.callout).foregroundStyle(Color.coral) }
                if data.items.total > 0 {
                    chart(data.items)
                    HStack {
                        Text("本地占用").font(.headline)
                        Spacer()
                        Text("点按文件夹逐层查看，文件可在访达中定位").font(.callout).foregroundStyle(Color.subtle)
                    }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(data.items) { item in
                                Button {
                                    if item.url.hasDirectoryPath { store.measure(store.mapTrail + [item.url]) }
                                    else { Finder.show(item.url) }
                                } label: {
                                    HStack(spacing: 13) {
                                        Image(systemName: item.url.hasDirectoryPath ? "folder.fill" : "doc.fill")
                                            .foregroundStyle(item.url.hasDirectoryPath ? Color.ocean : Color.subtle)
                                        Text(item.name).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(Units.bytes(item.bytes)).monospacedDigit()
                                        Image(systemName: item.url.hasDirectoryPath ? "chevron.right" : "magnifyingglass")
                                            .font(.caption).foregroundStyle(Color.subtle)
                                    }.padding(.horizontal, 16).frame(height: 42).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(store.busy)
                                    .contextMenu {
                                        Button("在访达中显示") { Finder.show(item.url) }
                                        if item.url.hasDirectoryPath {
                                            Button("查找其中的大文件") {
                                                store.roots = [item.url]
                                                store.open(.large)
                                                store.start(.file(.large))
                                            }
                                        }
                                    }
                                Divider().padding(.leading, 44)
                            }
                        }
                    }.panelStyle(padding: 0)
                } else {
                    ContentUnavailableView("没有可统计的本地文件", systemImage: "chart.pie")
                }
            } else {
                VStack(spacing: 17) {
                    SymbolTile(symbol: "chart.pie.fill", color: .breeze, side: 82)
                    Text("空间都用在哪儿了？").font(.title2.bold())
                    Text("选择一个目录查看各子文件夹和文件的占比。").foregroundStyle(Color.subtle)
                    HStack {
                        Button("查看下载目录") { store.measure([AppStore.downloads]) }.buttonStyle(SoftButtonStyle())
                        Button("查看个人目录") { store.measure([FileManager.default.homeDirectoryForCurrentUser]) }.buttonStyle(SoftButtonStyle())
                    }.disabled(store.busy)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).panelStyle()
            }
            Text("按分配的磁盘块估算。跳过隐藏项、应用包内部、云端占位和无权访问的路径。").font(.caption).foregroundStyle(Color.subtle)
        }.padding(.horizontal, 30).padding(.bottom, 22)
    }

    func chart(_ rows: [Candidate]) -> some View {
        let values = rows.prefix(6).map(\.bytes) + [rows.dropFirst(6).reduce(0) { $0 + $1.bytes }]
        let total = values.reduce(0,+)
        return HStack(spacing: 36) {
            Chart {
                ForEach(values.indices, id: \.self) { i in
                    if values[i] > 0 {
                        SectorMark(angle: .value("占用", values[i]), innerRadius: .ratio(0.73), angularInset: 1.5)
                            .cornerRadius(4).foregroundStyle(palette[i])
                    }
                }
            }.overlay {
                VStack(spacing: 4) {
                    Text(Units.bytes(total)).font(.system(size: 18, weight: .bold, design: .rounded))
                    Text("已统计").font(.caption).foregroundStyle(Color.subtle)
                }
            }.frame(width: 186, height: 186)
            VStack(spacing: 9) {
                ForEach(values.indices, id: \.self) { i in
                    if values[i] > 0 {
                        HStack {
                            Circle().fill(palette[i]).frame(width: 9, height: 9)
                            Text(i == 6 ? "其他" : rows[i].name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(Units.bytes(values[i])).monospacedDigit()
                            Text(Units.percent(100 * Double(values[i]) / Double(total))).foregroundStyle(Color.subtle).frame(width: 46, alignment: .trailing)
                        }.font(.system(size: 13))
                    }
                }
            }
        }.padding(.horizontal, 18).panelStyle()
    }
}

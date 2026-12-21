import SwiftUI
import BreezeCore

struct CleaningPage: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.active?.page == .cleanup {
                ScanProgress(store: store)
            } else if let report = store.cleaning {
                HStack(spacing: 12) {
                    Text("共 \(report.items.count) 项").font(.system(size: 16, weight: .semibold))
                    Text("可复核 \(Units.bytes(report.items.actionable.total))").foregroundStyle(Color.subtle)
                    Spacer()
                    Button("深度扫描") { store.start(.cleanup(true)) }.buttonStyle(SoftButtonStyle())
                        .help("额外检查邮件下载副本、废纸篓等受保护位置，可能需要权限")
                    Button("重新扫描", systemImage: "arrow.clockwise") { store.start(.cleanup(store.fullScan)) }.buttonStyle(AccentButtonStyle())
                }.disabled(store.busy)
                CandidateList(store: store, report: report, cleanup: true)
            } else {
                HStack(spacing: 18) {
                    SymbolTile(symbol: Page.cleanup.symbol, color: .breeze, side: 56)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("先看看哪些文件占了空间").font(.system(size: 19, weight: .semibold))
                        Text("扫描只读取文件信息。移入废纸篓前，你可以逐项核对。").font(.callout).foregroundStyle(Color.subtle)
                    }
                    Spacer()
                    Button("快速扫描") { store.cleanFilter = nil; store.start(.cleanup(false)) }.buttonStyle(AccentButtonStyle())
                }.panelStyle(padding: 22).disabled(store.busy)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("按类别查看").font(.system(size: 16, weight: .semibold)).padding(.top, 6)
                        KindGrid(options: Array(Kind.cleaning.prefix(5))) { store.open($0) }
                        HStack {
                            Text("受保护位置").font(.system(size: 16, weight: .semibold))
                            Text("可能需要额外授权").font(.callout).foregroundStyle(Color.subtle)
                            Spacer()
                            Button("深度扫描") { store.cleanFilter = nil; store.start(.cleanup(true)) }.buttonStyle(SoftButtonStyle())
                        }.padding(.top, 4)
                        KindGrid(options: [.attachment, .trash]) { store.open($0) }
                        Text("Xcode 归档不会纳入清理。移除构建缓存后，首次构建可能更久。")
                            .font(.callout).foregroundStyle(Color.subtle)
                    }.padding(.bottom, 8)
                }.disabled(store.busy)
            }
        }.padding(.horizontal, 30).padding(.bottom, 24)
    }
}

struct FilePage: View {
    @ObservedObject var store: AppStore
    @AppStorage("largeMB") var threshold = 100
    @AppStorage("oldDays") var days = 180

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.active?.page == .files {
                ScanProgress(store: store)
            } else {
                Picker("查找类型", selection: Binding(get: { store.fileType }, set: { store.open($0) })) {
                    ForEach(Kind.files) { item in Text(item.title).tag(item) }
                }.pickerStyle(.segmented).labelsHidden().disabled(store.busy)
                HStack(spacing: 12) {
                    Image(systemName: store.fileType.symbol).font(.title2).foregroundStyle(store.fileType.color)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(store.roots.isEmpty ? "选择一个已同步的云盘文件夹" : store.roots.map(Units.compact).joined(separator: "、"))
                            .lineLimit(1).truncationMode(.middle).fontWeight(.medium).help(store.roots.map(\.path).joined(separator: "\n"))
                        switch store.fileType {
                        case .large:
                            Picker("至少", selection: $threshold) {
                                ForEach([10, 50, 100, 500, 1000, 5000], id: \.self) { Text("\($0) MB") }
                            }.frame(width: 130).controlSize(.small).onChange(of: threshold) { store.documents = nil }
                        case .old:
                            Picker("未修改", selection: $days) {
                                ForEach([30, 90, 180, 365, 730], id: \.self) { Text("\($0) 天") }
                            }.frame(width: 142).controlSize(.small).onChange(of: days) { store.documents = nil }
                        default:
                            Text(store.fileType.info).font(.callout).foregroundStyle(Color.subtle)
                        }
                    }
                    Spacer()
                    Button("选择文件夹") {
                        let selection = store.pickFolders()
                        if !selection.isEmpty { store.roots = selection; store.documents = nil }
                    }.buttonStyle(SoftButtonStyle())
                    Button(store.documents == nil ? "开始扫描" : "重新扫描") { store.start(.file(store.fileType)) }
                        .buttonStyle(AccentButtonStyle()).disabled(store.roots.isEmpty)
                }.panelStyle(padding: 16).disabled(store.busy)
                if let result = store.documents {
                    CandidateList(store: store, report: result, cleanup: false)
                } else {
                    VStack(alignment: .leading, spacing: 15) {
                        Text("整理方式").font(.system(size: 17, weight: .semibold)).padding(.top, 6)
                        KindGrid(options: Kind.files, selected: store.fileType) { store.open($0) }.disabled(store.busy)
                        Label(hint, systemImage: "info.circle").foregroundStyle(Color.subtle).font(.callout).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                }
            }
        }.padding(.horizontal, 30).padding(.bottom, 24)
    }

    private var hint: String {
        switch store.fileType {
        case .duplicate: "可同时选择多个文件夹。按文件大小和内容分组，每组锁定一份，移动前再次逐字节确认。"
        case .similar: "相似照片可能有构图或细节差异，请逐张预览。每组会锁定一张，无法解析或大于 128 MiB 的图片会跳过。"
        case .cloud: "仅读取选中目录的元数据。请在访达中决定是否移除下载，避免误删同步文件。"
        default: "不扫描隐藏文件、应用包及云端占位文件。扫描结果需手动选择，未勾选的项目会保留。"
        }
    }
}

struct KindGrid: View {
    let options: [Kind]
    var selected: Kind?
    let action: (Kind) -> Void
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            ForEach(options) { item in
                Button { action(item) } label: {
                    HStack(spacing: 12) {
                        SymbolTile(symbol: item.symbol, color: item.color)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.title).font(.system(size: 14, weight: .semibold))
                            Text(item.info).font(.system(size: 12)).foregroundStyle(Color.subtle).lineLimit(1).minimumScaleFactor(0.82)
                        }
                        Spacer(minLength: 0)
                    }.frame(height: 53).panelStyle(padding: 14)
                        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(item == selected ? Color.breeze : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}

struct ScanProgress: View {
    @ObservedObject var store: AppStore
    var body: some View {
        VStack(spacing: 19) {
            ProgressView().controlSize(.large)
            Text(store.status).font(.title3.weight(.medium)).lineLimit(2)
            Text("扫描期间不会移动任何文件").foregroundStyle(Color.subtle)
            Button("取消扫描") { store.cancel() }.buttonStyle(SoftButtonStyle())
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

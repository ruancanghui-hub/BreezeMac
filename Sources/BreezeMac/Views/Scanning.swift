import SwiftUI
import BreezeCore

struct CleaningPage: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("清理方式", selection: $store.showTargeted) {
                Text("常规清理").tag(false)
                Text("创作与开发缓存").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 286).disabled(store.busy)
            if store.active?.page == .cleanup {
                ScanProgress(store: store)
            } else if store.showTargeted {
                TargetedCachePage(store: store)
            } else if let report = store.cleaning {
                ScanScopeBar(symbol: "checkmark.circle.fill", color: .breeze,
                             title: store.fullScan ? "深度扫描完成" : "快速扫描完成") {
                    Text("共 \(report.items.count) 项，\(Units.bytes(report.items.actionable.total)) 可复核")
                        .monospacedDigit()
                } actions: {
                    Button("深度扫描") { store.start(.cleanup(true)) }.buttonStyle(SoftButtonStyle())
                        .help("额外检查邮件下载副本和废纸篓等受保护位置，可能需要权限")
                    Button("重新扫描", systemImage: "arrow.clockwise") { store.start(.cleanup(store.fullScan)) }
                        .buttonStyle(AccentButtonStyle())
                }.disabled(store.busy)
                CandidateList(store: store, report: report, cleanup: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ScanScopeBar(symbol: "bubbles.and.sparkles.fill", color: .breeze, title: "查找可清理的文件") {
                            Text("扫描只读取文件信息。移入废纸篓前，你可以逐项核对。")
                        } actions: {
                            Button("一键省心清理") { store.start(.care) }.buttonStyle(SoftButtonStyle())
                                .help("仅将可重建旧缓存移入废纸篓，不逐项询问")
                            Button("快速扫描") { store.cleanFilter = nil; store.start(.cleanup(false)) }
                                .buttonStyle(AccentButtonStyle())
                        }
                        Text("按类别查看").font(.system(size: 15, weight: .semibold))
                            .padding(.top, 22).padding(.bottom, 10)
                        KindGrid(options: Array(Kind.cleaning.prefix(5))) { store.open($0) }
                        HStack(spacing: 10) {
                            Text("受保护位置").font(.system(size: 15, weight: .semibold))
                            Label("可能需要额外授权", systemImage: "lock").font(.callout).foregroundStyle(Color.subtle)
                            Spacer()
                            Button("深度扫描") { store.cleanFilter = nil; store.start(.cleanup(true)) }
                                .buttonStyle(SoftButtonStyle())
                        }.padding(.top, 18).padding(.bottom, 9)
                        KindGrid(options: [.attachment, .trash]) { store.open($0) }
                        ScanNote(text: "会保留 Xcode 归档。移除构建缓存后，首次构建可能更久。")
                            .padding(.top, 14)
                    }.padding(.bottom, 12)
                }.disabled(store.busy)
            }
        }
        .padding(.horizontal, 30).padding(.top, 8).padding(.bottom, 20)
    }
}

struct FilePage: View {
    @ObservedObject var store: AppStore
    @AppStorage("largeMB") var threshold = 100
    @AppStorage("oldDays") var days = 180

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if store.active?.page == .files {
                ScanProgress(store: store)
            } else if let report = store.documents {
                Picker("查找类型", selection: Binding(get: { store.fileType }, set: { store.open($0) })) {
                    ForEach(Kind.files) { item in Text(item.title).tag(item) }
                }.pickerStyle(.segmented).labelsHidden().disabled(store.busy)
                scope
                CandidateList(store: store, report: report, cleanup: false)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        scope
                        Text("整理方式").font(.system(size: 15, weight: .semibold))
                            .padding(.top, 22).padding(.bottom, 10)
                        KindGrid(options: Kind.files, selected: store.fileType) { store.open($0) }.disabled(store.busy)
                        ScanNote(text: hint).padding(.top, 14)
                    }.padding(.bottom, 12)
                }
            }
        }.padding(.horizontal, 30).padding(.top, 8).padding(.bottom, 20)
    }

    private var scope: some View {
        ScanScopeBar(symbol: store.fileType.symbol, color: store.fileType.color,
                     title: store.roots.isEmpty ? "选择一个已同步的云盘文件夹" : store.roots.map(Units.compact).joined(separator: "、")) {
            switch store.fileType {
            case .large:
                Picker("至少", selection: $threshold) {
                    ForEach([10, 50, 100, 500, 1000, 5000], id: \.self) { Text("\($0) MB") }
                }.frame(width: 132).controlSize(.small).onChange(of: threshold) { _, _ in store.documents = nil }
            case .old:
                Picker("未修改", selection: $days) {
                    ForEach([30, 90, 180, 365, 730], id: \.self) { Text("\($0) 天") }
                }.frame(width: 145).controlSize(.small).onChange(of: days) { _, _ in store.documents = nil }
            default:
                Text(store.fileType.title + " · " + store.fileType.info)
            }
        } actions: {
            Button("选择文件夹") {
                let selection = store.pickFolders()
                if !selection.isEmpty { store.roots = selection; store.documents = nil }
            }.buttonStyle(SoftButtonStyle())
            Button(store.documents == nil ? "开始扫描" : "重新扫描") { store.start(.file(store.fileType)) }
                .buttonStyle(AccentButtonStyle()).disabled(store.roots.isEmpty)
        }
        .disabled(store.busy)
        .help(store.roots.map(\.path).joined(separator: "\n"))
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

struct ScanScopeBar<Details: View, Actions: View>: View {
    let symbol: String
    let color: Color
    let title: String
    @ViewBuilder let details: () -> Details
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 14) {
            SymbolTile(symbol: symbol, color: color, side: 46)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                details().font(.system(size: 13)).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            HStack(spacing: 10) { actions() }.fixedSize()
        }.frame(minHeight: 54)
    }
}

struct ScanNote: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "info.circle")
            .font(.system(size: 12)).lineSpacing(3).foregroundStyle(Color.subtle)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct KindGrid: View {
    let options: [Kind]
    var selected: Kind?
    let action: (Kind) -> Void

    var body: some View {
        if !options.isEmpty {
            VStack(spacing: 0) {
                ForEach(options) { item in
                    let current = item == selected
                    if item != options.first { Divider().padding(.leading, 60) }
                    Button { action(item) } label: {
                        HStack(spacing: 13) {
                            SymbolTile(symbol: item.symbol, color: item.color, side: 30)
                            Text(item.title).font(.system(size: 14, weight: current ? .semibold : .medium))
                                .foregroundStyle(current ? Color.breeze : Color.ink)
                            Spacer()
                            Text(item.info).font(.system(size: 13)).foregroundStyle(Color.subtle)
                            if selected == nil {
                                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.subtle.opacity(0.72))
                            } else {
                                Image(systemName: current ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(current ? Color.breeze : Color.subtle.opacity(0.5))
                                    .font(.system(size: 17))
                            }
                        }.padding(.horizontal, 16).frame(height: selected == nil ? 50 : 57)
                            .background(current ? Color.breeze.opacity(0.065) : Color.clear)
                            .contentShape(Rectangle())
                    }.buttonStyle(ScanRowStyle())
                        .accessibilityAddTraits(current ? .isSelected : [])
                }
            }.clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous)).panelStyle(padding: 0)
        }
    }
}

struct ScanRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverRow(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct HoverRow: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            label.background(Color.primary.opacity(enabled ? pressed ? 0.075 : hover ? 0.038 : 0 : 0))
                .opacity(enabled ? 1 : 0.55)
                .onHover { hover = $0 }
        }
    }
}

struct ScanProgress: View {
    @ObservedObject var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Color.breeze.opacity(0.075))
                Image(systemName: store.active == .map ? "chart.pie.fill" : "folder.fill")
                    .font(.system(size: 41, weight: .medium)).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.breeze)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            }.frame(width: 88, height: 88).accessibilityHidden(true)
            Text(store.status).font(.system(size: 20, weight: .semibold)).lineLimit(2)
                .multilineTextAlignment(.center).truncationMode(.middle).padding(.top, 18)
            Text("扫描期间不会移动任何文件").font(.body).foregroundStyle(Color.subtle).padding(.top, 7)
            ProgressView().progressViewStyle(.linear).frame(width: 228).padding(.vertical, 22)
            Button("取消扫描") { store.cancel() }.buttonStyle(SoftButtonStyle())
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}


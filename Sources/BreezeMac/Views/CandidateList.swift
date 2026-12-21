import SwiftUI
import BreezeCore
import QuickLook
import ImageIO

struct CandidateList: View {
    @ObservedObject var store: AppStore
    let report: ScanReport
    let cleanup: Bool
    @State private var search = ""
    @State private var selected = Set<String>()
    @State private var preview: URL?
    @State private var order = 0
    @State private var inactiveOnly = false

    private var cloud: Bool { !cleanup && store.fileType == .cloud }
    private var grouped: Bool { !cleanup && [.duplicate, .similar].contains(store.fileType) }
    private var rows: [Candidate] {
        let filtered = report.items.filter {
            (!cleanup || store.cleanFilter == nil || $0.kind == store.cleanFilter)
                && (!inactiveOnly || $0.isInactiveBuildCache())
                && (search.isEmpty || $0.url.path.localizedCaseInsensitiveContains(search)
                    || $0.detail.localizedCaseInsensitiveContains(search))
        }
        if grouped { return filtered }
        switch order {
        case 1: return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case 2: return filtered.sorted { ($0.modified ?? .distantFuture) < ($1.modified ?? .distantFuture) }
        default: return filtered.sorted { $0.bytes > $1.bytes }
        }
    }

    var body: some View {
        let list = rows
        let checked = list.filter { selected.contains($0.id) && !$0.locked }
        let available = list.actionable
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if cleanup {
                    Picker("类别", selection: $store.cleanFilter) {
                        Text("所有类别").tag(Kind?.none)
                        ForEach(Kind.cleaning) { k in
                            let subset = report.items.filter { $0.kind == k }
                            Text("\(k.title) · \(Units.bytes(subset.total))").tag(Optional(k))
                        }
                    }.labelsHidden().frame(width: 190)
                } else {
                    Text("\(list.count) 项").font(.headline)
                    if grouped { Text("已保留 \(list.filter { $0.locked && $0.keeper == nil }.count) 份").foregroundStyle(Color.subtle) }
                }
                Spacer()
                if !grouped {
                    Picker("排序", selection: $order) {
                        Text("从大到小").tag(0)
                        Text("按名称").tag(1)
                        Text("最早修改").tag(2)
                    }.labelsHidden().frame(width: 115)
                }
                TextField("搜索名称或路径", text: $search).textFieldStyle(.roundedBorder).frame(width: 185)
            }.padding(.horizontal, 14).padding(.vertical, 12)
            if cleanup && store.cleanFilter == .developer {
                HStack {
                    Toggle("仅看 30 天未更新的 Xcode 构建缓存", isOn: $inactiveOnly)
                        .toggleStyle(.checkbox).onChange(of: inactiveOnly) { selected.removeAll() }
                    Spacer()
                    Text("筛选结果 · " + Units.bytes(list.total)).foregroundStyle(Color.subtle)
                }.padding(.horizontal, 16).padding(.bottom, 12)
            }
            if !report.warnings.isEmpty {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.coral)
                    Text(report.warnings.first ?? "").lineLimit(1).font(.caption).foregroundStyle(Color.subtle)
                    Spacer()
                    Button("详情") {
                        store.feedback = Feedback(title: "扫描提示", message: report.warnings.joined(separator: "\n"))
                    }.buttonStyle(.plain).foregroundStyle(Color.breeze)
                }.padding(.horizontal, 16).padding(.bottom, 10)
            }
            Divider()
            if list.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.circle").font(.system(size: 38)).foregroundStyle(Color.breeze)
                    Text(search.isEmpty ? "当前范围没有匹配项目" : "没有符合搜索条件的项目").font(.headline)
                    Text("已查看 \(report.visited) 项").foregroundStyle(Color.subtle)
                    if cleanup && !store.fullScan && (store.cleanFilter == .trash || store.cleanFilter == .attachment) {
                        Button("深度扫描受保护位置") { store.start(.cleanup(true)) }.buttonStyle(SoftButtonStyle())
                            .disabled(store.busy)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(list) { item in
                            if grouped && item.locked && item.keeper == nil {
                                HStack {
                                    Label("保留原件", systemImage: "lock").foregroundStyle(Color.breeze)
                                    Spacer()
                                    Text(item.detail).foregroundStyle(Color.subtle)
                                }.font(.caption).padding(.horizontal, 16).frame(height: 29).background(Color.canvas)
                            }
                            row(item)
                            Divider().padding(.leading, 45)
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 12) {
                if cloud || (cleanup && store.cleanFilter == .trash) {
                    Text(cloud ? "仅查看大小，在访达中管理同步文件。" : "清倒前请在访达中核对，清倒后无法恢复。").foregroundStyle(Color.subtle)
                    Spacer()
                    if !cloud { Button("打开废纸篓") { Finder.trash() }.buttonStyle(SoftButtonStyle()) }
                } else {
                    if cleanup && store.cleanFilter == .developer && inactiveOnly {
                        Button("选中这些旧构建缓存") { selected = Set(available.map(\.id)) }.disabled(available.isEmpty)
                    } else if cleanup && available.contains(where: \.suggested) {
                        Button("仅选建议项") { selected = Set(available.filter(\.suggested).map(\.id)) }
                            .disabled(!available.contains(where: \.suggested))
                    } else if !cleanup && store.fileType == .duplicate {
                        Button("选中副本") { selected = Set(available.map(\.id)) }
                            .disabled(available.isEmpty)
                    }
                    if !checked.isEmpty { Button("取消选择") { selected.removeAll() } }
                    Spacer()
                    Text("已选 \(checked.count) 项 · \(Units.bytes(checked.total))").foregroundStyle(Color.subtle).monospacedDigit()
                    Button("复核并清理") { store.review(checked) }.buttonStyle(AccentButtonStyle())
                        .disabled(checked.isEmpty || store.busy)
                }
            }.padding(.horizontal, 16).frame(height: 64)
        }
        .panelStyle(padding: 0)
        .quickLookPreview($preview)
        .onChange(of: search) { selected.removeAll() }
        .onChange(of: store.cleanFilter) { selected.removeAll(); inactiveOnly = false }
    }

    private func row(_ item: Candidate) -> some View {
        HStack(spacing: 12) {
            if item.locked {
                Image(systemName: "lock.fill").foregroundStyle(Color.subtle).frame(width: 16)
            } else {
                Toggle(item.name, isOn: Binding(get: { selected.contains(item.id) }, set: { choice in
                    if choice { selected.insert(item.id) } else { selected.remove(item.id) }
                })).labelsHidden().toggleStyle(.checkbox).frame(width: 16)
            }
            if item.kind == .similar { PhotoThumb(url: item.url) }
            else { SymbolTile(symbol: item.kind.symbol, color: item.kind.color, side: 32) }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    if item.suggested {
                        Text("建议").font(.caption2).foregroundStyle(Color.breeze)
                            .padding(.horizontal, 5).padding(.vertical, 2).background(Color.tide, in: Capsule())
                    }
                }
                Text(item.detail).lineLimit(1).font(.caption).foregroundStyle(Color.subtle)
                if !cleanup {
                    Text(Units.compact(item.url.deletingLastPathComponent())).font(.caption2)
                        .foregroundStyle(Color.subtle).lineLimit(1).truncationMode(.middle)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                Text(Units.bytes(item.bytes)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                if let date = item.modified { Text(date, style: .date).font(.caption2).foregroundStyle(Color.subtle) }
            }
            if !cloud && !cleanup {
                Button { preview = item.url } label: { Image(systemName: "eye") }.help("快速查看")
            }
            Button { Finder.show(item.url) } label: { Image(systemName: "magnifyingglass") }.help("在访达中显示")
            Menu {
                Button("复制路径") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.url.path, forType: .string)
                }
                if item.kind != .trash {
                    Button("加入排除项") { store.changeExclusions(store.excluded + [item.url]) }.disabled(store.busy)
                }
                if let original = item.keeper {
                    Button("显示保留的原件") { Finder.show(original) }
                }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.buttonStyle(.plain).padding(.horizontal, 15).frame(height: cleanup ? 57 : 71)
            .background(selected.contains(item.id) ? Color.breeze.opacity(0.06) : Color.clear)
            .help(Units.compact(item.url))
    }
}

private struct PhotoThumb: View {
    let url: URL
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else { Image(systemName: "photo").foregroundStyle(Color.subtle) }
        }.frame(width: 54, height: 50).clipShape(RoundedRectangle(cornerRadius: 7))
            .task(id: url) {
                let sourceURL = url
                let thumb = await Task.detached(priority: .utility) {
                    guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else { return nil as CGImage? }
                    return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 140
                    ] as CFDictionary)
                }.value
                if let thumb, !Task.isCancelled { image = NSImage(cgImage: thumb, size: .zero) }
            }
    }
}

enum Finder {
    static func show(_ url: URL) {
        if url.lastPathComponent == ".Trash" { trash() }
        else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
    static func trash() {
        if !NSWorkspace.shared.open(URL(string: "trash:")!) {
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
        }
    }
}

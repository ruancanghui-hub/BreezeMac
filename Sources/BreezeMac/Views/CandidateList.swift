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
        VStack(spacing: 0) {
            filters(list)
            Divider()
            if list.isEmpty { empty }
            else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(list) { item in
                            if grouped && item.locked && item.keeper == nil {
                                HStack {
                                    Label("保留原件", systemImage: "lock.fill").foregroundStyle(Color.breeze)
                                    Spacer()
                                    Text(item.detail).lineLimit(1).foregroundStyle(Color.subtle)
                                }
                                .font(.system(size: 12, weight: .medium)).padding(.horizontal, 17)
                                .frame(height: 32).background(Color.canvas.opacity(0.91))
                            }
                            row(item)
                            if item.id != list.last?.id {
                                Divider().padding(.leading, item.kind == .similar ? 111 : 88)
                            }
                        }
                    }
                }
            }
            Divider()
            footer(checked: checked, available: list.actionable)
        }
        .panelStyle(padding: 0)
        .quickLookPreview($preview)
        .onChange(of: search) { _, _ in selected.removeAll() }
        .onChange(of: store.cleanFilter) { _, _ in selected.removeAll(); inactiveOnly = false }
    }

    private func filters(_ list: [Candidate]) -> some View {
        VStack(spacing: 11) {
            HStack(spacing: 10) {
                if cleanup {
                    Picker("类别", selection: $store.cleanFilter) {
                        Text("所有类别").tag(Kind?.none)
                        ForEach(Kind.cleaning) { k in
                            let subset = report.items.filter { $0.kind == k }
                            Text("\(k.title) · \(Units.bytes(subset.total))").tag(Optional(k))
                        }
                    }.labelsHidden().frame(width: 188)
                } else {
                    Text("\(list.count) 项").font(.system(size: 14, weight: .semibold))
                    if grouped {
                        Text("已保留 \(list.filter { $0.locked && $0.keeper == nil }.count) 份")
                            .font(.callout).foregroundStyle(Color.subtle)
                    }
                }
                Spacer()
                if !grouped {
                    Picker("排序", selection: $order) {
                        Text("从大到小").tag(0)
                        Text("按名称").tag(1)
                        Text("最早修改").tag(2)
                    }.labelsHidden().frame(width: 115)
                }
                FileSearchField(placeholder: "搜索名称或路径", text: $search).frame(width: 202)
            }
            if cleanup && store.cleanFilter == .developer {
                HStack {
                    Toggle("仅看 30 天未更新的 Xcode 构建缓存", isOn: $inactiveOnly)
                        .toggleStyle(.checkbox).onChange(of: inactiveOnly) { _, _ in selected.removeAll() }
                    Spacer()
                    Text("筛选结果 · " + Units.bytes(list.total)).font(.callout).foregroundStyle(Color.subtle)
                }
            }
            if let warning = report.warnings.first {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.coral)
                    Text(warning).lineLimit(1).font(.callout).foregroundStyle(Color.subtle)
                    Spacer()
                    Button("详情") {
                        store.feedback = Feedback(title: "扫描提示", message: report.warnings.joined(separator: "\n"))
                    }.buttonStyle(.plain).foregroundStyle(Color.breeze)
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 13)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: search.isEmpty ? "tray" : "magnifyingglass")
                .font(.system(size: 34, weight: .regular)).foregroundStyle(Color.subtle.opacity(0.65))
            Text(search.isEmpty ? "当前范围没有匹配项目" : "没有符合搜索条件的项目")
                .font(.system(size: 16, weight: .semibold)).padding(.top, 3)
            Text("已查看 \(report.visited) 项").foregroundStyle(Color.subtle)
            if !search.isEmpty {
                Button("清除搜索") { search = "" }.buttonStyle(SoftButtonStyle())
            } else if cleanup && !store.fullScan && (store.cleanFilter == .trash || store.cleanFilter == .attachment) {
                Button("深度扫描受保护位置") { store.start(.cleanup(true)) }
                    .buttonStyle(SoftButtonStyle()).disabled(store.busy)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func footer(checked: [Candidate], available: [Candidate]) -> some View {
        HStack(spacing: 12) {
            if cloud || (cleanup && store.cleanFilter == .trash) {
                Text(cloud ? "仅查看大小，在访达中管理同步文件。" : "清倒前请在访达中核对，清倒后无法恢复。")
                    .foregroundStyle(Color.subtle)
                Spacer()
                if !cloud { Button("打开废纸篓") { Finder.trash() }.buttonStyle(SoftButtonStyle()) }
            } else {
                Group {
                    if cleanup && store.cleanFilter == .developer && inactiveOnly {
                        Button("选中这些旧构建缓存") { selected = Set(available.map(\.id)) }.disabled(available.isEmpty)
                    } else if cleanup && available.contains(where: \.suggested) {
                        Button("仅选建议项") { selected = Set(available.filter(\.suggested).map(\.id)) }
                    } else if !cleanup && store.fileType == .duplicate {
                        Button("选中副本") { selected = Set(available.map(\.id)) }.disabled(available.isEmpty)
                    }
                    if !checked.isEmpty { Button("取消选择") { selected.removeAll() } }
                }.buttonStyle(.link)
                Spacer()
                Text("已选 \(checked.count) 项 · \(Units.bytes(checked.total))")
                    .foregroundStyle(checked.isEmpty ? Color.subtle : Color.ink).monospacedDigit()
                Button("复核并清理") { store.review(checked) }.buttonStyle(AccentButtonStyle())
                    .disabled(checked.isEmpty || store.busy)
            }
        }.padding(.horizontal, 17).frame(height: 62)
    }

    private func row(_ item: Candidate) -> some View {
        HStack(spacing: 12) {
            if item.locked {
                Image(systemName: "lock.fill").foregroundStyle(Color.subtle).frame(width: 16)
                    .accessibilityLabel("受保护，无法选择")
            } else {
                Toggle(item.name, isOn: Binding(get: { selected.contains(item.id) }, set: { choice in
                    if choice { selected.insert(item.id) } else { selected.remove(item.id) }
                })).labelsHidden().toggleStyle(.checkbox).frame(width: 16)
            }
            if item.kind == .similar { PhotoThumb(url: item.url) }
            else { SymbolTile(symbol: item.kind.symbol, color: item.kind.color, side: 31) }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    if item.suggested {
                        Text("建议").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.breeze)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Color.tide, in: Capsule())
                    }
                }
                Text(item.detail).lineLimit(1).font(.system(size: 12)).foregroundStyle(Color.subtle)
                if !cleanup {
                    Text(Units.compact(item.url.deletingLastPathComponent())).font(.caption)
                        .foregroundStyle(Color.subtle).lineLimit(1).truncationMode(.middle)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                Text(Units.bytes(item.bytes)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                if let date = item.modified { Text(date, style: .date).font(.caption).foregroundStyle(Color.subtle) }
            }.fixedSize()
            HStack(spacing: 4) {
                if !cloud && !cleanup {
                    Button { preview = item.url } label: {
                        Image(systemName: "eye").frame(width: 26, height: 26).contentShape(Rectangle())
                    }.help("快速查看").accessibilityLabel("快速查看")
                }
                Button { Finder.show(item.url) } label: {
                    Image(systemName: "magnifyingglass").frame(width: 26, height: 26).contentShape(Rectangle())
                }.help("在访达中显示").accessibilityLabel("在访达中显示")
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
                } label: { Image(systemName: "ellipsis.circle").frame(width: 26, height: 26) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("更多操作")
            }.buttonStyle(.plain).foregroundStyle(Color.subtle)
        }.padding(.horizontal, 17).frame(height: cleanup ? 60 : 75)
            .background(selected.contains(item.id) ? Color.breeze.opacity(0.07) : Color.clear)
            .help(Units.compact(item.url))
    }
}

struct FileSearchField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
            TextField(placeholder, text: $text).textFieldStyle(.plain).focused($focused)
            if !text.isEmpty {
                Button { text = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.subtle)
                }.buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10).frame(height: 29)
        .background(Color.ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(focused ? Color.breeze : Color.hair.opacity(0.44), lineWidth: focused ? 1.5 : 0.7)
            .allowsHitTesting(false))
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

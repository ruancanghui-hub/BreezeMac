import SwiftUI
import BreezeCore

@MainActor final class DiskLensController: ObservableObject {
    @Published var report: DiskLens.Report?
    @Published var kind: DiskLens.Kind?
    @Published var trail: [DiskLens.Item] = []
    @Published var showFiles = false
    @Published private(set) var reading = false
    @Published private(set) var status = ""
    private var job: Task<Void, Never>?
    private var generation = UUID()
    private var exclusions: Set<String>?

    func validate(excluding paths: [URL]) {
        if let exclusions, exclusions != Set(paths.map(\.path)) { reset() }
    }

    func reset() {
        generation = UUID()
        job?.cancel()
        job = nil
        reading = false
        status = ""
        report = nil
        exclusions = nil
        kind = nil
        trail = []
        showFiles = false
    }

    func start(excluding paths: [URL]) {
        reset()
        exclusions = Set(paths.map(\.path))
        reading = true
        status = "正在读取本地文件信息"
        let request = generation
        job = Task(priority: .utility) { [weak self] in
            do {
                let summary = try await DiskLens.scan(excluding: paths) { [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self, request == generation, reading else { return }
                        status = message
                    }
                }
                guard let self, request == generation else { return }
                report = summary
                reading = false
            } catch {
                guard let self, request == generation else { return }
                status = "扫描没有完成，请检查本机读取权限后重试。"
                reading = false
            }
        }
    }
}

private extension DiskLens.Kind {
    var color: Color {
        switch self {
        case .development: return .breeze
        case .creative: return .iris
        case .virtual: return .ocean
        case .support: return .mintLeaf
        case .applications: return .adaptive(0x5247B4, 0xB0A5FF)
        case .downloads: return .adaptive(0x9E4069, 0xF79BC3)
        case .documents: return .adaptive(0x886416, 0xF3CB7A)
        case .caches: return .coral
        case .other: return .subtle
        }
    }
    var symbol: String {
        switch self {
        case .development: return "hammer.fill"
        case .creative: return "photo.stack.fill"
        case .virtual: return "shippingbox.fill"
        case .support: return "archivebox.fill"
        case .applications: return "square.grid.2x2.fill"
        case .downloads: return "arrow.down.circle.fill"
        case .documents: return "doc.fill"
        case .caches: return "clock.arrow.circlepath"
        case .other: return "folder.fill"
        }
    }
}

private struct LensRow: Identifiable {
    let kind: DiskLens.Kind
    let item: DiskLens.Item?
    let bytes: Int64
    var title: String { item?.url.lastPathComponent ?? kind.rawValue }
    var path: String { item.map { Units.compact($0.url) } ?? kind.rawValue }
    var id: String { item?.id ?? kind.rawValue }
    var expands: Bool { item?.children.isEmpty == false || item == nil }
}

@MainActor struct DiskLensView: View {
    @ObservedObject private var store: AppStore
    @ObservedObject private var lens: DiskLensController

    init(store: AppStore) {
        self.store = store
        self.lens = store.diskLens
    }

    var body: some View {
        VStack(spacing: 14) {
            if lens.reading {
                Spacer()
                ProgressView()
                Text(lens.status).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.subtle)
                Button("取消扫描", action: lens.reset).buttonStyle(SoftButtonStyle())
                Spacer()
            } else if let report = lens.report {
                reportView(report)
            } else {
                welcome
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: store.diskExclusions, initial: true) { _, paths in lens.validate(excluding: paths) }
    }

    private var scan: some View {
        Button(lens.report == nil ? "分析本机占用" : "重新分析", systemImage: "chart.bar.xaxis") {
            lens.start(excluding: store.diskExclusions)
        }.buttonStyle(AccentButtonStyle()).fixedSize().disabled(store.busy)
    }

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    SymbolTile(symbol: "rectangle.split.2x2.fill", color: .ocean, side: 50)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("找出占空间最多的文件").font(.title2.bold())
                        Text("按来源查看占用，逐层定位到具体文件。").foregroundStyle(Color.subtle)
                    }
                    Spacer()
                    scan
                }.panelStyle()
                if !lens.status.isEmpty { Text(lens.status).foregroundStyle(Color.coral) }
                Text("分析范围").font(.headline)
                VStack(alignment: .leading, spacing: 14) {
                    hint(.development, "Flutter 工作区、隐藏工具目录、Xcode 和 Android SDK")
                    Divider()
                    hint(.virtual, "Docker、OrbStack 与虚拟磁盘，按实际分配的空间计量")
                    Divider()
                    hint(.creative, "创作软件、视频、照片图库与本地素材")
                    Divider()
                    hint(.support, "应用支持文件、缓存、日志、个人文稿与下载")
                }.panelStyle()
                ScanNote(text: "只读扫描个人目录、应用程序及常见共享位置。包含隐藏项和应用包，不读取文件内容。跳过链接、排除项、云端占位与其他卷。")
            }
        }
    }

    private func hint(_ kind: DiskLens.Kind, _ text: String) -> some View {
        HStack(spacing: 14) {
            SymbolTile(symbol: kind.symbol, color: kind.color, side: 32)
            Text(kind.rawValue).fontWeight(.medium).frame(width: 116, alignment: .leading)
            Text(text).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func rows(_ report: DiskLens.Report, group: DiskLens.Group?) -> [LensRow] {
        if let parent = lens.trail.last, let kind = lens.kind {
            return parent.children.map { LensRow(kind: kind, item: $0, bytes: $0.bytes) }
        }
        if lens.showFiles {
            let groups = group.map { [$0] } ?? report.groups
            let files: [LensRow] = groups.flatMap { section in
                section.largest.map { LensRow(kind: section.kind, item: $0, bytes: $0.bytes) }
            }
            return Array(files.sorted { $0.bytes > $1.bytes }.prefix(24))
        }
        if let group {
            return group.items.map { LensRow(kind: group.kind, item: $0, bytes: $0.bytes) }
        }
        return report.groups.map { LensRow(kind: $0.kind, item: nil, bytes: $0.bytes) }
    }

    private func open(_ row: LensRow) {
        if let item = row.item {
            if item.children.isEmpty { Finder.show(item.url) }
            else { lens.trail.append(item) }
        } else {
            lens.kind = row.kind
        }
    }

    private func reportView(_ report: DiskLens.Report) -> some View {
        let group = report.groups.first { $0.kind == lens.kind }
        let results = rows(report, group: group)
        let title = lens.trail.last.map { Units.compact($0.url) } ?? lens.kind?.rawValue ?? "本机已统计"
        let total = lens.trail.last?.bytes ?? group?.bytes ?? report.bytes
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if lens.kind != nil {
                    Button {
                        if lens.trail.isEmpty { lens.kind = nil; lens.showFiles = false }
                        else { lens.trail.removeLast() }
                    } label: { Image(systemName: "chevron.backward") }
                    .buttonStyle(SoftButtonStyle()).accessibilityLabel("返回上层")
                }
                Text(title).lineLimit(1).truncationMode(.middle).font(.headline).help(title)
                Text(Units.bytes(total)).font(.title2.bold()).monospacedDigit().fixedSize()
                Spacer(minLength: 0)
                if lens.trail.isEmpty {
                    Picker("明细", selection: $lens.showFiles) {
                        Text(lens.kind == nil ? "按来源" : "按位置").tag(false)
                        Text("大文件").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                scan
            }
            HStack(spacing: 10) {
                Text(report.date, style: .time).monospacedDigit()
                Text("共 \(report.files) 个文件").lineLimit(1)
                if !report.warnings.isEmpty {
                    Button("扫描提示", systemImage: "info.circle") {
                        store.feedback = Feedback(title: "扫描提示", message: report.warnings.joined(separator: "\n"))
                    }.buttonStyle(.link).fixedSize()
                }
                Spacer()
                Button("构建清理", action: store.openBuildCache).buttonStyle(.link).disabled(store.busy)
                Button("定向清理", action: store.openTargetedCaches).buttonStyle(.link).disabled(store.busy)
            }.foregroundStyle(Color.subtle).font(.callout)
            if results.isEmpty {
                ContentUnavailableView(lens.showFiles ? "未找到占用至少 1 MB 的文件" : "未找到可统计的本地文件",
                                       systemImage: "internaldrive")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !lens.showFiles && results.count > 1 {
                            LensMap(rows: results, total: total, action: open).frame(height: 184)
                        }
                        HStack {
                            Text(lens.showFiles ? "大文件 · 至少 1 MB" : lens.kind == nil ? "来源占比" : "占用位置")
                                .font(.headline)
                            Spacer()
                            Text(lens.kind == nil && !lens.showFiles ? "点按色块或列表查看占用位置" : "最多显示前 24 项 · 放大镜可在访达中定位")
                                .font(.callout).foregroundStyle(Color.subtle)
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(results) { row in
                                if row.id != results.first?.id { Divider().padding(.leading, 47) }
                                line(row, total: total)
                            }
                        }.panelStyle(padding: 0)
                    }
                }.id(title + String(lens.showFiles))
            }
            ScanNote(text: "按本地分配空间估算，分类依据路径，与 macOS「系统数据」口径不同。共享磁盘块可能重复计入。")
        }
    }

    private func line(_ row: LensRow, total: Int64) -> some View {
        HStack(spacing: 12) {
            Button { open(row) } label: {
                HStack(spacing: 12) {
                    Image(systemName: row.item == nil ? row.kind.symbol : row.item?.url.hasDirectoryPath == true ? "folder.fill" : "doc.fill")
                        .foregroundStyle(row.kind.color).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        if row.item != nil {
                            Text(row.path).font(.caption).foregroundStyle(Color.subtle).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(Units.bytes(row.bytes)).monospacedDigit().fixedSize()
                    Text(Units.percent(100 * Double(row.bytes) / Double(max(total, 1))))
                        .monospacedDigit().foregroundStyle(Color.subtle).frame(width: 45, alignment: .trailing)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(row.path)
            if let url = row.item?.url {
                if row.kind == .applications, url.pathExtension.lowercased() == "app",
                   !url.deletingLastPathComponent().pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }) {
                    Button("关联文件") { store.openUninstaller(for: url) }
                        .buttonStyle(.link).fixedSize().disabled(store.busy).help("在深度卸载中查看关联文件")
                }
                Button { Finder.show(url) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.plain).accessibilityLabel("在访达中显示 " + row.title)
            }
            if row.expands {
                Button { open(row) } label: { Image(systemName: "chevron.right").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(Color.subtle).accessibilityLabel("展开 " + row.title)
            } else { Spacer().frame(width: 7) }
        }.padding(.horizontal, 14).frame(height: row.item == nil ? 43 : 50)
    }
}

/// Binary treemap. Include the undisplayed tail so small locations do not
/// artificially inflate the area of the largest folders.
private struct LensMap: View {
    let rows: [LensRow]
    let total: Int64
    let action: (LensRow) -> Void

    private func partition(_ values: ArraySlice<Double>, in area: CGRect) -> [CGRect] {
        guard values.count > 1 else { return [area] }
        let sum = values.reduce(0, +)
        var leading = values.first!
        var index = values.startIndex + 1
        while index < values.endIndex - 1 && abs(leading + values[index] - sum / 2) < abs(leading - sum / 2) {
            leading += values[index]
            index += 1
        }
        let horizontal = area.width >= area.height
        let length = (horizontal ? area.width : area.height) * (leading / max(1, sum))
        let (first, last) = area.divided(atDistance: length, from: horizontal ? .minXEdge : .minYEdge)
        return partition(values[..<index], in: first) + partition(values[index...], in: last)
    }

    var body: some View {
        GeometryReader { frame in
            let shown = Array(rows.prefix(9))
            let rest = total - shown.reduce(0) { $0 + $1.bytes }
            let weights = shown.map { Double($0.bytes) } + (rest > 0 ? [Double(rest)] : [])
            let cells = partition(weights[...], in: CGRect(origin: .zero, size: frame.size))
            ForEach(cells.indices, id: \.self) { i in
                let box = cells[i]
                if box.width > 4 && box.height > 4 {
                    if i < shown.count {
                        Button { action(shown[i]) } label: {
                            tile(shown[i].title, bytes: shown[i].bytes, color: shown[i].kind.color,
                                 alpha: 0.22 - Double(i % 4) * 0.035, box: box)
                        }.buttonStyle(.plain).position(x: box.midX, y: box.midY)
                        .help(shown[i].path + " · " + Units.bytes(shown[i].bytes))
                        .accessibilityLabel(shown[i].title).accessibilityValue(Units.bytes(shown[i].bytes))
                    } else {
                        tile("其余位置", bytes: rest, color: .subtle, alpha: 0.16, box: box)
                            .position(x: box.midX, y: box.midY)
                    }
                }
            }
        }
    }

    private func tile(_ title: String, bytes: Int64, color: Color, alpha: Double, box: CGRect) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if box.width >= 58 && box.height >= 30 {
                Text(title).font(.system(size: box.width > 140 ? 14 : 12, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                if box.height >= 54 {
                    Text(Units.bytes(bytes)).font(.system(size: box.width > 140 ? 18 : 12, weight: .bold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(color)
                }
            }
        }
        .padding(.horizontal, box.width > 120 ? 14 : 6)
        .frame(width: box.width - 4, height: box.height - 4, alignment: .leading)
        .background(color.opacity(alpha), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }
}

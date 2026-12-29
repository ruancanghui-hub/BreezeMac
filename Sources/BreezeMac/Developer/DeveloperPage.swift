import SwiftUI
import BreezeCore

struct DeveloperPage: View {
    @ObservedObject var store: AppStore
    @ObservedObject var model: DeveloperController
    @State private var query = ""
    @State private var onlyEligible = false
    @State private var focus: String?

    var body: some View {
        VStack(spacing: 15) {
            HStack {
                Picker("开发者工具", selection: $model.section) {
                    ForEach(DeveloperSection.allCases, id: \.self) { Text($0.rawValue) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("系统缓存", systemImage: "externaldrive") { store.open(.developer) }
                    .buttonStyle(SoftButtonStyle()).disabled(store.busy)
            }
            .disabled(store.active == .developer || store.active == .buildCache || store.moving)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch model.section {
                    case .buildCache:
                        BuildCachePanel(store: store)
                    case .workspace, .usage:
                        if store.active == .developer {
                            ScanProgress(store: store).frame(minHeight: 380)
                        } else {
                            if let receipt = model.receipt, model.section == .workspace {
                                DeveloperReceiptView(store: store, model: model, receipt: receipt)
                            }
                            if model.root == nil { welcome }
                            else {
                                folderHeader
                                if let report = model.report {
                                    if !report.warnings.isEmpty { warnings(report.warnings) }
                                    if model.section == .workspace {
                                        if let note = report.activityWarning {
                                            Label(note + " 当前仅供查看，请稍后重新扫描。", systemImage: "lock.fill")
                                                .font(.callout).foregroundStyle(Color.coral).fixedSize(horizontal: false, vertical: true)
                                        }
                                        policy
                                        projectList(report)
                                    } else {
                                        DeveloperUsage(model: model, report: report)
                                    }
                                } else if model.receipt == nil {
                                    ScanNote(text: "扫描仅在你点击后运行。重新打开时保留目录位置，不沿用上次的勾选。")
                                }
                            }
                            if model.section == .usage { DeveloperSharedTools(store: store) }
                            DeveloperPreferencesView(store: store, model: model)
                        }
                    case .xcode: DeveloperDiagnosticsView(store: store, section: .xcode)
                    case .performance: DeveloperDiagnosticsView(store: store, section: .performance)
                    }
                }
                .padding(.horizontal, 2).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.id(model.section)
            if model.section == .buildCache, let plan = store.buildPlan, !plan.items.isEmpty, !store.releasingBuild {
                BuildCacheFooter(store: store, plan: plan)
            } else if model.report != nil && model.section == .workspace && store.active != .developer {
                footer
            }
        }
        .padding(.horizontal, 28).padding(.bottom, 17)
        .onChange(of: model.scanned) { _, _ in query = ""; onlyEligible = false; focus = nil }
    }

    private func chooseRoot() {
        guard !store.busy, let url = store.pickFolders(multiple: false).first else { return }
        store.setWorkspace(url)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .center, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Label("开发者深度清理", systemImage: "hammer.fill")
                        .font(.headline).foregroundStyle(Color.mintLeaf)
                    Text("让常用项目保持就绪").font(.system(size: 26, weight: .bold))
                    Text("选择一个项目或总目录，找出闲置的 Flutter 调试缓存。扫描只看文件信息，不运行构建或清理命令。")
                        .font(.system(size: 14)).foregroundStyle(Color.subtle).lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("选择工作区并扫描", systemImage: "folder.badge.plus", action: chooseRoot)
                        .buttonStyle(AccentButtonStyle()).disabled(store.busy).padding(.top, 6)
                }
                Spacer(minLength: 0)
                ZStack {
                    ForEach(0..<3) { i in
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(LinearGradient(colors: [.mintLeaf.opacity(0.76), .ocean], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 124, height: 91)
                            .opacity(i == 2 ? 1 : 0.22 + Double(i) * 0.2)
                            .rotationEffect(.degrees(Double(i-2) * 9)).offset(x: CGFloat(i-2)*10, y: CGFloat(i-2)*9)
                    }
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 41, weight: .medium)).foregroundStyle(.white)
                }.frame(width: 180, height: 145).padding(.top, 15).accessibilityHidden(true)
            }.padding(26).frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [Color.panel, Color.mintLeaf.opacity(0.10)],
                                           startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.surfaceLine, lineWidth: 0.7))
            VStack(alignment: .leading, spacing: 15) {
                benefit("calendar", "按项目决定保留多久", "默认 30 天，可对已暂停的项目单独改为 14 天。始终保留最近两组匹配缓存。")
                Divider()
                benefit("lock.shield", "先保护，再复核", "源码、签名、发布归档和未知的构建格式不会进入调试缓存清单。")
                Divider()
                benefit("arrow.uturn.backward.circle", "先试最旧的三组", "确认后移入废纸篓。重新调试前保留清理记录，遇到同名文件不覆盖。")
            }.panelStyle()
        }
    }

    private func benefit(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 15) {
            Image(systemName: symbol).font(.system(size: 21)).frame(width: 34).foregroundStyle(Color.mintLeaf)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private var folderHeader: some View {
        HStack(spacing: 12) {
            SymbolTile(symbol: "folder.fill", color: .ocean, side: 39)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.root.map(Units.compact) ?? "").font(.headline).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text(model.scanned.map { "上次扫描  " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "仅扫描你选择的目录")
                    .font(.callout).foregroundStyle(Color.subtle)
            }
            Spacer(minLength: 6)
            Menu {
                Button("更换工作区…", action: chooseRoot)
                Button("导出匿名汇总…") {
                    do { try model.exportSummary() }
                    catch { store.feedback = Feedback(title: "未能保存报告", message: error.localizedDescription) }
                }.disabled(model.report == nil)
                Divider()
                Button("移除工作区") { store.setWorkspace(nil) }
            } label: { Label("工作区", systemImage: "ellipsis.circle") }.fixedSize()
            Button(model.report == nil ? "开始扫描" : "重新扫描", systemImage: "arrow.clockwise") { store.start(.developer) }
                .buttonStyle(AccentButtonStyle()).fixedSize()
        }.disabled(store.busy)
    }

    private func warnings(_ notes: [String]) -> some View {
        DisclosureGroup {
            ForEach(Array(notes.prefix(12).enumerated()), id: \.offset) { note in
                Text(note.element).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            }
            if notes.count > 12 { Text("另有 \(notes.count - 12) 条提示，请缩小范围后重试。") }
        } label: {
            Label("部分位置暂时无法完整检查 · \(notes.count) 条提示", systemImage: "exclamationmark.triangle")
                .foregroundStyle(Color.coral)
        }.panelStyle(padding: 12)
    }

    private var policy: some View {
        let now = model.estimate()
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(now.count == 0 ? "暂无可复核的调试缓存" : "\(Units.bytes(now.bytes)) 待复核")
                        .font(.system(size: 24, weight: .semibold)).monospacedDigit()
                    Text("\(now.projects) 个项目  ·  \(now.count) 组  ·  各保留最近两组")
                        .foregroundStyle(Color.subtle).font(.callout)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Picker("保留期", selection: Binding(get: { model.limit }, set: { model.change($0) })) {
                        Text("30 天").tag(30)
                        Text("14 天").tag(14)
                    }.pickerStyle(.segmented).fixedSize()
                    if !model.overrides.isEmpty {
                        Button("重置 \(model.overrides.count) 个项目的单独设置") { model.change(model.limit) }
                            .buttonStyle(.link).font(.caption)
                    }
                }
            }
            Divider()
            HStack(spacing: 14) {
                ForEach([30, 14, 7], id: \.self) { days in
                    if days != 30 { Divider().frame(height: 31) }
                    let trial = model.estimate(days)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(days == 7 ? "7 天 · 仅试算" : "\(days) 天 · \(trial.count) 组")
                            .font(.caption).foregroundStyle(Color.subtle)
                        Text(Units.bytes(trial.bytes)).font(.system(size: 15, weight: .semibold))
                            .monospacedDigit().foregroundStyle(days == 7 ? Color.subtle : Color.ink)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("空间明细", systemImage: "chart.bar") { model.section = .usage }
                    .buttonStyle(SoftButtonStyle()).fixedSize()
            }.help("三档均按统一保留期独立试算，不能相加。变更统一保留期会重置项目单独设置和勾选。")
        }.panelStyle().disabled(store.busy)
    }

    private func projectList(_ report: DeveloperReport) -> some View {
        let rows = report.projects.filter { project in
            (query.isEmpty || project.url.path.localizedCaseInsensitiveContains(query)) && (!onlyEligible || !model.groups(project).isEmpty)
        }.sorted { a,b in
            let x = model.groups(a).reduce(0) { $0 + $1.bytes }, y = model.groups(b).reduce(0) { $0 + $1.bytes }
            return x == y ? a.bytes > b.bytes : x > y
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text("项目  \(rows.count)").font(.headline)
                Spacer()
                Toggle("仅看待复核", isOn: $onlyEligible).toggleStyle(.checkbox)
                FileSearchField(placeholder: "筛选项目或路径", text: $query).frame(width: 204)
            }
            if rows.isEmpty {
                ScanNote(text: report.projects.isEmpty ? "未发现支持的构建目录。可换到具体的项目文件夹重试，或查看「空间变化」。" : "当前筛选没有结果，请调整筛选条件。")
                    .panelStyle()
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { project in
                        if project.id != rows.first?.id { Divider() }
                        DeveloperProjectRow(model: model, project: project, focus: $focus)
                    }
                }.panelStyle(padding: 0).disabled(store.busy)
            }
        }
    }

    private var footer: some View {
        let picked = model.moves
        return HStack(spacing: 12) {
            Text("已选 \(picked.count) 组  ·  \(Units.bytes(picked.reduce(0) { $0 + $1.group.bytes }))")
                .font(.headline).monospacedDigit()
            if !picked.isEmpty {
                Button("清除选择") { model.choose(picked.map(\.group), selected: false) }.buttonStyle(.link)
            }
            Spacer()
            Text(query.isEmpty ? "下次调试可能需重建" : "包含筛选外的勾选").font(.callout).foregroundStyle(Color.subtle)
            Button("复核所选缓存") { model.review(in: store) }
                .buttonStyle(AccentButtonStyle()).disabled(picked.isEmpty || model.report?.activityWarning != nil)
        }.disabled(store.busy)
    }
}

import AppKit
import SwiftUI

@MainActor
struct MailCareView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sample: MailSample?
    @State private var issue: MailIssue?
    @State private var keyword = ""
    @State private var frequentOnly = false
    @State private var order: Ordering = .count
    @State private var job: Task<Void, Never>?
    @State private var pending: MailContact?

    private enum Ordering: String, CaseIterable {
        case count = "邮件数量", size = "总大小", latest = "最近来信"
    }

    private var visible: [MailContact] {
        let rows = (sample?.contacts ?? []).filter {
            (!frequentOnly || $0.count >= 3) &&
            (keyword.isEmpty || $0.id.localizedCaseInsensitiveContains(keyword) || $0.name.localizedCaseInsensitiveContains(keyword))
        }
        return rows.sorted { first, second in
            switch order {
            case .count where first.count != second.count: return first.count > second.count
            case .size where first.bytes != second.bytes: return first.bytes > second.bytes
            case .latest where first.latest != second.latest: return first.latest > second.latest
            default: return first.id < second.id
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 13) {
                SymbolTile(symbol: "envelope.stack.fill", color: .ocean, side: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text("邮件整理").font(.system(size: 21, weight: .bold))
                    Text(summary).font(.callout).foregroundStyle(Color.subtle)
                }
                Spacer()
                if job != nil { ProgressView().controlSize(.small) }
                if sample != nil {
                    Button("重新读取") { read() }.buttonStyle(SoftButtonStyle()).disabled(job != nil)
                }
                Button("关闭") { dismiss() }.buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
            }
            if let issue {
                HStack {
                    Label(issue.message, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(Color.coral).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if issue == .permission {
                        Button("系统设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                                NSWorkspace.shared.open(url)
                            }
                        }.buttonStyle(SoftButtonStyle())
                    }
                }
            }
            if let sample {
                list(sample)
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "tray.full.fill").font(.system(size: 46)).foregroundStyle(Color.ocean)
                    Text("找出经常来信的发件人").font(.system(size: 18, weight: .semibold))
                    Text("先打开 Apple「邮件」。仅在你点击并授权后，读取收件箱中最多 300 封近期邮件的发件人、日期、大小与本地编号。")
                        .lineSpacing(4).multilineTextAlignment(.center).foregroundStyle(Color.subtle)
                        .frame(maxWidth: 414).fixedSize(horizontal: false, vertical: true)
                    Button(job == nil ? "读取收件箱" : "正在读取…") { read() }
                        .buttonStyle(AccentButtonStyle()).disabled(job != nil)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).panelStyle()
            }
            Label("不读取正文，不自动删除或退订。汇总结果仅在本机显示，关闭时清除。", systemImage: "lock.fill")
                .font(.callout).foregroundStyle(Color.subtle)
        }
        .padding(24)
        .frame(width: 710, height: 540)
        .foregroundStyle(Color.ink)
        .background(Color.canvas)
        .onDisappear {
            job?.cancel()
            job = nil
            sample = nil
            pending = nil
            keyword = ""
        }
        .alert("在「邮件」里选中最近一封来信？", isPresented: Binding(get: { pending != nil },
              set: { if !$0 { pending = nil } }), presenting: pending) { contact in
            Button("取消", role: .cancel) {}
            Button("前往邮件") { reveal(contact) }
        } message: { contact in
            Text("将在「邮件」中选中 \(contact.id) 的来信，可能将其标为已读。请自行确认是否退订或删除。")
        }
    }

    private var summary: String {
        guard let sample else { return "统计近期来信，按发件人查看占用" }
        let total = sample.contacts.reduce(Int64(0)) { $0 + $1.bytes }
        return "\(sample.checked - sample.skipped) 封 · \(sample.contacts.count) 位发件人 · \(Units.bytes(total))"
            + (sample.skipped > 0 ? " · 已跳过 \(sample.skipped) 封" : "")
    }

    private func list(_ sample: MailSample) -> some View {
        let rows = visible
        return VStack(spacing: 12) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
                    TextField("搜索姓名或地址", text: $keyword).textFieldStyle(.plain)
                }.padding(9).background(Color.canvas, in: RoundedRectangle(cornerRadius: 9))
                Toggle("至少 3 封", isOn: $frequentOnly).toggleStyle(.checkbox).fixedSize()
                Picker("排序", selection: $order) {
                    ForEach(Ordering.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 112)
            }
            Divider()
            if rows.isEmpty {
                ContentUnavailableView(sample.checked == 0 ? "收件箱暂无邮件" : "未找到匹配的发件人",
                                       systemImage: "tray")
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(rows) { contact in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(contact.name).fontWeight(.medium).lineLimit(1)
                                    Text(contact.id).font(.caption).foregroundStyle(Color.subtle).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .help(contact.id)
                                Text("\(contact.count) 封").frame(width: 53, alignment: .trailing)
                                Text(Units.bytes(contact.bytes)).frame(width: 86, alignment: .trailing)
                                Text(contact.latest, format: .dateTime.month().day())
                                    .frame(width: 71).foregroundStyle(Color.subtle)
                                Button("定位") { pending = contact }.buttonStyle(SoftButtonStyle()).disabled(job != nil)
                            }.frame(minHeight: 44)
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).panelStyle()
    }

    private func read() {
        guard job == nil else { return }
        issue = nil
        sample = nil
        keyword = ""
        job = Task {
            defer { job = nil }
            let work = Task.detached(priority: .userInitiated) { try MailHeaders.read() }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
                if !Task.isCancelled { sample = result }
            } catch {
                if !Task.isCancelled { issue = error as? MailIssue ?? .failed }
            }
        }
    }

    private func reveal(_ contact: MailContact) {
        guard job == nil, let pid = sample?.pid else { return }
        issue = nil
        job = Task {
            defer { job = nil }
            let work = Task.detached(priority: .userInitiated) { try MailHeaders.reveal(contact, pid: pid) }
            do {
                try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
            } catch {
                if !Task.isCancelled { issue = error as? MailIssue ?? .failed }
            }
        }
    }
}

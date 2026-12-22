import AppKit
import BreezeCore
import SwiftUI

@MainActor
struct TrafficPanel: View {
    @ObservedObject var speed: SpeedController
    @ObservedObject var session: ReliefSession
    let blocked: Bool
    @Binding var running: Bool
    let recheck: (() -> Void)?
    @State private var rows = [Row]()
    @State private var pending: Row?
    @State private var message: String?
    @State private var warning: String?
    @State private var job: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var quitting = false

    private typealias Row = AppTrafficProbe.Row

    private var disabled: Bool { blocked || running || session.busy || speed.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "arrow.up.arrow.down", color: .breeze)
                VStack(alignment: .leading, spacing: 4) {
                    Text("占网应用").font(.system(size: 15, weight: .semibold))
                    Text(running ? (quitting ? "等待应用响应，随后重新采样。" : "正在读取本机收发流量…") :
                            "找出持续传输的应用。优先在应用内暂停同步或下载。")
                        .font(.system(size: 12)).foregroundStyle(Color.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if running {
                    ProgressView().controlSize(.small)
                    Button("停止") { stop() }.buttonStyle(SoftButtonStyle())
                } else {
                    Button(rows.isEmpty ? "检查占用" : "重新采样") { sample() }
                        .buttonStyle(SoftButtonStyle()).disabled(disabled).fixedSize()
                }
            }
            if let message { Text(message).font(.callout).foregroundStyle(Color.subtle) }
            if let warning { Text(warning).font(.callout).foregroundStyle(Color.coral) }
            if !rows.isEmpty {
                Divider()
                HStack {
                    Text("应用及可读子进程")
                    Spacer()
                    Text("接收").frame(width: 108, alignment: .trailing)
                    Text("发送").frame(width: 108, alignment: .trailing)
                    Text("操作").frame(width: 112, alignment: .trailing)
                }.font(.system(size: 12)).foregroundStyle(Color.subtle)
                ForEach(rows.prefix(8)) { row in
                    HStack {
                        if let icon = row.item.app.icon {
                            Image(nsImage: icon).resizable().frame(width: 24, height: 24)
                        }
                        Text(row.item.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(rate(row.rate.received)).frame(width: 108, alignment: .trailing)
                        Text(rate(row.rate.sent)).frame(width: 108, alignment: .trailing)
                        Group {
                            if let reason = AppTrafficProbe.reason(row, speed: speed) {
                                Text(reason).foregroundStyle(Color.subtle).font(.callout)
                            } else {
                                Button("退出并复测…") { pending = row }.buttonStyle(.link).disabled(disabled)
                            }
                        }.frame(width: 112, alignment: .trailing)
                    }.monospacedDigit()
                }
                Text("按收发总量列出前 8 项。只统计两次采样都能核实的应用，未含所有系统服务。")
                    .font(.system(size: 12)).foregroundStyle(Color.subtle)
            }
            if !session.reopenable.isEmpty || warning != nil || !rows.isEmpty {
                HStack {
                    if !session.reopenable.isEmpty {
                        Menu("重新打开应用") {
                            ForEach(session.reopenable) { entry in
                                Button(entry.name) { reopen(entry.id) }
                            }
                        }.fixedSize().disabled(disabled)
                    }
                    Spacer()
                    Button("打开活动监视器") {
                        if !NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")) {
                            warning = "请手动打开「应用程序 → 实用工具 → 活动监视器 → 网络」。"
                        }
                    }.buttonStyle(.link)
                }
            }
        }
        .panelStyle()
        .alert("退出「\(pending?.item.name ?? "")」并复测？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { row in
            Button("取消", role: .cancel) {}
            if recheck != nil {
                Button("退出并复测流量和网页") { sample(quitting: row, testWeb: true) }.disabled(disabled)
            }
            Button("退出并只复测流量") { sample(quitting: row) }.disabled(disabled)
        } message: { _ in
            Text("请先保存工作。退出可能中断传输、同步或通话。只发送正常退出请求，重开无法保证恢复进度。" + (recheck == nil ? "" : "选择网页复测会在确认应用退出后，向 Apple 和 Microsoft 各请求 3 次网页响应头。"))
        }
        .onDisappear { stop() }
    }

    private func rate(_ bytes: Double) -> String {
        if bytes > 0 && bytes < 1 { return "<1 B/s" }
        guard bytes.isFinite, bytes >= 0, bytes < Double(Int64.max) else { return "—" }
        return Units.bytes(Int64(bytes)) + "/s"
    }

    private func stop() {
        guard job != nil else { return }
        requestID = UUID()
        job?.cancel()
        job = nil
        message = quitting ? "已停止后续操作，已发出的退出请求仍可能生效。" : "已停止采样。"
        running = false
        quitting = false
    }

    private func reopen(_ id: String) {
        guard !disabled else { return }
        let token = UUID()
        requestID = token
        running = true
        job = Task {
            guard !Task.isCancelled else { return }
            await session.reopen(id)
            guard requestID == token else { return }
            message = session.messages.last
            running = false
            job = nil
        }
    }

    private func sample(quitting row: Row? = nil, testWeb: Bool = false) {
        guard !disabled else { return }
        let token = UUID()
        requestID = token
        running = true
        quitting = row != nil
        warning = nil
        message = nil
        rows = []
        job = Task {
            var didQuit = false
            defer {
                if requestID == token {
                    running = false
                    quitting = false
                    job = nil
                    if testWeb && didQuit && !Task.isCancelled { recheck?() }
                }
            }
            guard !Task.isCancelled else { return }
            if let row {
                guard !session.busy, !speed.busy, AppTrafficProbe.reason(row, speed: speed) == nil else {
                    warning = "应用状态已改变或采样过期，请重新检查。"
                    return
                }
                let closed = await session.run([row.item], protected: speed.protected)
                guard requestID == token else { return }
                message = session.messages.last
                didQuit = closed.contains(row.id)
                quitting = false
            }
            do {
                let results = try await AppTrafficProbe.read()
                guard requestID == token else { return }
                if results.isEmpty {
                    warning = "本次未观察到可识别的传输，可在活动监视器的「网络」中检查后台服务。"
                }
                rows = results
            } catch {
                guard requestID == token else { return }
                warning = "暂时无法读取应用流量。请在活动监视器的「网络」中查看收发情况。"
            }
        }
    }
}

import AppKit
import BreezeCore
import SwiftUI

struct EffectsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var preview: DockEffects.Preview?
    @State private var pending: DockEffects.Preview?
    @State private var message: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "macwindow", color: .iris, side: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text("界面动效").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("可以简化窗口动画，计算性能不会因此提升。").foregroundStyle(Color.subtle)
                }
            }
            Divider()
            if let preview {
                Text(preview.canRestore ? "恢复程序坞设置" : "精简程序坞动效").font(.headline)
                ForEach(preview.canRestore ? preview.restoreChanges : preview.changes, id: \.self) { change in
                    Label(change, systemImage: "arrow.right").foregroundStyle(Color.ink)
                }
                Text(preview.note).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
                if preview.canRestore || preview.canApply {
                    Button(preview.canRestore ? "恢复原设置…" : "精简动效…") { pending = preview }
                        .buttonStyle(AccentButtonStyle()).disabled(working)
                }
            } else {
                ProgressView("正在读取程序坞设置").controlSize(.small)
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text("减弱动态效果").font(.headline)
                Text(reducedMotion ? "已开启" : "已关闭").foregroundStyle(Color.subtle)
                Spacer()
                Button("打开辅助功能", systemImage: "arrow.up.right.square") {
                    if !NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension")!) {
                        message = "请在系统设置中搜索「减弱动态效果」。"
                    }
                }.buttonStyle(.link)
            }
            Text("切换桌面时觉得动画太多，可在系统设置中搜索「减弱动态效果」。")
                .font(.callout).foregroundStyle(Color.subtle)
            HStack {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
            }
        }
        .padding(24).frame(width: 480)
        .task { preview = await Task.detached(priority: .userInitiated) { DockEffects.preview() }.value }
        .interactiveDismissDisabled(working)
        .alert(pending?.canRestore == true ? "恢复程序坞设置？" : "精简程序坞动效？",
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { selection in
            Button("取消", role: .cancel) {}
            Button(selection.canRestore ? "确认恢复" : "确认精简") { commit(selection) }
        } message: { selection in
            Text((selection.canRestore ? selection.restoreChanges : selection.changes).joined(separator: "、") +
                 "。\n\n" + selection.note + " 只影响当前用户，不会重启程序坞。部分变化可能在下次登录后生效。")
        }
    }

    private func commit(_ selection: DockEffects.Preview) {
        guard !working else { return }
        working = true
        Task {
            let (outcome, next) = await Task.detached(priority: .userInitiated) {
                let result = selection.canRestore ? DockEffects.restore(selection) : DockEffects.apply(selection)
                return (result, DockEffects.preview())
            }.value
            message = outcome.message + (outcome.changed > 0 ? " 部分变化可能在下次登录后生效。" : "")
            preview = next
            working = false
        }
    }
}

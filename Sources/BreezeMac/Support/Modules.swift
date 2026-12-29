import SwiftUI
import BreezeCore

enum Page: String, CaseIterable, Identifiable {
    case home = "智能体检", cleanup = "系统清理", protection = "安全防护", performance = "性能优化", apps = "应用管理", files = "文件整理"
    case map = "空间透视", tools = "工具箱", history = "清理记录", network = "网络调优", developer = "开发者清理"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .home: "sparkles"
        case .cleanup: "bubbles.and.sparkles"
        case .protection: "checkmark.shield"
        case .performance: "gauge.with.dots.needle.67percent"
        case .network: "wifi"
        case .developer: "hammer"
        case .apps: "square.grid.2x2"
        case .files: "folder"
        case .map: "chart.pie"
        case .tools: "wrench.and.screwdriver"
        case .history: "clock.arrow.circlepath"
        }
    }
    var color: Color {
        switch self {
        case .home, .performance: .breeze
        case .cleanup, .map, .files, .network: .ocean
        case .protection, .tools: .iris
        case .history: .subtle
        case .developer: .mintLeaf
        case .apps: .coral
        }
    }
}

extension Kind {

    var title: String {
        switch self {
        case .cache: "应用缓存"
        case .log: "日志与报告"
        case .developer: "开发缓存"
        case .browser: "浏览器缓存"
        case .attachment: "邮件附件"
        case .ai: "AI 模型与缓存"
        case .trash: "废纸篓"
        case .duplicate: "重复文件"
        case .similar: "相似照片"
        case .large: "大文件"
        case .old: "旧文件"
        case .cloud: "云盘文件"
        case .space: "空间透视"
        case .download: "下载整理"
        case .application: "应用与数据"
        case .leftover: "应用残留"
        case .privacy: "隐私痕迹"
        case .threat: "安全复查"
        }
    }

    var info: String {
        switch self {
        case .cache: "按应用查看本地缓存"
        case .log: "日志与崩溃诊断记录"
        case .developer: "Xcode、SwiftPM 等"
        case .browser: "保留密码和书签"
        case .attachment: "查看邮件下载的副本"
        case .ai: "查看模型和下载占用"
        case .trash: "统计并在访达中核对"
        case .duplicate: "逐组保留一份原件"
        case .similar: "对比构图、色彩与亮度"
        case .large: "按大小查找占用大户"
        case .old: "按最后修改日期筛选"
        case .cloud: "查看云盘目录的文件大小"
        case .space: "磁盘分布、系统数据来源与大文件"
        case .download: "安装包、压缩包、视频等"
        case .application: "深度卸载、关联文件与后台组件"
        case .leftover: "查找卸载后的缓存"
        case .privacy: "管理浏览器和最近记录"
        case .threat: "检查签名和启动项目"
        }
    }

    var symbol: String {
        switch self {
        case .cache: "square.stack.3d.up.fill"
        case .log: "doc.text.fill"
        case .developer: "hammer.fill"
        case .browser: "safari.fill"
        case .attachment: "envelope.fill"
        case .ai: "cpu.fill"
        case .trash: "trash.fill"
        case .duplicate: "doc.on.doc.fill"
        case .similar: "photo.stack.fill"
        case .large: "externaldrive.fill"
        case .old: "clock.fill"
        case .cloud: "icloud.fill"
        case .space: "chart.pie.fill"
        case .download: "arrow.down.circle.fill"
        case .application: "square.grid.2x2.fill"
        case .leftover: "shippingbox.fill"
        case .privacy: "hand.raised.fill"
        case .threat: "shield.lefthalf.filled"
        }
    }
    var color: Color {
        switch self {
        case .duplicate, .ai, .old, .privacy: .indigo
        case .similar: .pink
        case .log, .application: .orange
        case .developer, .attachment, .download, .cache, .space: .blue
        case .large, .leftover: .teal
        case .trash: .gray
        case .threat: .mintLeaf
        default: .ocean
        }
    }
    static let files: [Kind] = [.duplicate, .similar, .large, .old, .download, .cloud]
    static let cleaning: [Kind] = [.cache, .log, .developer, .browser, .ai, .attachment, .trash]
}

enum Operation: Equatable {
    case smart, care, cleanup(Bool), targeted, file(Kind), map, developer, buildCache
    var page: Page {
        switch self {
        case .smart, .care: .home
        case .developer, .buildCache: .developer
        case .cleanup, .targeted: .cleanup
        case .file: .files
        case .map: .map
        }
    }
}

extension Array where Element == Candidate {
    var total: Int64 { reduce(0) { $0 + $1.bytes } }
    var actionable: Self { filter { !$0.locked } }
}

struct MovePlan: Identifiable {
    let id = UUID()
    let items: [Candidate]
    let restoring: [TrashRecord]
    var developer: [DeveloperMove] = []
    var workspace: URL? = nil
    var targetedScan: UUID? = nil
}

struct Feedback: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

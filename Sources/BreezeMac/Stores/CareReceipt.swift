import BreezeCore
import Foundation

struct CareReceipt: Identifiable {
    let id: UUID
    let date: Date
    let automatic: Bool
    let readings: CareSnapshot
    let visited: Int
    let protected: [String]
    let before: Int64?
    var after: Int64?
    var issues: [String]

    var difference: String {
        guard let before, let after else { return "可用空间暂不可读" }
        let delta = after - before
        return "可用 " + Units.bytes(after) + "  ·  " + (delta == 0 ? "无变化" : (delta > 0 ? "+" : "−") + Units.bytes(abs(delta)))
    }
}

struct CacheReleaseRequest: Identifiable {
    let id: UUID
    let entries: [TrashRecord]
    var bytes: Int64 { entries.reduce(0) { $0 + $1.bytes } }
}

struct CareEnvironment {
    let home: URL
    let recycler: TrashService
    let defaults: UserDefaults
    let liveApps: () -> Set<String>?

    static var live: Self {
        Self(home: FileManager.default.homeDirectoryForCurrentUser, recycler: TrashService(),
             defaults: .standard, liveApps: TrashService.liveApplications)
    }
}

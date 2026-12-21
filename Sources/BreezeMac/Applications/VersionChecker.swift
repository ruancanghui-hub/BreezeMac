import AppKit
import Combine
import Foundation

struct VersionOffer: Identifiable, Sendable {
    let name: String
    let current: String
    let available: String
    let storeID: Int?
    var id: String { storeID.map { "store-\($0)" } ?? "brew-\(name)" }
}

@MainActor
final class VersionChecker: ObservableObject {
    @Published private(set) var offers: [VersionOffer] = []
    @Published private(set) var activity: String?
    @Published private(set) var installing: String?
    @Published private(set) var note: String?
    @Published private(set) var status: String?
    private var task: Task<Void, Never>?
    let country: String = Locale.current.region?.identifier ?? "US"
    let brew = HomebrewClient.installed
    var busy: Bool { activity != nil || installing != nil }
    
    func reset() {
        guard installing == nil else { return }
        task?.cancel()
        offers = []
        activity = nil
        note = nil
        status = nil
    }
    
    func stopChecking() {
        task?.cancel()
        activity = nil
        status = "已停止检查，保留已找到的更新。"
    }

    /// Contact Apple only after an explicit confirmation in the updates pane.
    func check(_ apps: [InstalledApp]) {
        guard !busy else { return }
        reset()
        let items = apps.filter { $0.storeReceipt && AppDiscovery.accepts($0.identifier) }
        activity = "正在准备版本检查…"
        task = Task { [weak self] in
            guard let self else { return }
            var summary = [String]()
            if let brew {
                activity = "正在读取 Homebrew 版本…"
                let request = Task.detached(priority: .utility) { try brew.updates() }
                do {
                    let results = try await request.value
                    guard !Task.isCancelled else { return }
                    offers += results
                    summary.append("Homebrew 有 \(results.count) 项可更新")
                } catch {
                    guard !Task.isCancelled else { return }
                    summary.append("未能读取 Homebrew 版本")
                }
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 12
            configuration.timeoutIntervalForResource = 20
            configuration.httpShouldSetCookies = false
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            var checked = 0
            for (index, app) in items.enumerated() {
                guard !Task.isCancelled else { return }
                activity = "查询 \(app.name) · \(index + 1)/\(items.count)"
                // Apple's public lookup service has a low request rate limit.
                if index > 0 {
                    do { try await Task.sleep(nanoseconds: 3_200_000_000) } catch { return }
                }
                do {
                    let product = try await StoreLookup.version(of: app.identifier, country: country, session: session)
                    guard !Task.isCancelled else { return }
                    guard let product, app.version != "—" else { continue }
                    checked += 1
                    if product.version.compare(app.version, options: [.numeric, .caseInsensitive]) == .orderedDescending {
                        let offer = VersionOffer(name: app.name, current: app.version, available: product.version, storeID: product.trackId)
                        if !offers.contains(where: { $0.id == offer.id }) { offers.append(offer) }
                    }
                } catch let error as URLError where error.code == .notConnectedToInternet {
                    break
                } catch { continue }
            }
            guard !Task.isCancelled else { return }
            if !items.isEmpty {
                summary.append("商店已核对 \(checked)/\(items.count) 款")
                if checked < items.count { summary.append("部分应用未返回版本，请在商店核对") }
            }
            status = summary.joined(separator: " · ")
            activity = nil
        }
    }
    
    func openStore(id: Int? = nil) {
        let page = id.map { "macappstore://apps.apple.com/\(country.lowercased())/app/id\($0)" }
            ?? "macappstore://showUpdatesPage"
        if let url = URL(string: page), NSWorkspace.shared.open(url) { return }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.AppStore") {
            NSWorkspace.shared.open(app)
        } else {
            note = "找不到 App Store，请在「应用程序」中手动打开。"
        }
    }
    
    func upgrade(_ offer: VersionOffer) {
        guard !busy, let brew, offer.storeID == nil, offers.contains(where: { $0.id == offer.id }) else { return }
        installing = offer.name
        note = nil
        Task {
            let result = await Task.detached(priority: .utility) { brew.upgrade(offer.name) }.value
            installing = nil
            if result {
                note = "Homebrew 已完成 \(offer.name) 的更新命令，请刷新应用列表核对版本。"
                offers.removeAll { $0.id == offer.id }
                status = nil
            } else {
                note = "更新未完成，可能需要退出应用或在终端授权。可在终端执行 brew upgrade --cask \(offer.name)。"
            }
        }
    }
}

private struct StoreLookup: Decodable {
    struct Entry: Decodable {
        let bundleId: String
        let trackId: Int
        let version: String
        let kind: String
    }
    let results: [Entry]
    
    static func version(of bundle: String, country: String, session: URLSession) async throws -> Entry? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "itunes.apple.com"
        components.path = "/lookup"
        components.queryItems = [URLQueryItem(name: "bundleId", value: bundle),
                                 URLQueryItem(name: "entity", value: "macSoftware"),
                                 URLQueryItem(name: "country", value: country)]
        guard let url = components.url else { return nil }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let list = try JSONDecoder().decode(StoreLookup.self, from: data)
        return list.results.first { $0.bundleId == bundle && $0.kind == "mac-software" && $0.trackId > 0 }
    }
}

struct HomebrewClient: Sendable {
    let executable: URL
    static let installed: Self? = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        .map { Self(executable: URL(fileURLWithPath: $0)) }
    
    private struct Report: Decodable {
        let casks: [Cask]
        struct Cask: Decodable {
            let name: String
            let installed_versions: [String]
            let current_version: String
        }
    }
    private static func isToken(_ token: String) -> Bool {
        token.range(of: #"^[a-z0-9][a-z0-9.+@_-]*$"#, options: .regularExpression) != nil
    }

    static func decode(_ data: Data) throws -> [VersionOffer] {
        try JSONDecoder().decode(Report.self, from: data).casks.compactMap { item in
            guard isToken(item.name), let current = item.installed_versions.last else { return nil }
            return VersionOffer(name: item.name, current: current, available: item.current_version, storeID: nil)
        }
    }

    func updates() throws -> [VersionOffer] {
        let output = try run(["outdated", "--cask", "--json=v2"], inspecting: true)
        return try Self.decode(output)
    }
    
    func upgrade(_ token: String) -> Bool {
        guard Self.isToken(token) else { return false }
        do {
            _ = try run(["upgrade", "--cask", token], inspecting: false)
            return true
        } catch { return false }
    }

    private func run(_ args: [String], inspecting: Bool) throws -> Data {
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = args
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOMEBREW_NO_ANALYTICS"] = "1"
        environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        proc.environment = environment
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        if inspecting {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60) {
                if proc.isRunning { proc.terminate() }
            }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        return data
    }
}

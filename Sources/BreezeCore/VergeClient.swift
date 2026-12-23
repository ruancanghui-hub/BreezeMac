import Foundation
import Darwin

public struct VergeGroup: Identifiable, Equatable, Sendable {
    public let name: String
    public let current: String
    public let nodes: [String]
    public var id: String { name }

    public init(name: String, current: String, nodes: [String]) {
        self.name = name
        self.current = current
        self.nodes = nodes
    }
}

public struct VergeInventory: Equatable, Sendable {
    public let mode: String
    public let tun: Bool?
    public let groups: [VergeGroup]

    public init(mode: String, tun: Bool?, groups: [VergeGroup]) {
        self.mode = mode.lowercased()
        self.tun = tun
        self.groups = groups
    }
}

/// Uses the already running desktop client. Never starts services, opens a
/// control port, reads credentials or edits subscription and configuration files.
public struct VergeClient: Sendable {
    public enum Failure: LocalizedError {
        case unavailable, invalidResponse, invalidName, failedProbe, selectionUnconfirmed

        public var errorDescription: String? {
            switch self {
            case .unavailable: "无法连接本机 Clash Verge。请确认应用已启动且本地接口可用。"
            case .invalidResponse: "暂时无法读取 Clash Verge 的节点信息，请刷新后重试。"
            case .invalidName: "该节点或策略组的名称不受支持。"
            case .failedProbe: "这次未取得有效的节点响应时间。"
            case .selectionUnconfirmed: "无法确认切换结果，请在 Clash Verge 中核对当前节点。"
            }
        }
    }

    typealias Transport = @Sendable (Request) async throws -> Data
    private let transport: Transport
    public init() { transport = { try await Self.send($0) } }
    init(transport: @escaping Transport) { self.transport = transport }

    private struct Config: Decodable {
        struct Tunnel: Decodable { let enable: Bool? }
        let mode: String
        let tun: Tunnel?
    }

    private struct Proxies: Decodable {
        struct Entry: Decodable {
            struct History: Decodable { let delay: Int? }
            let name, type, now: String?
            let all: [String]?
            let history: [History]?
        }
        let proxies: [String: Entry]
    }

    public func inventory() async throws -> VergeInventory {
        let config: Config = try await read("/configs")
        let mode = config.mode.lowercased()
        guard ["global", "rule", "direct"].contains(mode) else { throw Failure.invalidResponse }
        let groups: [VergeGroup]
        if mode == "direct" {
            groups = []
        } else {
            let data: Proxies = try await read("/proxies")
            groups = Self.selectors(mode: mode, entries: data.proxies)
        }
        return VergeInventory(mode: mode, tun: config.tun?.enable, groups: groups)
    }

    // Require a known leaf type. Unknown entries, automatic groups, relays and
    // local actions must never be offered as nodes, even under custom names.
    private static let leafTypes: Set<String> = [
        "shadowsocks", "shadowsocksr", "snell", "socks5", "http", "vmess", "vless", "trojan",
        "hysteria", "hysteria2", "wireguard", "tuic", "ssh", "mieru", "anytls"
    ]
    private static let reserved: Set<String> = [
        "direct", "reject", "reject-drop", "pass", "compatible", "dns", "relay", "global"
    ]

    private static func valid(_ name: String, group: Bool = false) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, name.utf8.count <= 384, trimmed != ".", trimmed != "..",
              (group && name == "GLOBAL") || !reserved.contains(trimmed.lowercased()) else { return false }
        return name.unicodeScalars.allSatisfy {
            !$0.properties.isBidiControl && $0.properties.generalCategory != .control &&
            !CharacterSet.newlines.contains($0) && $0 != "/" && $0 != "\\"
        }
    }

    private static func selectors(mode: String, entries: [String: Proxies.Entry]) -> [VergeGroup] {
        func selector(_ name: String) -> Proxies.Entry? {
            guard valid(name, group: true), let item = entries[name],
                  item.name == name, item.type?.lowercased() == "selector" else { return nil }
            return item
        }

        func group(_ name: String) -> VergeGroup? {
            guard let item = selector(name), let current = item.now, let options = item.all else { return nil }
            var seen = Set<String>()
            var alternatives = [(name: String, delay: Int)]()
            for option in options {
                guard let node = entries[option], node.name == option, node.all == nil, node.now == nil,
                      leafTypes.contains(node.type?.lowercased() ?? ""), valid(option),
                      seen.insert(option).inserted, option != current else { continue }
                let last = node.history?.last?.delay
                alternatives.append((option, last.flatMap { (1...65534).contains($0) ? $0 : nil } ?? .max))
            }
            guard seen.contains(current), !alternatives.isEmpty else { return nil }
            // A history entry is only a scheduling hint. Fresh trials determine recommendations.
            let sorted = alternatives.sorted { $0.delay < $1.delay }.map(\.name)
            return VergeGroup(name: name, current: current, nodes: [current] + sorted)
        }

        if mode == "global" {
            // Follow only the active chain of manual groups. Never replace a
            // nested strategy with a leaf on GLOBAL or modify an unrelated group.
            var next = "GLOBAL"
            var visited = Set<String>()
            while visited.insert(next).inserted, let item = selector(next),
                  let current = item.now, item.all?.contains(current) == true {
                if selector(current) == nil { return group(next).map { [$0] } ?? [] }
                next = current
            }
            return []
        }
        return entries.keys.filter { $0 != "GLOBAL" }.sorted().compactMap(group)
    }

    private static let unreserved = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    public func delay(node: String, target: WebTarget) async throws -> Int {
        guard Self.valid(node), let path = node.addingPercentEncoding(withAllowedCharacters: Self.unreserved),
              let url = target.url.absoluteString.addingPercentEncoding(withAllowedCharacters: Self.unreserved)
        else { throw Failure.invalidName }
        struct Delay: Decodable { let delay: Int }
        let result: Delay = try await read("/proxies/\(path)/delay?url=\(url)&timeout=3500&expected=200-399", probe: true)
        guard (1...3500).contains(result.delay) else { throw Failure.failedProbe }
        return result.delay
    }

    /// Called only after the UI confirms the exact change and rechecks the live group.
    public func select(group: String, node: String) async throws {
        guard Self.valid(group, group: true), Self.valid(node),
              let path = group.addingPercentEncoding(withAllowedCharacters: Self.unreserved)
        else { throw Failure.invalidName }
        let payload = try JSONEncoder().encode(["name": node])
        _ = try await request(Request(path: "/proxies/\(path)", payload: payload), failure: .selectionUnconfirmed)
    }

    private func read<T: Decodable>(_ path: String, probe: Bool = false) async throws -> T {
        let failure: Failure = probe ? .failedProbe : .invalidResponse
        let body = try await request(Request(path: path, payload: nil), failure: failure)
        guard let value = try? JSONDecoder().decode(T.self, from: body) else { throw failure }
        return value
    }

    // curl appends a newline and the HTTP status, including on empty 204 responses.
    private func request(_ request: Request, failure: Failure) async throws -> Data {
        try Task.checkCancellation()
        let output: Data
        do { output = try await transport(request) }
        catch is CancellationError { throw CancellationError() }
        catch { throw request.payload == nil ? Failure.unavailable : Failure.selectionUnconfirmed }
        try Task.checkCancellation()
        let status = request.payload == nil ? "\n200" : "\n204"
        guard output.count <= request.limit, output.suffix(4).elementsEqual(status.utf8) else { throw failure }
        return output.dropLast(4)
    }

    struct Request: Sendable {
        let path: String
        let payload: Data?
        var limit: Int { path == "/proxies" ? 8_388_608 : 131_072 }

        // Keep names off the process command line. Paths are percent-encoded,
        // and JSON is quoted separately for curl's double-quoted config grammar.
        var standardInput: Data {
            var config = "url = \"http://localhost\(path)\"\n"
            if let payload {
                let json = String(decoding: payload, as: UTF8.self)
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                config += "data-raw = \"\(json)\"\n"
            }
            return Data(config.utf8)
        }
    }

    private static let directory = "/tmp/verge"
    private static let socket = directory + "/verge-mihomo.sock"

    private static func trusted(_ path: String, type: mode_t) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == type,
              info.st_uid == 0 || info.st_uid == geteuid() else { return false }
        return type != S_IFDIR || (info.st_mode & S_IWOTH) == 0
    }

    @MainActor private static func send(_ request: Request) async throws -> Data {
        try Task.checkCancellation()
        guard trusted(directory, type: S_IFDIR), trusted(socket, type: S_IFSOCK) else { throw Failure.unavailable }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        child.environment = [:]
        var args = ["-q", "--silent", "--globoff", "--unix-socket", socket, "--noproxy", "*",
                    "--connect-timeout", "1", "--max-time", "5", "--max-filesize", String(request.limit),
                    "--write-out", "\\n%{http_code}", "--request", request.payload == nil ? "GET" : "PUT"]
        if request.payload != nil { args += ["--header", "Content-Type: application/json"] }
        child.arguments = args + ["--config", "-"]
        let input = Pipe()
        let bytes = request.standardInput
        // A small bounded payload fits the pipe before spawn, avoiding a writer
        // race when the controller exits or the operation is cancelled.
        guard bytes.count <= 4096 else { throw Failure.invalidName }
        try input.fileHandleForWriting.write(contentsOf: bytes)
        try input.fileHandleForWriting.close()
        child.standardInput = input
        return try await BoundedNetworkProcess(process: child, timeout: .seconds(6)).read(maxBytes: request.limit)
    }
}

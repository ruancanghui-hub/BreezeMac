import XCTest
@testable import BreezeCore

final class VergeClientTests: XCTestCase {
    private func client(mode: String = "Global", proxies: String) -> VergeClient {
        VergeClient { request in
            XCTAssertNil(request.payload)
            switch request.path {
            case "/configs":
                return Data("{\"mode\":\"\(mode)\",\"tun\":{\"enable\":true}}\n200".utf8)
            case "/proxies":
                return Data("{\"proxies\":{\(proxies)}}\n200".utf8)
            default:
                XCTFail("Unexpected endpoint")
                throw VergeClient.Failure.invalidResponse
            }
        }
    }

    private let leaves = #"""
    "A":{"name":"A","type":"Vmess","history":null},
    "B":{"name":"B","type":"WireGuard","history":[{"delay":30},{"delay":120}]},
    "C":{"name":"C","type":"Shadowsocks","history":[{"delay":180},{"delay":40}]},
    "D":{"name":"D","type":"Hysteria2","history":[{"delay":0}]}
    """#

    func testGlobalFollowsOnlyActiveManualGroupAndRanksHistory() async throws {
        let input = #"""
        "GLOBAL":{"name":"GLOBAL","type":"Selector","now":"🌏 线路","all":["A","B","🌏 线路"]},
        "🌏 线路":{"name":"🌏 线路","type":"Selector","now":"A","all":["A","D","B","C","C","直连","REJECT","R","自动","缺少","未知","代理组"]},
        "直连":{"name":"直连","type":"Direct"},
        "REJECT":{"name":"REJECT","type":"Reject"},
        "R":{"name":"R","type":"Relay"},
        "自动":{"name":"自动","type":"URLTest","all":["A","B"],"now":"B"},
        "未知":{"name":"未知","type":"Custom"},
        "代理组":{"name":"代理组","type":"Vless","all":["B"]},
        "其他":{"name":"其他","type":"Selector","now":"C","all":["A","C"]},
        """# + leaves
        let inventory = try await client(proxies: input).inventory()
        XCTAssertEqual(inventory.mode, "global")
        XCTAssertEqual(inventory.tun, true)
        XCTAssertEqual(inventory.groups, [VergeGroup(name: "🌏 线路", current: "A", nodes: ["A", "C", "B", "D"])])
    }

    func testRuleExcludesGlobalAndAutomaticSelectors() async throws {
        let input = #"""
        "GLOBAL":{"name":"GLOBAL","type":"Selector","now":"A","all":["A","B"]},
        "手动":{"name":"手动","type":"Selector","now":"B","all":["A","B"]},
        "自动":{"name":"自动","type":"Fallback","now":"B","all":["A","B"]},
        "不转发":{"name":"不转发","type":"Selector","now":"DIRECT","all":["DIRECT","A","B"]},
        "DIRECT":{"name":"DIRECT","type":"Direct"},
        """# + leaves
        let rule = try await client(mode: "rule", proxies: input).inventory()
        XCTAssertEqual(rule.groups, [VergeGroup(name: "手动", current: "B", nodes: ["B","A"])])
        let global = try await client(proxies: input).inventory()
        XCTAssertEqual(global.groups, [VergeGroup(name: "GLOBAL", current: "A", nodes: ["A","B"])])
    }

    func testNoAutomaticDirectIncompleteOrCyclicRoutes() async throws {
        for active in ["DIRECT", "自动", "GLOBAL", "不存在", "A"] {
            let input = #"""
            "GLOBAL":{"name":"GLOBAL","type":"Selector","now":"\#(active)","all":["DIRECT","自动","GLOBAL","不存在","B","C"]},
            "DIRECT":{"name":"DIRECT","type":"Direct"},
            "自动":{"name":"自动","type":"URLTest","now":"B","all":["A","B"]},
            """# + leaves
            let inventory = try await client(proxies: input).inventory()
            XCTAssertTrue(inventory.groups.isEmpty)
        }
        let direct = try await client(mode: "Direct", proxies: "malformed").inventory()
        XCTAssertTrue(direct.groups.isEmpty)
    }

    func testTrialConfinesEscapedNameAndTargetToOneRequest() async throws {
        let client = VergeClient { request in
            XCTAssertEqual(request.path, "/proxies/%F0%9F%8C%8F%20%E7%94%B2%3F%23%25%26%5B%5D/delay?url=https%3A%2F%2Fwww.apple.com%2F&timeout=3500&expected=200-399")
            XCTAssertNil(request.payload)
            XCTAssertEqual(String(decoding: request.standardInput, as: UTF8.self), "url = \"http://localhost\(request.path)\"\n")
            return Data("{\"delay\":81}\n200".utf8)
        }
        let value = try await client.delay(node: "🌏 甲?#%&[]", target: .apple)
        XCTAssertEqual(value, 81)
    }

    func testSelectionIsJSONWithEscapedGroupAndRequires204() async throws {
        let node = "🌏 甲 \"测试\""
        let client = VergeClient { request in
            XCTAssertEqual(request.path, "/proxies/%E7%BB%84%20%26%23")
            let payload = try XCTUnwrap(request.payload)
            let decoded = try JSONDecoder().decode([String:String].self, from: payload)
            XCTAssertEqual(decoded, ["name": node])
            let lines = String(decoding: request.standardInput, as: UTF8.self).split(separator: "\n")
            XCTAssertEqual(lines.count, 2)
            XCTAssertTrue(lines.last?.hasPrefix("data-raw = \"{\\\"name\\\":") == true)
            return Data("\n204".utf8)
        }
        try await client.select(group: "组 &#", node: node)

        let rejected = VergeClient { _ in Data("no changes\n200".utf8) }
        do { try await rejected.select(group: "GLOBAL", node: node); XCTFail("Expected 204 only") }
        catch VergeClient.Failure.selectionUnconfirmed {}
    }

    func testUnsupportedNamesNeverReachTransport() async throws {
        let client = VergeClient { _ in
            XCTFail("Unsafe name reached transport")
            return Data()
        }
        for name in ["", " ", ".", "..", "a/b", "A\\B", "A\nB", "A\u{202e}B", "DIRECT", "pass", "REJECT-DROP", "GLOBAL", String(repeating: "🌏", count: 200)] {
            do { _ = try await client.delay(node: name, target: .microsoft); XCTFail("Unsupported name") }
            catch VergeClient.Failure.invalidName {}
            do { try await client.select(group: "GLOBAL", node: name); XCTFail("Unsupported node") }
            catch VergeClient.Failure.invalidName {}
        }
        do { try await client.select(group: "../configs", node: "A"); XCTFail("Invalid path") }
        catch VergeClient.Failure.invalidName {}
    }

    func testMissingStatusRedirectsAndInvalidReadingsDoNotBecomeLatency() async throws {
        for output in ["{\"delay\":80}", "{\"delay\":50}\n301", "{\"delay\":true}\n200",
                       "{\"delay\":0}\n200", "{\"delay\":4000}\n200", "not json\n200",
                       String(repeating: " ", count: 150_000) + "{\"delay\":10}\n200"] {
            let client = VergeClient { _ in Data(output.utf8) }
            do { _ = try await client.delay(node: "A", target: .microsoft); XCTFail("Invalid reading") }
            catch VergeClient.Failure.failedProbe {}
        }
        do { _ = try await client(proxies: "malformed").inventory(); XCTFail("Malformed metadata") }
        catch VergeClient.Failure.invalidResponse {}
    }

    func testTransportCancellationAndFailureRedaction() async throws {
        let cancelled = VergeClient { _ in throw CancellationError() }
        do { _ = try await cancelled.inventory(); XCTFail("Missing cancellation") }
        catch is CancellationError {}
        let unavailable = VergeClient { _ in
            throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "private metadata"])
        }
        do { _ = try await unavailable.inventory(); XCTFail("Expected failure") }
        catch { XCTAssertFalse(error.localizedDescription.contains("private metadata")) }
    }
}


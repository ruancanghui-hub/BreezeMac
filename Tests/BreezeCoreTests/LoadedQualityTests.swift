import XCTest
@testable import BreezeCore

final class LoadedQualityTests: XCTestCase {
    private func parse(_ text: String) -> LoadedQuality? { LoadedQuality(json: Data(text.utf8)) }

    func testConcurrentResultKeepsOnlyQualityMeasurements() throws {
        let result = try XCTUnwrap(parse(#"""
        { "base_rtt": 14.25, "dl_throughput": 125500000, "ul_throughput": 8800000,
          "dl_flows": 6, "responsiveness": 351, "interface_name": "ignored", "il_h2_req_resp": [1, 3] }
        """#))
        XCTAssertEqual(result.downloadMbps, 125.5)
        XCTAssertEqual(result.uploadMbps, 8.8)
        XCTAssertEqual(result.rpm, 351)
        XCTAssertEqual(result.idleMilliseconds, 14.25)
        XCTAssertFalse(String(describing: result).contains("ignored"))
    }

    func testPartialMetricsAndLegacyKey() throws {
        let result = try XCTUnwrap(parse(#"{"dl_throughput":"1200000","base_rt":"52.8","dl_responsiveness":750}"#))
        XCTAssertEqual(result.downloadMbps, 1.2)
        XCTAssertEqual(result.idleMilliseconds, 52.8)
        XCTAssertNil(result.uploadMbps)
        XCTAssertNil(result.rpm, "Directional RPM is not combined RPM")
        XCTAssertTrue(result.suggestion.contains("未取得"))
    }

    func testRejectsInvalidAndIncompleteOutput() {
        for invalid in ["", "[]", "{}", "bad json", #"{"dl_throughput":true}"#,
                        #"{"responsiveness":"infinity","ul_throughput":-2,"base_rtt":"NaN"}"#,
                        #"{"error_code":-1009,"responsiveness":520}"#,
                        #"{"error_domain":"NSURLErrorDomain","ul_throughput":0}"#] {
            XCTAssertNil(parse(invalid))
        }
        XCTAssertNil(parse(#"{"dl_throughput":1}"# + String(repeating: " ", count: 1_048_576)))
    }

    func testZeroCapacityInvalidRPMAndSuggestions() throws {
        let partial = try XCTUnwrap(parse(#"{"responsiveness":0,"dl_throughput":0,"ul_throughput":false}"#))
        XCTAssertEqual(partial.downloadMbps, 0)
        XCTAssertNil(partial.uploadMbps)
        XCTAssertNil(partial.rpm)
        XCTAssertTrue(try XCTUnwrap(parse(#"{"responsiveness":120}"#)).suggestion.contains("同步"))
        XCTAssertTrue(try XCTUnwrap(parse(#"{"base_rtt":105,"responsiveness":120}"#)).suggestion.contains("空闲"))
    }

    @MainActor private func fixture(_ binary: String, _ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        return process
    }

    @MainActor func testLocalFixtureWithoutNetworkAndSingleUse() async throws {
        let process = fixture("/bin/echo", [#"{"responsiveness":402}"#])
        let probe = LoadedQualityTest(process: process, timeout: .seconds(2))
        let report = try await probe.measure()
        XCTAssertEqual(report.rpm, 402)
        XCTAssertFalse(process.isRunning)
        do { _ = try await probe.measure(); XCTFail("A test must be single-use") }
        catch LoadedQualityTest.Failure.incomplete {}
    }

    @MainActor func testBoundedReadPreservesExplicitStdinAndRejectsOversizedData() async throws {
        let data = Data("本地模拟输入\n".utf8)
        func command() throws -> BoundedNetworkProcess {
            let child = fixture("/bin/cat", [])
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: data)
            try pipe.fileHandleForWriting.close()
            child.standardInput = pipe
            return BoundedNetworkProcess(process: child, timeout: .seconds(2))
        }
        let output = try await command().read(maxBytes: data.count)
        XCTAssertEqual(output, data)
        do {
            _ = try await command().read(maxBytes: data.count - 1)
            XCTFail("Exceeded the requested size limit")
        } catch LoadedQualityTest.Failure.incomplete {}
    }

    @MainActor func testFailedRunDoesNotExposePartialResults() async throws {
        let bad = fixture("/bin/echo", [#"{"dl_throughput":45000000,"error_code":-1001}"#])
        let probe = LoadedQualityTest(process: bad, timeout: .seconds(2))
        do { _ = try await probe.measure(); XCTFail("Failed observation was returned") }
        catch LoadedQualityTest.Failure.incomplete {}
        XCTAssertFalse(bad.isRunning)

        let unused = fixture("/bin/sleep", ["5"])
        let cancelled = LoadedQualityTest(process: unused, timeout: .seconds(2))
        cancelled.cancel()
        do { _ = try await cancelled.measure(); XCTFail("Cancelled before start") }
        catch is CancellationError {}
        XCTAssertFalse(unused.isRunning)
    }

    @MainActor func testTimeoutAndCancellationStopLocalFixture() async throws {
        let process = fixture("/bin/sleep", ["5"])
        let probe = LoadedQualityTest(process: process, timeout: .milliseconds(100))
        do { _ = try await probe.measure(); XCTFail("Expected timeout") }
        catch LoadedQualityTest.Failure.timedOut {}
        XCTAssertFalse(process.isRunning)

        let second = fixture("/bin/sleep", ["5"])
        let cancelled = LoadedQualityTest(process: second, timeout: .seconds(3))
        let task = Task { try await cancelled.measure() }
        try await Task.sleep(for: .milliseconds(120))
        cancelled.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError {}
        XCTAssertFalse(second.isRunning)
    }
}

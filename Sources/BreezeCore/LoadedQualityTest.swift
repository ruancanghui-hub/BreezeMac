import Foundation
import Darwin

/// One user-confirmed run, with no shell, custom endpoint, disk output or diagnostics log.
@MainActor
public final class LoadedQualityTest {
    public enum Failure: Error { case unavailable, timedOut, incomplete }
    private let run: BoundedNetworkProcess

    init(process: Process, timeout: Duration) {
        run = BoundedNetworkProcess(process: process, timeout: timeout)
    }
    public func cancel() { run.cancel() }
    public func measure() async throws -> LoadedQuality {
        let data = try await run.read()
        guard let parsed = LoadedQuality(json: data) else { throw Failure.incomplete }
        return parsed
    }

    /// Explicit, non-metered download trials only. Older systems may omit the result.
    public static func downloadCheck() async throws -> Double {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        child.arguments = ["-u", "-M", "12", "-c"]
        let sample = try await LoadedQualityTest(process: child, timeout: .seconds(17)).measure()
        guard let value = sample.downloadMbps, value.isFinite, value > 0 else { throw Failure.incomplete }
        return value
    }

    public convenience init() {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        child.arguments = ["-c"]
        self.init(process: child, timeout: .seconds(45))
    }
}

/// One bounded read of a child process started by BreezeMac.
@MainActor
final class BoundedNetworkProcess {
    typealias Failure = LoadedQualityTest.Failure
    private let process: Process
    private let timeout: Duration
    private var started = false
    private var cancelled = false

    // Tests substitute local fixture producers, never the network tool.
    init(process: Process, timeout: Duration) {
        self.process = process
        self.timeout = timeout
    }

    public func cancel() {
        cancelled = true
        if process.isRunning { process.terminate() }
    }

    func read(maxBytes: Int = LoadedQuality.maxBytes) async throws -> Data {
        guard !started else { throw Failure.incomplete }
        guard !cancelled else { throw CancellationError() }
        try Task.checkCancellation()
        started = true

        let output = Pipe()
        let input = output.fileHandleForReading
        defer { try? input.close() }
        let fd = input.fileDescriptor
        // Drain continuously, including output bigger than one pipe buffer. Nonblocking
        // reads avoid a stalled child ever blocking navigation or the Cancel action.
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw Failure.unavailable }
        if process.standardInput == nil { process.standardInput = FileHandle.nullDevice }
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        do { try process.run() } catch { throw Failure.unavailable }

        let deadline = ContinuousClock.now + timeout
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        do {
            while true {
                try Task.checkCancellation()
                guard !cancelled else { throw CancellationError() }
                guard ContinuousClock.now < deadline else { throw Failure.timedOut }
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    guard data.count + count <= maxBytes else { throw Failure.incomplete }
                    data.append(contentsOf: buffer.prefix(count))
                    continue
                }
                if count == 0, !process.isRunning { break }
                if count < 0, errno != EAGAIN, errno != EINTR { throw Failure.incomplete }
                try await Task.sleep(for: .milliseconds(60))
            }
        } catch {
            if process.isRunning {
                process.terminate()
                // User cancellation should still allow a brief graceful exit.
                await Task.detached { try? await Task.sleep(for: .milliseconds(250)) }.value
                if process.isRunning, process.processIdentifier > 1 {
                    _ = Darwin.kill(process.processIdentifier, SIGKILL)
                }
            }
            throw error
        }
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw Failure.incomplete }
        return data
    }
}

import Foundation

/// Each request has an isolated connection pool. System resolver caches and user
/// proxies remain in effect. Only dates and the proxy flag leave the delegate.
private final class HeaderMetrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var lookup: Double?
    private var connection: Double?
    private var proxy = false

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let item = metrics.transactionMetrics.last else { return }
        func ms(_ start: Date?, _ end: Date?) -> Double? {
            guard let start, let end, end >= start else { return nil }
            return end.timeIntervalSince(start) * 1000
        }
        lock.withLock {
            proxy = item.isProxyConnection
            guard !item.isReusedConnection, item.resourceFetchType == .networkLoad else { return }
            lookup = ms(item.domainLookupStartDate, item.domainLookupEndDate)
            connection = ms(item.connectStartDate, item.connectEndDate)
        }
    }

    func reading(_ target: WebTarget, elapsed: Double? = nil, failure: WebFailure? = nil) -> WebReading {
        lock.withLock {
            WebReading(target: target, responseMS: elapsed, dnsMS: lookup,
                       connectMS: connection, viaProxy: proxy, failure: failure)
        }
    }
}

public enum WebProbe {
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 6
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    static func request(_ target: WebTarget) -> URLRequest {
        var request = URLRequest(url: target.url)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        return request
    }

    private static func measure(_ target: WebTarget) async throws -> WebReading {
        try Task.checkCancellation()
        let delegate = HeaderMetrics()
        let session = URLSession(configuration: configuration(), delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let start = ContinuousClock.now
        do {
            let (_, response) = try await session.data(for: request(target))
            let time = start.duration(to: .now).components
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
                return delegate.reading(target, failure: .status)
            }
            return delegate.reading(target, elapsed: Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15)
        } catch {
            try Task.checkCancellation()
            return delegate.reading(target, failure: (error as? URLError).map { WebFailure.from($0.code) } ?? .other)
        }
    }

    public static func run(progress: @Sendable (Int) async -> Void = { _ in }) async throws -> WebCheck {
        try await collect(probe: { try await measure($0) }, progress: progress)
    }

    static func collect(probe: @Sendable (WebTarget) async throws -> WebReading,
                        progress: @Sendable (Int) async -> Void) async throws -> WebCheck {
        var readings: [WebReading] = []
        for i in 1...WebCheck.rounds {
            try Task.checkCancellation()
            await progress(i)
            try Task.checkCancellation()
            async let apple = probe(.apple)
            async let microsoft = probe(.microsoft)
            readings += try await [apple, microsoft]
        }
        try Task.checkCancellation()
        return WebCheck(readings)
    }
}

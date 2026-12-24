import Foundation

struct HTTPResponse: Sendable {
    let status: Int
    let body: Data
    let retryAfter: Int?
}

protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

/// The catalogue owns its expiry policy. Keep HTTP responses, cookies and credentials off disk.
struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (body, response) = try await session.data(for: request, delegate: DirectRequests())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return HTTPResponse(
            status: http.statusCode,
            body: body,
            retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }
        )
    }

    /// Avoid bypassing request spacing or forwarding a search to a different host.
    private final class DirectRequests: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }
}

protocol RequestClock: Sendable {
    var now: Duration { get async }
    func sleep(for delay: Duration) async throws
}

struct MonotonicRequestClock: RequestClock {
    private let origin = ContinuousClock.now

    var now: Duration { origin.duration(to: .now) }

    func sleep(for delay: Duration) async throws {
        try await Task.sleep(for: delay)
    }
}

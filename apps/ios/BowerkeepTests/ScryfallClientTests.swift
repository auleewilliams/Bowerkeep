import Foundation
import Testing
@testable import Bowerkeep

/// Every test gets a private clock and scripted transport. An exhausted script stays offline.
actor CatalogStub: HTTPTransport, RequestClock {
    private var replies: [HTTPResponse]
    private(set) var requests: [URLRequest] = []
    private(set) var times: [Duration] = []
    private(set) var now: Duration = .zero

    init(_ replies: [HTTPResponse] = []) {
        self.replies = replies
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        requests.append(request)
        times.append(now)
        guard !replies.isEmpty else { throw URLError(.notConnectedToInternet) }
        return replies.removeFirst()
    }

    func sleep(for delay: Duration) async throws {
        try Task.checkCancellation()
        now += delay
    }

    static func reply(_ body: String, status: Int = 200, retryAfter: Int? = nil) -> HTTPResponse {
        HTTPResponse(status: status, body: Data(body.utf8), retryAfter: retryAfter)
    }

    static func card(
        _ id: UUID, number: String = "42a", name: String = "Dawn & Dusk", language: String = "en"
    ) -> String {
        """
        {
          "object":"card","id":"\(id.uuidString)","name":"\(name)","lang":"\(language)",
          "set":"tst","set_name":"Test Edition","collector_number":"\(number)",
          "type_line":"Artifact","finishes":["foil","etched"],"games":["paper"],
          "released_at":"2002-04-05","frame":"1997",
          "image_uris":{"normal":"https://cards.scryfall.io/normal/front/a/b/\(id.uuidString).jpg"},
          "prices":{"usd":null,"usd_foil":"1.30","usd_etched":"2.01"}
        }
        """
    }

    static func list(_ cards: [String], missing: [UUID] = [], hasMore: Bool = false) -> HTTPResponse {
        let identifiers = missing.map { #"{"id":"\#($0.uuidString)"}"# }.joined(separator: ",")
        return reply("""
            {"object":"list","has_more":\(hasMore),"data":[\(cards.joined(separator: ","))],
             "not_found":[\(identifiers)]}
            """)
    }
}

struct ScryfallClientTests {
    @Test func exactAndFuzzyUseSeparateEndpointsAndRequiredHeaders() async throws {
        let id = UUID()
        let reply = CatalogStub.reply(CatalogStub.card(id))
        let stub = CatalogStub([reply, reply])
        let client = ScryfallClient(transport: stub, clock: stub)
        let exact = try await client.exact(setCode: "TST", collectorNumber: "42a")
        let named = try await client.fuzzy(name: "Dawn & Dusk + 1")
        #expect(exact?.id == id)
        #expect(named?.id == id)
        let requests = await stub.requests
        try #require(requests.count == 2)
        #expect(requests[0].url?.absoluteString == "https://api.scryfall.com/cards/tst/42a/en")
        let url = try #require(requests[1].url)
        #expect(url.path == "/cards/named")
        #expect(url.absoluteString.contains("%2B"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items == [URLQueryItem(name: "fuzzy", value: "Dawn & Dusk + 1")])
        for request in requests {
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "Bowerkeep/0.1 (iOS; personal collection manager)")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json;q=0.9,*/*;q=0.8")
        }
    }

    @Test func concurrentLookupsShareOneRequestInterval() async throws {
        let stub = CatalogStub(Array(repeating: CatalogStub.reply("{}", status: 404), count: 3))
        let client = ScryfallClient(transport: stub, clock: stub)
        async let first = client.fuzzy(name: "A")
        async let second = client.exact(setCode: "TST", collectorNumber: "1")
        async let third = client.fuzzy(name: "C")
        let answers = try await [first, second, third]
        #expect(answers.allSatisfy { $0 == nil })
        let times: [Duration] = await stub.times
        #expect(times == [.zero, .milliseconds(150), .milliseconds(300)])
    }

    @Test func collectionUsesDistinctIDsInFirstSeenOrderAndCapsRequestsAt75() async throws {
        struct Body: Decodable {
            struct Entry: Decodable { let id: UUID }
            let identifiers: [Entry]
        }
        let ids = (0..<151).map { _ in UUID() }
        let stub = CatalogStub([
            CatalogStub.list(ids.prefix(75).reversed().map { CatalogStub.card($0) }),
            CatalogStub.list(ids[75..<150].reversed().map { CatalogStub.card($0) }),
            CatalogStub.list([CatalogStub.card(ids[150])])
        ])
        let client = ScryfallClient(transport: stub, clock: stub)
        let empty = try await client.collection(ids: [])
        #expect(empty.isEmpty)
        let cards = try await client.collection(ids: ids + Array(ids.reversed()))
        #expect(cards.map(\.id) == ids)
        let requests = await stub.requests
        var batches: [[UUID]] = []
        for request in requests {
            #expect(request.url?.absoluteString == "https://api.scryfall.com/cards/collection")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let data = try #require(request.httpBody)
            let body = try JSONDecoder().decode(Body.self, from: data)
            batches.append(body.identifiers.map(\.id))
        }
        #expect(batches.map(\.count) == [75, 75, 1])
        #expect(batches.flatMap { $0 } == ids)
        let times: [Duration] = await stub.times
        #expect(times == [.zero, .milliseconds(150), .milliseconds(300)])
    }

    @Test func mismatchedIdentitiesAndNonEnglishPrintingsAreNeverReturnedAsExact() async {
        let stub = CatalogStub([
            CatalogStub.reply(CatalogStub.card(UUID(), number: "42b")),
            CatalogStub.reply(CatalogStub.card(UUID(), language: "fr")),
            CatalogStub.list([CatalogStub.card(UUID())])
        ])
        let client = ScryfallClient(transport: stub, clock: stub)
        for _ in 0..<2 {
            await #expect(throws: CatalogError.malformed) {
                try await client.exact(setCode: "TST", collectorNumber: "42a")
            }
        }
        await #expect(throws: CatalogError.malformed) { try await client.collection(ids: [UUID()]) }
    }

    @Test func aThrottleStopsTheBatchAndHonorsRetryAfterWithoutAutomaticRetries() async throws {
        let ids = (0..<80).map { _ in UUID() }
        let stub = CatalogStub([
            CatalogStub.reply("{}", status: 429, retryAfter: 90), CatalogStub.list([], missing: [ids[0]])
        ])
        let client = ScryfallClient(transport: stub, clock: stub)
        await #expect(throws: CatalogError.throttled) { try await client.collection(ids: ids) }
        try await stub.sleep(for: .seconds(89))
        await #expect(throws: CatalogError.throttled) { try await client.fuzzy(name: "Archive") }
        let attempts = await stub.requests.count
        #expect(attempts == 1)
        try await stub.sleep(for: .seconds(1))
        let result = try await client.collection(ids: [ids[0]])
        #expect(result.isEmpty)
        let times: [Duration] = await stub.times
        #expect(times == [.zero, .seconds(90)])
    }

    @Test func batchesDistinguishExplicitMissesFromIncompleteOrContradictoryReplies() async throws {
        let first = UUID()
        let second = UUID()
        let cards = [CatalogStub.card(first)]
        let stub = CatalogStub([
            CatalogStub.list(cards, missing: [second]),
            CatalogStub.list(cards),
            CatalogStub.list(cards, missing: [first, second]),
            CatalogStub.list(cards, missing: [second], hasMore: true),
            CatalogStub.list(cards, missing: [second, second]),
            CatalogStub.list(cards, missing: [UUID()])
        ])
        let client = ScryfallClient(transport: stub, clock: stub)
        let found = try await client.collection(ids: [first, second])
        #expect(found.map(\.id) == [first])
        for _ in 0..<5 {
            await #expect(throws: CatalogError.malformed) {
                try await client.collection(ids: [first, second])
            }
        }
    }

    @Test func cancellationDoesNotDiscardAnAlreadyReceivedThrottle() async {
        struct CancellingTransport: HTTPTransport {
            let stub: CatalogStub
            func send(_ request: URLRequest) async throws -> HTTPResponse {
                let response = try await stub.send(request)
                // Cancel only this request. The task handle never leaves its synchronous scope.
                withUnsafeCurrentTask { $0?.cancel() }
                return response
            }
        }
        let stub = CatalogStub([CatalogStub.reply("{}", status: 429, retryAfter: 120)])
        let client = ScryfallClient(transport: CancellingTransport(stub: stub), clock: stub)
        let cancelled = Task { try await client.fuzzy(name: "Archive") }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        await #expect(throws: CatalogError.throttled) { try await client.fuzzy(name: "Meadow") }
        let attempts = await stub.requests.count
        #expect(attempts == 1)
    }

    @Test func distinguishesNoMatchBadJSONAndOutages() async throws {
        let stub = CatalogStub([
            CatalogStub.reply("{}", status: 404), CatalogStub.reply(""),
            CatalogStub.reply("{"), CatalogStub.reply("{}", status: 503)
        ])
        let client = ScryfallClient(transport: stub, clock: stub)
        let missing = try await client.fuzzy(name: "Absent")
        #expect(missing == nil)
        for _ in 0..<2 {
            await #expect(throws: CatalogError.malformed) { try await client.fuzzy(name: "Broken") }
        }
        for _ in 0..<2 {
            await #expect(throws: CatalogError.unavailable) { try await client.fuzzy(name: "Offline") }
        }
    }

    @Test func retryAfterSupportsBothDelaySecondsAndHTTPDates() {
        let now = Date(timeIntervalSince1970: 0.25)
        #expect(HTTPResponse.retryDelay("90", at: now) == 90)
        #expect(HTTPResponse.retryDelay("Thu, 01 Jan 1970 00:02:00 GMT", at: now) == 120)
        #expect(HTTPResponse.retryDelay("-2", at: now) == nil)
        #expect(HTTPResponse.retryDelay("bad response", at: now) == nil)
        #expect(HTTPResponse.retryDelay(nil, at: now) == nil)
    }
}

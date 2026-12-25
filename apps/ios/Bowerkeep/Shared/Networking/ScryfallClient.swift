import Foundation

/// One instance serves all lookups, including price refreshes, so they share the same rate limit.
actor ScryfallClient {
    static let batchLimit = 75
    private let transport: any HTTPTransport
    private let clock: any RequestClock
    private var nextRequest: Duration = .zero
    private var blockedUntil: Duration = .zero
    private var busy = false
    private var pending: [CheckedContinuation<Void, Never>] = []

    init(
        transport: any HTTPTransport = URLSessionTransport(),
        clock: any RequestClock = MonotonicRequestClock()
    ) {
        self.transport = transport
        self.clock = clock
    }

    func exact(setCode: String, collectorNumber: String) async throws -> ScryfallCard? {
        let code = setCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let number = collectorNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              !number.isEmpty, number != ".", number != "..",
              !number.contains("/"), !number.contains("\\") else { throw CatalogError.invalidQuery }
        let request = try Self.request(path: "/cards/\(code)/\(number)/en")
        guard let card = try await lookup(request) else { return nil }
        guard card.set.lowercased() == code,
              card.collectorNumber.lowercased() == number.lowercased() else { throw CatalogError.malformed }
        return card
    }

    func fuzzy(name: String) async throws -> ScryfallCard? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CatalogError.invalidQuery }
        let request = try Self.request(path: "/cards/named", query: [URLQueryItem(name: "fuzzy", value: title)])
        return try await lookup(request)
    }

    func artwork(at url: URL) async throws -> Data? {
        guard ScryfallCard.Images.accepts(url) else { throw CatalogError.invalidQuery }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/jpeg, image/png", forHTTPHeaderField: "Accept")
        return try await send(request)
    }

    /// Search by the selected card's identity. Build pages on our fixed API
    /// origin and send each through exactly the same rate limiter as named requests.
    func editions(of seed: CardPrinting) async throws -> [ScryfallCard] {
        struct Page: Decodable {
            let object: String
            let hasMore: Bool
            let totalCards: Int
            let data: [ScryfallCard]
        }

        guard seed.isSelectable else { throw CatalogError.invalidQuery }
        let identity: String
        if let id = seed.oracleID {
            identity = "oracleid:" + id.uuidString.lowercased()
        } else {
            let name = seed.name.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            identity = "!\"\(name)\""
        }
        var output: [ScryfallCard] = []
        var ids: Set<UUID> = []
        var total: Int?
        var number = 1
        while true {
            let request = try Self.request(path: "/cards/search", query: [
                URLQueryItem(name: "q", value: identity + " game:paper lang:en"),
                URLQueryItem(name: "unique", value: "prints"),
                URLQueryItem(name: "include_variations", value: "true"),
                URLQueryItem(name: "order", value: "released"),
                URLQueryItem(name: "page", value: String(number))
            ])
            guard let data = try await send(request) else {
                throw number == 1 ? CatalogError.notFound : CatalogError.malformed
            }
            let page = try Self.decode(Page.self, from: data)
            guard page.object == "list", !page.data.isEmpty,
                  total == nil || total == page.totalCards else { throw CatalogError.malformed }
            total = page.totalCards
            for card in page.data {
                try card.validate()
                guard ids.insert(card.id).inserted else { throw CatalogError.malformed }
                if let oracle = seed.oracleID {
                    guard card.oracleId == oracle else { throw CatalogError.malformed }
                } else {
                    guard card.name.lowercased() == seed.name.lowercased() else { throw CatalogError.malformed }
                }
                if card.id == seed.id {
                    guard try card.printing().hasSameIdentity(as: seed) else { throw CatalogError.malformed }
                }
                output.append(card)
            }
            guard output.count <= page.totalCards, page.hasMore == (output.count < page.totalCards) else {
                throw CatalogError.malformed
            }
            if !page.hasMore { break }
            number += 1
        }
        guard ids.contains(seed.id) else { throw CatalogError.malformed }
        return output
    }

    func collection(ids: [UUID], allowExpensive: Bool = true) async throws -> [ScryfallCard] {
        struct Page: Decodable {
            struct Identifier: Decodable { let id: UUID }
            let object: String
            let hasMore: Bool
            let notFound: [Identifier]?
            let data: [ScryfallCard]
        }

        var seen = Set<UUID>()
        let unique = ids.filter { seen.insert($0).inserted }
        var output: [ScryfallCard] = []
        for start in stride(from: 0, to: unique.count, by: Self.batchLimit) {
            let batch = unique[start...].prefix(Self.batchLimit)
            var request = try Self.request(path: "/cards/collection")
            request.allowsExpensiveNetworkAccess = allowExpensive
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["identifiers": batch.map { ["id": $0] }])
            guard let data = try await send(request) else { throw CatalogError.unavailable }
            let page = try Self.decode(Page.self, from: data)
            guard page.object == "list", !page.hasMore else { throw CatalogError.malformed }

            // Every requested ID must be returned or explicitly identified as missing, exactly once.
            var outstanding = Set(batch)
            var byID: [UUID: ScryfallCard] = [:]
            for card in page.data {
                try card.validate()
                guard outstanding.remove(card.id) != nil else { throw CatalogError.malformed }
                byID[card.id] = card
            }
            for missing in page.notFound ?? [] {
                guard outstanding.remove(missing.id) != nil else { throw CatalogError.malformed }
            }
            guard outstanding.isEmpty else { throw CatalogError.malformed }
            output += batch.compactMap { byID[$0] }
        }
        return output
    }

    private func lookup(_ request: URLRequest) async throws -> ScryfallCard? {
        guard let data = try await send(request) else { return nil }
        let card = try Self.decode(ScryfallCard.self, from: data)
        try card.validate()
        return card
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw CatalogError.malformed
        }
    }

    private static let userAgent = "Bowerkeep/0.1 (iOS; personal collection manager)"

    private static func request(path: String, query: [URLQueryItem]? = nil) throws -> URLRequest {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.scryfall.com"
        parts.path = path
        parts.queryItems = query
        // Form-style query parsers interpret an unescaped plus as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw CatalogError.invalidQuery }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data? {
        // Hold the slot across suspension. Other actor calls can arrive while the clock or network waits.
        if busy {
            await withCheckedContinuation { pending.append($0) }
        }
        busy = true
        defer {
            if pending.isEmpty {
                busy = false
            } else {
                pending.removeFirst().resume()
            }
        }

        try Task.checkCancellation()
        let now = await clock.now
        guard now >= blockedUntil else { throw CatalogError.throttled }
        if now < nextRequest { try await clock.sleep(for: nextRequest - now) }
        try Task.checkCancellation()
        nextRequest = await clock.now + .milliseconds(150)
        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw CatalogError.unavailable
        }
        // A rate limit applies to the entire client even when this caller no longer needs the result.
        if response.status == 429 {
            blockedUntil = await clock.now + .seconds(max(1, response.retryAfter ?? 60))
        }
        try Task.checkCancellation()
        switch response.status {
        case 200: return response.body
        case 404: return nil
        case 429: throw CatalogError.throttled
        default: throw CatalogError.unavailable
        }
    }
}

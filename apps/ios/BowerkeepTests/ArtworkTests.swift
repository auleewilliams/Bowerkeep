import Foundation
import Testing
import UIKit
@testable import Bowerkeep

@Suite(.timeLimit(.minutes(2)))
@MainActor
struct ArtworkTests {
    private func card(_ id: UUID, url: URL?) -> CardPrinting {
        CardPrinting(
            id: id, oracleID: nil, name: "Frost Field", setCode: "TST", setName: "Test Edition",
            collectorNumber: "241", language: "en", typeLine: "Snow Land", finishes: [.nonfoil], imageURL: url
        )
    }

    private func syntheticPixels() -> Data {
        let size = CGSize(width: 2, height: 2)
        return UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    @Test func aDownloadedPrintingRemainsAvailableOfflineAfterReopening() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let url = try #require(URL(string: "https://cards.scryfall.io/normal/front/a/b/\(id).jpg?1"))
        let printing = card(id, url: url)
        let pixels = syntheticPixels()
        let stub = CatalogStub([HTTPResponse(status: 200, body: pixels, retryAfter: nil)])
        let cache: any ArtworkProviding = CatalogArtworkCache(directory: root, transport: stub)
        let first = await cache.artwork(for: printing)
        let second = await cache.artwork(for: printing)
        #expect(first == pixels)
        #expect(second == pixels)
        let requests = await stub.requests
        #expect(requests.map(\.url) == [url])
        #expect(requests.first?.httpBody == nil)
        #expect(requests.first?.httpMethod == "GET")

        let unavailable = CatalogStub()
        let reopened = CatalogArtworkCache(directory: root, transport: unavailable)
        let cached = await reopened.artwork(for: printing)
        #expect(cached == pixels)
        let offlineRequests = await unavailable.requests
        #expect(offlineRequests.isEmpty)
        let changed = card(id, url: URL(string: "https://cards.scryfall.io/normal/front/a/b/\(id).jpg?2"))
        let replacement = await reopened.artwork(for: changed)
        #expect(replacement == nil)
        let other = card(UUID(), url: URL(string: "https://cards.scryfall.io/normal/front/f/f/another.jpg"))
        let otherArtwork = await reopened.artwork(for: other)
        #expect(otherArtwork == nil)
    }

    @Test func simultaneousRequestsForTheSamePrintingShareOneDownload() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let printing = card(UUID(), url: URL(string: "https://cards.scryfall.io/front.jpg"))
        let pixels = syntheticPixels()
        let stub = CatalogStub([HTTPResponse(status: 200, body: pixels, retryAfter: nil)])
        let cache = CatalogArtworkCache(directory: root, transport: stub)
        async let first = cache.artwork(for: printing)
        async let second = cache.artwork(for: printing)
        let pair = await [first, second]
        #expect(pair == [pixels, pixels])
        let requests = await stub.requests
        #expect(requests.count == 1)
    }

    @Test func responsesAreValidatedBeforeCachingAndDamagedCacheFilesAreReplaced() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let printing = card(UUID(), url: URL(string: "https://cards.scryfall.io/front.jpg"))
        let pixels = syntheticPixels()
        let valid = HTTPResponse(status: 200, body: pixels, retryAfter: nil)
        let stub = CatalogStub([
            HTTPResponse(status: 404, body: pixels, retryAfter: nil),
            CatalogStub.reply("<html>Not artwork</html>"), valid, valid
        ])
        let cache = CatalogArtworkCache(directory: root, transport: stub)
        let missing = await cache.artwork(for: printing)
        let invalid = await cache.artwork(for: printing)
        #expect(missing == nil)
        #expect(invalid == nil)
        let downloaded = await cache.artwork(for: printing)
        #expect(downloaded == pixels)
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        try Data("corrupt".utf8).write(to: file)
        let reopened = CatalogArtworkCache(directory: root, transport: stub)
        let repaired = await reopened.artwork(for: printing)
        #expect(repaired == pixels)
        #expect(try Data(contentsOf: file) == pixels)
        let requests = await stub.requests
        #expect(requests.count == 4)
    }

    @Test func missingOrUntrustedCatalogueLinksCannotReadLocalFilesOrReachOtherServices() async {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stub = CatalogStub()
        let cache = CatalogArtworkCache(directory: root, transport: stub)
        let links: [String?] = [
            nil, "file:///tmp/fixture.jpg", "http://cards.scryfall.io/front.jpg",
            "https://cards.scryfall.io.example.invalid/a.jpg", "https://example.invalid/a.jpg",
            "https://someone@cards.scryfall.io/a.jpg", "https://cards.scryfall.io:4000/a.jpg",
            "https://cards.scryfall.io/"
        ]
        for raw in links {
            let result = await cache.artwork(for: card(UUID(), url: raw.flatMap { URL(string: $0) }))
            #expect(result == nil)
        }
        let requests = await stub.requests
        #expect(requests.isEmpty)
    }
}

/// Suspends only the artwork request. The timeout is a failure guard, not the
/// synchronization between the reader, cancellation and the scripted response.
private actor HeldArtwork: HTTPTransport {
    private let pixels: Data
    private let started = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()
    private let finished = AsyncStream<Void>.makeStream()
    private(set) var count = 0
    private(set) var wasCancelled = false
    private(set) var timedOut = false

    init(_ pixels: Data) { self.pixels = pixels }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        count += 1
        started.continuation.finish()
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            timedOut = true
            released.continuation.finish()
        }
        defer {
            timeout.cancel()
            finished.continuation.finish()
        }
        for await _ in released.stream {}
        wasCancelled = Task.isCancelled
        try Task.checkCancellation()
        return HTTPResponse(status: 200, body: pixels, retryAfter: nil)
    }

    func waitForStart() async { for await _ in started.stream {} }
    func waitForCompletion() async { for await _ in finished.stream {} }
    func finish() { released.continuation.finish() }
}

private extension CatalogArtworkCache {
    /// Enqueue cancellation on this same actor. The second read joins the
    /// download synchronously before it suspends to wait for the response.
    func join(_ printing: CardPrinting, thenCancel first: Task<Data?, Never>) async -> Data? {
        Task { cancelReader(first) }
        return await artwork(for: printing)
    }

    private func cancelReader(_ task: Task<Data?, Never>) { task.cancel() }
}

extension ArtworkTests {
    @Test func leavingTheLastArtworkViewCancelsTheSharedNetworkRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let printing = card(UUID(), url: URL(string: "https://cards.scryfall.io/front.jpg"))
        let stub = HeldArtwork(syntheticPixels())
        let cache = CatalogArtworkCache(directory: root, transport: stub)
        let viewer = Task { await cache.artwork(for: printing) }
        await stub.waitForStart()
        viewer.cancel()
        let abandoned = await viewer.value
        await stub.waitForCompletion()
        let cancelled = await stub.wasCancelled
        let timedOut = await stub.timedOut
        #expect(abandoned == nil)
        #expect(cancelled)
        #expect(!timedOut)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func leavingOneArtworkViewCannotCancelAnotherReadersDownload() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let printing = card(UUID(), url: URL(string: "https://cards.scryfall.io/front.jpg"))
        let pixels = syntheticPixels()
        let stub = HeldArtwork(pixels)
        let cache = CatalogArtworkCache(directory: root, transport: stub)
        let first = Task { await cache.artwork(for: printing) }
        await stub.waitForStart()
        let remaining = Task { await cache.join(printing, thenCancel: first) }
        let abandoned = await first.value
        await stub.finish()
        let kept = await remaining.value
        let count = await stub.count
        let cancelled = await stub.wasCancelled
        let timedOut = await stub.timedOut
        #expect(abandoned == nil)
        #expect(kept == pixels)
        #expect(count == 1)
        #expect(!cancelled)
        #expect(!timedOut)
    }
}

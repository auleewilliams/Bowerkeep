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

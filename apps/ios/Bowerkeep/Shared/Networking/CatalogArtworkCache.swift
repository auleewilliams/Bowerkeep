import CryptoKit
import Foundation
import ImageIO

/// A cache of public catalogue artwork only. An updated URL for the same printing is a new asset.
actor CatalogArtworkCache: ArtworkProviding {
    private let directory: URL
    private let client: ScryfallClient
    private var pending: [URL: Task<Data?, Never>] = [:]

    init(directory: URL, client: ScryfallClient) {
        self.directory = directory
        self.client = client
    }

    init(directory: URL, transport: any HTTPTransport) {
        self.init(directory: directory, client: ScryfallClient(transport: transport))
    }

    func artwork(for printing: CardPrinting) async -> Data? {
        guard let url = printing.imageURL, ScryfallCard.Images.accepts(url) else { return nil }
        let key = Data((printing.id.uuidString + "\n" + url.absoluteString).utf8)
        let name = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        let file = directory.appending(path: name)
        if let task = pending[file] { return await task.value }
        if let bytes = try? Data(contentsOf: file, options: .mappedIfSafe), Self.valid(bytes) {
            return bytes
        }
        guard !Task.isCancelled else { return nil }

        let task = Task<Data?, Never> {
            guard let bytes = try? await client.artwork(at: url), Self.valid(bytes) else { return nil }
            // Disk pressure may prevent caching. Still show the verified response in this view.
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? bytes.write(to: file, options: .atomic)
            return bytes
        }
        pending[file] = task
        defer { pending[file] = nil }
        return await task.value
    }

    private static func valid(_ bytes: Data) -> Bool {
        guard (1...8_388_608).contains(bytes.count),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?,
              type == "public.jpeg" || type == "public.png",
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, (1...2_048).contains(width),
              let height = info[kCGImagePropertyPixelHeight] as? Int, (1...2_048).contains(height) else {
            return false
        }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(source, 0, options) != nil
            && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }
}

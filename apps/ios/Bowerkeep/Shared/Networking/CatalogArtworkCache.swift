import CryptoKit
import Foundation
import ImageIO

/// A cache of public catalogue artwork only. An updated URL for the same printing is a new asset.
actor CatalogArtworkCache: ArtworkProviding {
    private let directory: URL
    private let client: ScryfallClient
    private struct Download {
        let id: UUID
        let task: Task<Void, Never>
        var readers: [UUID: CheckedContinuation<Data?, Never>]
    }

    private var pending: [URL: Download] = [:]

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
        guard !Task.isCancelled else { return nil }
        if pending[file] == nil, let bytes = try? Data(contentsOf: file, options: .mappedIfSafe),
           Self.valid(bytes) {
            return Task.isCancelled ? nil : bytes
        }

        let reader = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if pending[file] != nil {
                    pending[file]?.readers[reader] = continuation
                    return
                }
                let id = UUID()
                let task = Task {
                    let bytes = try? await client.artwork(at: url)
                    finish(file, download: id, bytes: bytes)
                }
                pending[file] = Download(id: id, task: task, readers: [reader: continuation])
            }
        } onCancel: {
            Task { await self.cancel(reader, for: file) }
        }
    }

    /// Keep a shared download only while at least one visible view still needs it.
    private func cancel(_ reader: UUID, for file: URL) {
        guard let waiter = pending[file]?.readers.removeValue(forKey: reader) else { return }
        if pending[file]?.readers.isEmpty == true {
            pending.removeValue(forKey: file)?.task.cancel()
        }
        waiter.resume(returning: nil)
    }

    private func finish(_ file: URL, download id: UUID, bytes: Data?) {
        // A cancelled request can return after a new reader has begun a replacement.
        guard pending[file]?.id == id, let request = pending.removeValue(forKey: file) else { return }
        var result: Data?
        if !Task.isCancelled, let bytes, Self.valid(bytes) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? bytes.write(to: file, options: .atomic)
            result = bytes
        }
        for reader in request.readers.values { reader.resume(returning: result) }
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

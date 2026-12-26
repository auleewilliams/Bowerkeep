import CryptoKit
import Darwin
import Foundation
import GRDB
import Synchronization

enum BackupCheckpoint: Sendable {
    case writingExport, writingRollback, beforeInstall, afterInstall, afterReopen
}

struct PendingImport: Sendable {
    let inspection: BackupInspection
    let contents: BackupContents
    let digest: Data
}

/// Every file involved in replacement lives on the same volume as the private database.
struct BackupFiles: Sendable {
    let live: URL
    var exportDirectory: URL = FileManager.default.temporaryDirectory

    private var staging: URL { live.appendingPathExtension("restore-stage") }
    var candidate: URL { staging.appending(path: "candidate.sqlite") }
    var current: URL { staging.appending(path: "current.sqlite") }
    private var pending: URL { live.appendingPathExtension("restore-pending") }
    private var rollback: URL { live.appendingPathExtension("rollback") }
    private static let sidecarSuffixes = ["-wal", "-shm", "-journal"]

    func removeStaging() {
        try? FileManager.default.removeItem(at: staging)
    }

    func stage(_ source: URL) throws -> PendingImport {
        guard source.isFileURL, source.pathExtension.lowercased() == "bowerkeep" else {
            throw InventoryError.unsupportedSchema
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        var directory = staging
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)

        // Never open a document provider's original with SQLite. Only the private
        // snapshot shown in the confirmation may be migrated and eventually installed.
        try copyDocument(source)
        try Self.requireRegularFile(candidate)
        // Files can supply a read-only document. Only its private copy is ours to edit.
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: candidate.path)
        let sourceContents = try BackupContents.read(candidate, importingAt: .now)
        let migrated: BackupContents
        if sourceContents.version < AppDatabase.migrations.migrations.count {
            let queue = try DatabaseQueue(path: candidate.path)
            defer { try? queue.close() }
            try AppDatabase.migrations.migrate(queue)
            migrated = try BackupContents.verify(queue)
            guard migrated.copies == sourceContents.copies, migrated.decks == sourceContents.decks,
                  migrated.deviceID == sourceContents.deviceID else { throw InventoryError.invalidRecord }
        } else {
            migrated = sourceContents
        }
        let inspection = BackupInspection(
            id: UUID(), schemaVersion: sourceContents.version,
            copies: sourceContents.copies, decks: sourceContents.decks
        )
        return try PendingImport(inspection: inspection, contents: migrated, digest: Self.digest(of: candidate))
    }

    // The coordinator captures its accessor. Keep the noncopyable mutex on
    // one shared object so the caller can retrieve any copy failure afterwards.
    private final class DocumentCopy: Sendable {
        let failure = Mutex<(any Error)?>(nil)
    }

    private func copyDocument(_ source: URL) throws {
        // Reject a link even if the file coordinator would resolve its target.
        guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw InventoryError.invalidRecord
        }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        let copy = DocumentCopy()
        let target = candidate
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            do {
                try Self.requireRegularFile(url)
                try FileManager.default.copyItem(at: url, to: target)
            } catch {
                copy.failure.withLock { $0 = error }
            }
        }
        if let coordinationError { throw coordinationError }
        if let error = copy.failure.withLock({ $0 }) { throw error }
    }

    private static func requireRegularFile(_ url: URL, allowEmpty: Bool = false) throws {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true,
              let size = properties.fileSize, allowEmpty || size > 0 else { throw InventoryError.invalidRecord }
    }

    static func digest(of file: URL) throws -> Data {
        try requireRegularFile(file)
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        return Data(SHA256.hash(data: bytes))
    }

    /// Called only with closed writers. Never move a single file out from under a live journal.
    func install() throws {
        try Self.requireStandalone(live)
        try Self.requireStandalone(candidate)
        try Self.requireStandalone(current)
        try Self.move(current, to: pending)
        try Self.move(candidate, to: live)
    }

    /// A single rename retains the previous collection and clears the recovery signal.
    func confirm() throws {
        try Self.move(pending, to: rollback)
    }

    /// Runs before ordinary launch as well as on a failed install. Until confirmation
    /// the pending file is the verified, pre-restore database, even after process death.
    func recoverIfNeeded() throws {
        guard FileManager.default.fileExists(atPath: pending.path) else { return }
        try Self.requireStandalone(pending)
        _ = try BackupContents.read(pending)
        // install() required a standalone original and closed writers. Sidecars
        // created since then belong to the unconfirmed replacement. Never let
        // SQLite replay one of those journals against the recovered collection.
        let manager = FileManager.default
        for suffix in Self.sidecarSuffixes {
            let file = URL(fileURLWithPath: live.path + suffix)
            guard manager.fileExists(atPath: file.path) else { continue }
            try Self.requireRegularFile(file, allowEmpty: true)
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            try Self.move(file, to: staging.appending(path: "interrupted" + suffix))
        }
        // A second interruption leaves pending intact until this final rename.
        try Self.requireNoSidecars(live)
        try Self.move(pending, to: live)
    }

    private static func requireStandalone(_ file: URL) throws {
        try requireRegularFile(file)
        try requireNoSidecars(file)
    }

    private static func requireNoSidecars(_ file: URL) throws {
        for suffix in sidecarSuffixes {
            guard !FileManager.default.fileExists(atPath: file.path + suffix) else {
                throw InventoryError.invalidRecord
            }
        }
    }

    /// Darwin rename replaces the destination atomically without an unlink window.
    private static func move(_ file: URL, to destination: URL) throws {
        guard Darwin.rename(file.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

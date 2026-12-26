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
    private var verification: URL { staging.appending(path: "rollback.sha256") }
    private var rollback: URL { live.appendingPathExtension("rollback") }
    private static let sidecarSuffixes = ["-wal", "-shm", "-journal"]

    // With a saved digest, either snapshot signals an unconfirmed install.
    // A pending file by itself is also a recovery signal from an earlier version.
    private var needsRecovery: Bool {
        let manager = FileManager.default
        return manager.fileExists(atPath: pending.path)
            || (manager.fileExists(atPath: verification.path) && manager.fileExists(atPath: current.path))
    }

    func removeStaging() {
        guard !needsRecovery else { return }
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
    func install(rollbackDigest: Data) throws {
        try Self.requireStandalone(live)
        try Self.requireStandalone(candidate)
        try Self.requireStandalone(current)
        try Self.requireNoSidecars(pending)
        // Finish the independent copy before publishing either recovery signal.
        // A partial copy or lack of space leaves the original file in place.
        let spare = staging.appending(path: "spare.sqlite")
        try FileManager.default.copyItem(at: current, to: spare)
        guard try Self.digest(of: spare) == rollbackDigest else { throw InventoryError.invalidRecord }
        try rollbackDigest.write(to: verification, options: .atomic)
        try Self.move(spare, to: pending)
        try Self.move(candidate, to: live)
    }

    /// Removing the extra copy still leaves current as a recovery signal.
    /// Renaming current is the single commit point.
    func confirm(rollbackDigest: Data) throws {
        try Self.requireStandalone(current)
        try Self.requireStandalone(pending)
        guard try Data(contentsOf: verification) == rollbackDigest,
              try Self.digest(of: current) == rollbackDigest,
              try Self.digest(of: pending) == rollbackDigest else { throw InventoryError.invalidRecord }
        try FileManager.default.removeItem(at: pending)
        try Self.move(current, to: rollback)
    }

    // The file starts empty. Its identity must survive the SQLite backup
    // even if a different, valid database later appears at the same path.
    static func fileNumber(of file: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard let number = attributes[.systemFileNumber] as? NSNumber else {
            throw InventoryError.invalidRecord
        }
        return number.uint64Value
    }

    static func standaloneDigest(of file: URL) throws -> Data {
        try requireNoSidecars(file)
        return try digest(of: file)
    }

    private func verifiedRecoverySource() throws -> URL {
        let manager = FileManager.default
        let expected: Data?
        if manager.fileExists(atPath: verification.path) {
            try Self.requireRegularFile(verification, allowEmpty: true)
            expected = try Data(contentsOf: verification)
        } else if manager.fileExists(atPath: current.path) {
            expected = nil
        } else {
            // Earlier installs published just the pending file.
            try Self.requireStandalone(pending)
            _ = try BackupContents.read(pending)
            return pending
        }

        // A valid checksum on the main SQLite file says nothing about a
        // journal next to it. Check each copy independently before opening it.
        let first = try? Self.standaloneDigest(of: current)
        if let expected, first == expected {
            _ = try BackupContents.read(current)
            return current
        }
        let second = try? Self.standaloneDigest(of: pending)
        if let expected, second == expected {
            _ = try BackupContents.read(pending)
            return pending
        }

        // Repair lost verification data only when both intact snapshots agree.
        // Publish the repair before deleting either copy in case recovery stops.
        guard let first, first == second else { throw InventoryError.invalidRecord }
        _ = try BackupContents.read(current)
        _ = try BackupContents.read(pending)
        try first.write(to: verification, options: .atomic)
        return current
    }

    /// Runs before ordinary launch as well as on a failed install.
    func recoverIfNeeded() throws {
        guard needsRecovery else { return }
        let source = try verifiedRecoverySource()
        let unused = source == current ? pending : current
        if FileManager.default.fileExists(atPath: unused.path) {
            try Self.requireRegularFile(unused, allowEmpty: true)
            try FileManager.default.removeItem(at: unused)
        }
        try quarantineSidecars(of: unused, prefix: "discarded")
        // install() required a standalone original and closed writers. Sidecars
        // created since then belong to the unconfirmed replacement. Never let
        // SQLite replay one of those journals against the recovered collection.
        try quarantineSidecars(of: live, prefix: "interrupted")
        // A second interruption leaves the recovery source intact until this final rename.
        try Self.requireNoSidecars(live)
        try Self.move(source, to: live)
    }

    private func quarantineSidecars(of database: URL, prefix: String) throws {
        let manager = FileManager.default
        for suffix in Self.sidecarSuffixes {
            let file = URL(fileURLWithPath: database.path + suffix)
            guard manager.fileExists(atPath: file.path) else { continue }
            try Self.requireRegularFile(file, allowEmpty: true)
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            try Self.move(file, to: staging.appending(path: prefix + suffix))
        }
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

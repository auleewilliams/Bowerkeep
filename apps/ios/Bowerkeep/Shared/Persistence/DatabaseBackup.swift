import Foundation
import GRDB

extension AppDatabase: BackupService {
    func createBackup() throws -> URL {
        let directory = backupFiles?.exportDirectory ?? FileManager.default.temporaryDirectory
        let output = directory.appending(path: "Bowerkeep-\(UUID().uuidString).bowerkeep")
        do {
            let snapshot = try writeSnapshot(to: output, phase: .writingExport)
            let receipt = BackupReceipt(createdAt: .now, copies: snapshot.contents.copies)
            preparedExports[output] = (collectionGeneration, receipt)
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    func finishSharing(_ url: URL, completed: Bool) throws -> BackupReceipt? {
        // Each system share owns one temporary document. A callback after
        // restore can release its file but cannot change the imported settings.
        guard let export = preparedExports.removeValue(forKey: url) else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        guard completed, export.generation == collectionGeneration else { return nil }
        let value = String(decoding: try JSONEncoder().encode(export.receipt), as: UTF8.self)
        try store.write { db in
            try db.execute(sql: """
                INSERT INTO settings (key, value) VALUES ('lastBackup', ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """, arguments: [value])
        }
        return export.receipt
    }

    func lastBackup() throws -> BackupReceipt? {
        try store.read { db in try Self.backupReceipt(in: db) }
    }

    static func backupReceipt(in db: Database) throws -> BackupReceipt? {
        guard let value = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'lastBackup'")
        else { return nil }
        let receipt = try JSONDecoder().decode(BackupReceipt.self, from: Data(value.utf8))
        guard receipt.copies >= 0 else { throw InventoryError.invalidRecord }
        return receipt
    }

    func inspect(_ url: URL) throws -> BackupInspection {
        guard let files = backupFiles else { throw InventoryError.invalidLocation }
        pendingImport = nil
        files.removeStaging()
        do {
            try Task.checkCancellation()
            let snapshot = try files.stage(url)
            try Task.checkCancellation()
            pendingImport = snapshot
            return snapshot.inspection
        } catch {
            files.removeStaging()
            throw error
        }
    }

    func discardInspection(_ inspection: BackupInspection) {
        guard pendingImport?.inspection == inspection else { return }
        pendingImport = nil
        backupFiles?.removeStaging()
    }

    /// This entire operation is synchronous on the database actor. No other
    /// repository operation can run between the rollback snapshot and the swap.
    func restore(_ inspection: BackupInspection) throws {
        guard let files = backupFiles, let snapshot = pendingImport,
              snapshot.inspection == inspection else { throw InventoryError.invalidRecord }
        defer { discardInspection(inspection) }
        try Task.checkCancellation()
        guard try BackupFiles.digest(of: files.candidate) == snapshot.digest,
              try BackupContents.read(files.candidate, importingAt: .now) == snapshot.contents else {
            throw InventoryError.invalidRecord
        }
        let rollbackDigest = try writeSnapshot(to: files.current, phase: .writingRollback).digest
        try backupCheckpoint(.beforeInstall)
        // Even a structurally valid rollback could have lost an edit. Keep the
        // original writer open unless both private files are exactly as verified.
        guard try BackupFiles.digest(of: files.candidate) == snapshot.digest,
              (try? BackupFiles.digest(of: files.current)) == rollbackDigest else {
            throw InventoryError.invalidRecord
        }
        try Task.checkCancellation()
        try store.close()
        do {
            try files.install(rollbackDigest: rollbackDigest)
            try backupCheckpoint(.afterInstall)
            let replacement = try DatabaseQueue(path: files.live.path)
            do {
                try backupCheckpoint(.afterReopen)
                let contents = try BackupContents.verify(replacement)
                // SQLite can fall back to a read-only connection. Exercise the writer
                // without changing a single row before committing the replacement.
                try replacement.write { db in
                    try db.execute(sql: "UPDATE settings SET value = value WHERE 0")
                }
                guard contents == snapshot.contents,
                      try BackupFiles.digest(of: files.live) == snapshot.digest else {
                    throw InventoryError.invalidRecord
                }
                try Task.checkCancellation()
                try files.confirm(rollbackDigest: rollbackDigest)
                useReopenedStore(replacement, deviceID: contents.deviceID)
                collectionGeneration = UUID()
            } catch {
                try replacement.close()
                throw error
            }
        } catch {
            // Recovery deliberately ignores cancellation. Leave an intact pending
            // rollback for the next launch if the filesystem itself is unavailable.
            try files.recoverIfNeeded()
            let original = try DatabaseQueue(path: files.live.path)
            useReopenedStore(original, deviceID: deviceID)
            throw error
        }
    }

    private func writeSnapshot(
        to url: URL, phase: BackupCheckpoint
    ) throws -> (contents: BackupContents, digest: Data) {
        try Task.checkCancellation()
        let output = try DatabaseQueue(path: url.path)
        let checkpoint = backupCheckpoint
        let fileNumber: UInt64
        do {
            fileNumber = try BackupFiles.fileNumber(of: url)
            try store.backup(to: output, pagesPerStep: 16) { progress in
                if !progress.isCompleted {
                    try Task.checkCancellation()
                    try checkpoint(phase)
                }
            }
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        try Task.checkCancellation()
        guard (try? BackupFiles.fileNumber(of: url)) == fileNumber else { throw InventoryError.invalidRecord }
        let digest = try BackupFiles.standaloneDigest(of: url)
        // A shared file must pass inspection on this device. A private rollback
        // must still recover the collection after a backwards clock adjustment.
        let contents = try BackupContents.read(url, importingAt: phase == .writingExport ? .now : nil)
        // GRDB ignores errors on the last page after SQLite commits. Check
        // again with the writer closed and bind publication to the verified bytes.
        try checkpoint(phase)
        try Task.checkCancellation()
        guard (try? BackupFiles.fileNumber(of: url)) == fileNumber,
              (try? BackupFiles.standaloneDigest(of: url)) == digest else { throw InventoryError.invalidRecord }
        return (contents, digest)
    }
}

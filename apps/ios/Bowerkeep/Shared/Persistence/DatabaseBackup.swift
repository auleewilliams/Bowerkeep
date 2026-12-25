import Foundation
import GRDB

extension AppDatabase: BackupService {
    func createBackup() throws -> URL {
        let directory = backupFiles?.exportDirectory ?? FileManager.default.temporaryDirectory
        let output = directory.appending(path: "Bowerkeep-\(UUID().uuidString).bowerkeep")
        do {
            try writeSnapshot(to: output, phase: .writingExport)
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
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
              try BackupContents.read(files.candidate) == snapshot.contents else {
            throw InventoryError.invalidRecord
        }
        try writeSnapshot(to: files.current, phase: .writingRollback)
        let rollbackDigest = try BackupFiles.digest(of: files.current)
        try backupCheckpoint(.beforeInstall)
        // Even a structurally valid rollback could have lost an edit. Keep the
        // original writer open unless both private files are exactly as verified.
        guard try BackupFiles.digest(of: files.candidate) == snapshot.digest,
              try BackupFiles.digest(of: files.current) == rollbackDigest else {
            throw InventoryError.invalidRecord
        }
        try Task.checkCancellation()
        try store.close()
        do {
            try files.install()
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
                try files.confirm()
                useReopenedStore(replacement, deviceID: contents.deviceID)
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

    private func writeSnapshot(to url: URL, phase: BackupCheckpoint) throws {
        try Task.checkCancellation()
        let output = try DatabaseQueue(path: url.path)
        defer { try? output.close() }
        let checkpoint = backupCheckpoint
        try store.backup(to: output, pagesPerStep: 16) { progress in
            if !progress.isCompleted {
                try Task.checkCancellation()
                try checkpoint(phase)
            }
        }
        // SQLite has already committed on the last page, where GRDB ignores
        // progress callback errors. Check again before publishing even a small file.
        try checkpoint(phase)
        try Task.checkCancellation()
        _ = try BackupContents.verify(output)
        try Task.checkCancellation()
    }
}

import Foundation
import Observation

/// A prepared document and a confirmed restore are separate, one-use operations.
@MainActor @Observable
final class BackupModel {
    enum Notice: Equatable {
        case exportFailed, receiptUnavailable, invalidBackup, restoreFailed, restored
    }

    private let service: any BackupService
    private(set) var busy = false
    private(set) var lastBackup: BackupReceipt?
    private(set) var exportURL: URL?
    private(set) var inspection: BackupInspection?
    private(set) var notice: Notice?

    init(service: any BackupService) {
        self.service = service
    }

    func load() async {
        guard !busy, exportURL == nil, inspection == nil else { return }
        busy = true
        defer { busy = false }
        do {
            lastBackup = try await service.lastBackup()
        } catch {
            lastBackup = nil
            notice = .receiptUnavailable
        }
    }

    func create() async {
        guard !busy, exportURL == nil, inspection == nil else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            let file = try await service.createBackup()
            if Task.isCancelled {
                _ = try? await service.finishSharing(file, completed: false)
                return
            }
            exportURL = file
        } catch is CancellationError {
            return
        } catch {
            notice = .exportFailed
        }
    }

    func finishSharing(_ url: URL, completed: Bool) async {
        guard !busy, exportURL == url else { return }
        busy = true
        exportURL = nil
        defer { busy = false }
        do {
            if let receipt = try await service.finishSharing(url, completed: completed) {
                lastBackup = receipt
            }
        } catch {
            notice = .receiptUnavailable
        }
    }

    func importFailed() {
        guard !busy, exportURL == nil, inspection == nil else { return }
        notice = .invalidBackup
    }

    func inspect(_ url: URL) async {
        guard !busy, exportURL == nil else { return }
        busy = true
        inspection = nil
        notice = nil
        defer { busy = false }
        do {
            let report = try await service.inspect(url)
            if Task.isCancelled {
                await service.discardInspection(report)
                return
            }
            inspection = report
        } catch is CancellationError {
            return
        } catch {
            notice = .invalidBackup
        }
    }

    func cancel(_ report: BackupInspection) async {
        guard !busy, inspection == report else { return }
        busy = true
        inspection = nil
        defer { busy = false }
        await service.discardInspection(report)
    }

    func confirm(_ report: BackupInspection) async -> Bool {
        guard !busy, inspection == report else { return false }
        busy = true
        inspection = nil
        defer { busy = false }
        do {
            try await service.restore(report)
        } catch {
            notice = .restoreFailed
            return false
        }
        // A receipt belongs to the imported collection. A subsequent failure
        // reading this optional setting cannot turn a committed restore into a failure.
        lastBackup = try? await service.lastBackup()
        notice = .restored
        return true
    }
}

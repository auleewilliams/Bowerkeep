import Foundation
import Observation

/// Opening the same URL again may refer to different file contents.
struct BackupDocument: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

/// A prepared document and a confirmed restore are separate, one-use operations.
@MainActor @Observable
final class BackupModel {
    enum Notice: Equatable {
        case exportFailed, receiptUnavailable, invalidBackup, restoreFailed, restored
    }

    private let service: any BackupService
    private(set) var busy = false
    private(set) var inspecting = false
    private var nextDocument: URL?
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
        await readReceipt()
    }

    private func readReceipt() async {
        do {
            lastBackup = try await service.lastBackup()
            if notice == .receiptUnavailable { notice = nil }
        } catch {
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
        if inspecting {
            nextDocument = url
            return
        }
        guard !busy, exportURL == nil else { return }
        busy = true
        inspecting = true
        defer {
            inspecting = false
            busy = false
        }
        let previous = inspection
        inspection = nil
        notice = nil
        if let previous { await service.discardInspection(previous) }
        // Opening from Files can arrive before the first visit to Settings.
        await readReceipt()

        var candidate: URL? = url
        while let current = candidate {
            do {
                let report = try await service.inspect(current)
                if Task.isCancelled || nextDocument != nil {
                    await service.discardInspection(report)
                } else {
                    inspection = report
                }
            } catch is CancellationError {
                // Cancellation leaves the current collection untouched.
            } catch {
                if nextDocument == nil, !Task.isCancelled { notice = .invalidBackup }
            }
            candidate = nextDocument
            nextDocument = nil
        }
    }

    func cancel(_ report: BackupInspection) async {
        guard !busy, inspection == report else { return }
        busy = true
        inspection = nil
        defer { busy = false }
        await service.discardInspection(report)
    }

    func confirm(
        _ report: BackupInspection, didRestore: @MainActor () async -> Void = {}
    ) async -> Bool {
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
        // Keep actions locked while the new tabs load the restored settings.
        await didRestore()
        notice = .restored
        return true
    }
}

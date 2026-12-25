import Foundation
import Observation

/// Display the whole printing, with one physical copy selected for each revision-checked action.
@MainActor @Observable
final class CopyDetailModel {
    enum Notice: Equatable {
        case changed, failed, reload

        var message: String {
            switch self {
            case .changed: "The copy or its location changed. Check the current details before trying again."
            case .failed: "Couldn’t save the change. Check the finish and destination."
            case .reload: "Couldn’t read the current copies. Reload to check the result."
            }
        }
    }

    let collection: CollectionModel
    private(set) var printing: CardPrinting
    private var previewGroup: InventoryGroup.ID
    private var actionGroup: InventoryGroup.ID
    private var selectionID: UUID?
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?
    private(set) var copies: [OwnedCardCopy] = []
    private(set) var selected: OwnedCardCopy?
    private(set) var busy = false
    private(set) var notice: Notice?

    init(collection: CollectionModel, group: InventoryGroup) {
        self.collection = collection
        printing = group.printing
        previewGroup = group.id
        actionGroup = group.id
    }

    /// Another copy may still be shown for reference after deletion. Editing
    /// across groups requires an explicit tap on a remaining physical copy.
    var actionTarget: OwnedCardCopy? {
        guard let selected, selected.id == selectionID else { return nil }
        return selected
    }

    var canUndoMove: Bool {
        guard let actionTarget else { return false }
        return collection.canUndoMove(for: actionTarget)
    }

    func load() async {
        guard !busy else { return }
        collection.visibleDetail = self
        notice = nil
        await refreshAfterExternalChange()
    }

    func close() {
        guard collection.visibleDetail === self else { return }
        collection.visibleDetail = nil
        collection.dismissUndo(for: actionTarget)
    }

    func refreshAfterExternalChange() async {
        guard !busy else { return }
        busy = true
        let request = Task {
            await refresh()
            busy = false
            pendingRefresh = nil
        }
        pendingRefresh = request
        await request.value
    }

    func select(_ id: UUID) {
        guard !busy, id != selectionID, let copy = copies.first(where: { $0.id == id }) else { return }
        collection.dismissUndo(for: actionTarget)
        selected = copy
        selectionID = id
        previewGroup = copy.groupID
        actionGroup = copy.groupID
        notice = nil
    }

    func edit(finish: CardFinish, condition: CardCondition, matching copy: OwnedCardCopy? = nil) async {
        await change(matching: copy) { copy in
            try await collection.edit(copy, finish: finish, condition: condition)
        }
    }

    func move(to location: InventoryLocation, matching copy: OwnedCardCopy? = nil) async {
        await change(matching: copy) { copy in
            try await collection.move(copy, to: location)
        }
    }

    func undoMove() async {
        guard canUndoMove else { return }
        await change { _ in try await collection.undoMove() }
    }

    func delete(matching copy: OwnedCardCopy? = nil) async {
        await change(matching: copy) { copy in
            try await collection.delete(copy)
            return nil
        }
    }

    private func change(
        matching expected: OwnedCardCopy? = nil,
        _ operation: @MainActor (OwnedCardCopy) async throws -> OwnedCardCopy?
    ) async {
        // An already presented sheet can finish during a read triggered by
        // another screen. Validate its exact copy again after the read settles.
        if let expected {
            while let pendingRefresh { await pendingRefresh.value }
            guard actionTarget == expected else {
                if notice != .reload { notice = .changed }
                return
            }
        }
        guard !busy, let selected = actionTarget else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            // The write is authoritative even when the next read is interrupted.
            // A reload must never rearm the group the user just left.
            if let committed = try await operation(selected) {
                actionGroup = committed.groupID
            }
        } catch InventoryError.staleCopy, InventoryError.missingCopy {
            collection.dismissUndo(for: selected)
            notice = .changed
        } catch InventoryError.invalidLocation {
            // A rejected move leaves the last successful move intact.
            // Undo itself checks whether its original destination still exists.
            notice = .changed
        } catch {
            notice = .failed
        }
        await refresh()
    }

    private func refresh() async {
        do {
            let snapshot = try await collection.detail(of: printing.id)
            if notice == .reload { notice = nil }
            if let latest = snapshot.printing { printing = latest }
            let current = snapshot.copies
            let matched = current.first { $0.id == selectionID }
            if let matched { actionGroup = matched.groupID }
            let target = matched ?? current.first { $0.groupID == actionGroup }
            // Returning to the original group for display cannot silently arm a
            // different copy if the last copy in its updated group disappeared.
            selected = target ?? current.first { $0.groupID == previewGroup }
            if selected == nil, selectionID == nil { notice = .changed }
            copies = current
            selectionID = target?.id
        } catch {
            // A write may already have committed. A retry reads the selection without replaying the action.
            copies = []
            selected = nil
            notice = .reload
        }
    }
}

private extension OwnedCardCopy {
    var groupID: InventoryGroup.ID {
        InventoryGroup.ID(
            printingID: printingID, finish: finish, condition: condition,
            location: location, isCommander: isCommander
        )
    }
}

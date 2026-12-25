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
    let printing: CardPrinting
    private var selectionGroup: InventoryGroup.ID
    private var selectionID: UUID?
    private(set) var copies: [OwnedCardCopy] = []
    private(set) var selected: OwnedCardCopy?
    private(set) var busy = false
    private(set) var notice: Notice?

    init(collection: CollectionModel, group: InventoryGroup) {
        self.collection = collection
        printing = group.printing
        selectionGroup = group.id
    }

    var canUndoMove: Bool {
        guard let selected else { return false }
        return collection.canUndoMove(for: selected)
    }

    func load() async {
        guard !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        await refresh()
    }

    func select(_ id: UUID) {
        guard !busy, id != selectionID, let copy = copies.first(where: { $0.id == id }) else { return }
        collection.dismissUndo()
        selected = copy
        selectionID = id
        selectionGroup = InventoryGroup.ID(
            printingID: copy.printingID, finish: copy.finish, condition: copy.condition,
            location: copy.location, isCommander: copy.isCommander
        )
        notice = nil
    }

    func edit(finish: CardFinish, condition: CardCondition) async {
        await change { copy in
            _ = try await collection.edit(copy, finish: finish, condition: condition)
        }
    }

    func move(to location: InventoryLocation) async {
        await change { copy in
            _ = try await collection.move(copy, to: location)
        }
    }

    func undoMove() async {
        guard canUndoMove else { return }
        await change { _ in try await collection.undoMove() }
    }

    func delete() async {
        await change { copy in try await collection.delete(copy) }
    }

    private func change(_ operation: @MainActor (OwnedCardCopy) async throws -> Void) async {
        guard !busy, let selected else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            try await operation(selected)
        } catch InventoryError.staleCopy, InventoryError.missingCopy, InventoryError.invalidLocation {
            collection.dismissUndo()
            notice = .changed
        } catch {
            notice = .failed
            return
        }
        await refresh()
    }

    private func refresh() async {
        do {
            let current = try await collection.copies(of: printing.id)
            let choice = current.first { $0.id == selectionID } ?? current.first {
                $0.location == selectionGroup.location && $0.condition == selectionGroup.condition
                    && $0.finish == selectionGroup.finish && $0.isCommander == selectionGroup.isCommander
            }
            // A filtered group may disappear between the list read and a tap.
            // Never arm actions for a different finish, condition or location.
            if choice == nil, selectionID == nil {
                notice = .changed
            }
            copies = current
            selected = choice
            selectionID = choice?.id
        } catch {
            // A write may already have committed. A retry reads the selection without replaying the action.
            copies = []
            selected = nil
            notice = .reload
        }
    }
}

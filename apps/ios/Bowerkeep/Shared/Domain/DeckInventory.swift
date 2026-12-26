import Foundation

struct DeckCard: Identifiable, Hashable, Sendable {
    let copy: OwnedCardCopy
    let printing: CardPrinting

    var id: UUID { copy.id }
}

struct DeckSnapshot: Sendable {
    let decks: [Deck]
    let cards: [DeckCard]
}

enum DeckError: Error, Equatable {
    case staleDeck
    case pendingScan
    case busy
}

protocol DeckRepository: CollectionRepository {
    func deckSnapshot() async throws -> DeckSnapshot
    func renameDeck(_ deck: Deck, to name: String) async throws -> Deck
    func deleteDeck(_ deck: Deck, finishing sessionID: UUID?) async throws
}

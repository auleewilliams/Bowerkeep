# 0009 · Physical Commander decks

## Status

Accepted for [issue #10](https://github.com/auleewilliams/Bowerkeep/issues/10).

## Context

Decks and Collection both edit the same physical cards. A scan or its Undo can complete after the user opens Decks. A saved reading for later review still belongs to the original destination.

## Decision

The deck repository reads deck names, live copies and their exact printings in one SQLite snapshot. The picker includes only copies currently in Collection. A move or commander edit checks the individual copy revision. Renaming and deleting check the deck revision. The existing deletion transaction clears commander flags, returns every live resident to Collection and tombstones the deck.

Each return to Scan resolves the destination name from its saved deck ID before accepting new captures. If the deck list cannot load, Scan hides old labels and pauses for a retry. The original ID, session, condition and Undo state survive the pause. A preference read failure alone leaves the current session’s selected condition intact.

Deleting the active destination requires explicit confirmation. The transaction also ends the recorded scan session. A failed deletion preserves the active session and its Undo. Unresolved choices stay with the original session until the user deals with them in Scan. After successful deletion, the next session starts in Collection. Only the visible inventory subscribes to late writes from Scan or Collection and cached price updates.

## Consequences

Each copy contributes once to the physical count and, where priced, to the indicative AUD total. Unpriced and stale values remain visible. Count and duplicate warnings never disable an action. Duplicate names are compared across editions, ignoring case, typography and spacing. A printed Basic supertype exempts a card. This supplies two physical inventory checks without a legality engine.

The snapshot materializes each live copy while browsing Decks. A test exercises 10,000 physical copies. Collection keeps its separate grouped query.

## Alternatives considered

A separate deck membership table would introduce another location record to reconcile on every move and restore. Grouping by printing alone would lose the identity of the specific commander and copies with different finishes.

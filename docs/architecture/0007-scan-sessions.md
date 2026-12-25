# 0007 · Filing a scan exactly once

## Status

Accepted for [issue #8](https://github.com/auleewilliams/Bowerkeep/issues/8).

## Context

A live reading can change while the catalogue is still looking up the preceding card. The user needs to know which copies were saved, undo the latest addition and revisit a missing footer or finish. A decision sheet can cover the camera while the original card is still in view.

## Decision

Assign a fresh ID when each still capture starts and consume it on the first recognized callback. Cancelled stills never suppress the next card. Commit the remembered title only when the camera callback reaches the active screen. Pass its text evidence directly to a serial queue on the scan model, independently of the on-screen readout. The [exact-printing rules](0006-printing-resolution.md) apply to each reading. Stop at the first pending decision. Keep the last captured title and its live spelling across camera restarts to prevent a repeated automatic capture. For the same title, allow another capture after three steady frames agree on a complete, reliable set and collector number that differs from both the previous reliable still and its live reading. A change in focus or exposure restarts the count. If the still lacked a reliable footer, use the shutter for another copy with that title. A new typo in fast OCR can still trigger the shutter. Compare the next reliable still’s normalized title, set, number, copyright year and face with the last delivered reading before sending it to the queue. A changed year must reach the resolver. Missing required fields, uncertainty or conflicts continue to review.

The queue records whether the capture was automatic or came from the shutter. After a manual search, a review or a partial reading, the next automatic exact match may still describe the card in the guide. Suppress it if it resolves to the last confirmed printing in this session. Keep that protection after Undo so the held card cannot file itself again. Also protect the last corrected, deferred or discarded decision, even if no copy has been saved. Compare a new automatic exact match with the chosen ID and the original reading. A reliable set and collector number distinguish same-name printings. Without a reliable footer, a matching title on the same face requires the user to press the shutter. A parsed set and number below the confidence gate can also suppress a repeat of that pair, even if the title is missing or misspelled. A mismatch on this weak pair cannot override a matching title. Weak evidence cannot trigger another capture or authorize a save. A fuzzy suggestion alone never blocks a different card. Conflicting readings still go to review.

The next successful filing replaces this protection. Starting another session clears it. The camera’s separate title check survives pauses, so press the shutter for another identical physical copy even when starting a new session.

Each decision sheet captures the ID of the prompt it shows. Repeated taps cannot answer the next prompt, even when it offers the same finishes. A manual search also belongs to one prompt and one session. Its selection expires on dismissal, replacement or first use. Close the search before looking up any queued card so Undo remains reachable. A name lookup can return just one printing, so the user can explicitly request all English paper editions before choosing. An interrupted lookup leaves known options visible. A failed selection keeps the chosen printing and finish for retry. The session summary identifies any copies whose undo failed. The next card never inherits the previous card’s retry message.

If several printings share a set, number and language, show their option numbers, finishes, known years and frames and a short catalogue ID. Use the full ID in each control’s accessibility identifier. The user must choose the printing. Distinguish duplicate deck names and names that match a location filter in the picker, tally and summary. The saved destination always uses the deck ID.

A session starts with Collection or a chosen deck and a default condition. Its first saved event fixes both choices for that session. Use one SQLite transaction for the session, the event and the physical copy. The event ID doubles as the copy ID. A repeated callback cannot insert a second copy. Only a successful commit produces an addition confirmation. Undo tombstones that copy and marks its event cancelled in one transaction after checking the open session and the original copy revision. A later edit or move invalidates the undo. Undo remains available during the next lookup. It checks the ID shown when tapped, and the next save waits for any pending undo. If an insert fails, hold the reading for retry, explicit discard or later review before applying the next queued result.

Review later writes an unresolved event without a copy. Choosing from the summary updates that event once and creates its copy. While the summary is open, the user can return to any deferred decision by rotating through the queue. Starting another session warns before clearing the in-memory choices. Unresolved cards can be scanned again. Stored history contains decision metadata and candidate IDs. Photos and raw readings never enter that history. The review thumbnail service accepts only a public catalogue artwork URL from a printing. The app can evict that cache without affecting the inventory.

Count each newly filed physical copy in the summary at its own finish-specific indicative AUD value. Include a copy at the threshold. Preserve missing prices and rates as unavailable. Display the retrieval date for each priced finish separately because a stale quote may survive a partial refresh. Reuse local values while an automatic refresh runs. Show actual OCR confidence and the matching clues for ranked candidates. The ranking rules do not estimate a per-printing probability.

## Consequences

Moving a card after scanning protects it from a stale undo. A failed write creates no confirmation. The guide and the recognition crop reserve a fixed area for feedback at each screen and text size, so confirmations and recent additions cannot cover the corners or change the crop. Closing the app loses pending choices, but committed copies and recorded decisions survive. An interrupted session can retain an empty end timestamp. No schema change is needed.

## Alternatives considered

Observing the display text would lose a capture if a new live frame arrived first. Separate writes could leave a copy without its event. Replaying raw readings from disk would retain more data than a session needs.

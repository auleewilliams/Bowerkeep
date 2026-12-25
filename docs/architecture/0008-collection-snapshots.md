# 0008 · Grouped inventory and individual copy actions

## Status

Accepted for [issue #9](https://github.com/auleewilliams/Bowerkeep/issues/9).

## Context

A printing can have several copies in different conditions, finishes and locations. A move or deck deletion can change a row and its location count between tapping the row and opening its detail. A user must be able to tell which copy an action will change, even without a network connection.

## Decision

Use the [inventory grouping key](0001-local-inventory.md) for each Collection row. Apply the quick chip, search term and all selected filters together. The A$ chip checks the indicative value of one copy at the row’s finish. The collection total counts every live copy. The matching count sums just the visible rows.

Collection search and cached name lookup for manual entry accept either straight or curly apostrophes. Keep the original spelling on each printing and show every matching edition for explicit selection. The comparison leaves set and collector numbers, printing IDs and recognition decisions unchanged.

Read grouped quantities and the list of live decks in a single repository snapshot. Opening a detail requests the same snapshot with the individual copies of that printing. Selecting a different copy changes the identity and group used by the detail. Refresh the type, available finishes and artwork link from that snapshot, even when filters hide the printing. Prefer the same identity as it changes groups. Remember the group returned by a successful change before refreshing the detail, even if the refresh then fails. If it disappears, allow actions only on a replacement from its most recent group. The detail may still show another copy from the original group for reference. The user has to select it explicitly before changing it.

Only the most recent refresh can replace the shared list. When a newer refresh overlaps a detail read, fetch the current printing and copies together again without replacing the list or repeating the write. When a save from an earlier screen finishes, refresh the open detail if it shows the affected printing. Order successful changes by when the user initiated them so a slow response cannot replace a later move’s Undo. Only the copy and revision associated with a move can dismiss its Undo when a detail closes or reports a conflict.

Card detail and Settings use the full screen. Returning to the list restores the selected Collection tab and the current filters. After a failed detail read, the first successful read clears the reload prompt without clearing a separate save or conflict warning.

Scan and Collection use the same names for deck destinations and the same catalogue IDs for exact printings. Opening Scan reads the latest saved condition before enabling capture. Apply it to an untouched session or the next new session. Preserve an explicit choice, a pending capture or a recorded session, including after Undo. If the saved condition cannot be read, the user can still finish a session with a known condition. Starting a new session requires a successful read.

While Collection is visible, a completed scan or Undo refreshes the grouped counts and any open detail for that printing. A delayed scan price or rate refresh rereads local values under the current filters, even when Collection opened after the card was filed. Leaving Collection detaches the observer so scanning does not run a full inventory query for each card.

A sheet keeps the copy and revision shown when it opened. If another screen refreshes the detail while the user confirms, wait for that read to finish. Show a conflict if the target changed, or ask for a reload if the read failed. A rejected destination leaves Undo available for the previous successful move.

Edit, move, undo and delete check the individual copy’s ID and expected revision inside the write transaction. A move out of a deck clears its commander flag. Undo can restore the previous location and flag together if the copy still has the revision created by that move and the original destination still exists. A later change invalidates that undo.

When multiple manual search results share a set, collector number and language, show and announce the option number, release year, frame and available finishes. Each of these choices includes its exact catalogue ID in its accessibility identifier. A shared number never selects a result automatically. Show the short catalogue ID alongside any year and frame at confirmation and in the detail. This lets someone verify their first copy even if another edition has identical printed details. In Collection, identify collisions across distinct owned printings before filtering. Rows with the same printed number carry their edition details and short catalogue IDs, including in VoiceOver. Multiple groups of a single printing keep the ordinary label.

Commit manual additions locally before requesting price updates. Keep the filters in the open Collection while loading new prices, and ignore superseded reads. The artwork service caches only validated public catalogue images. Concurrent views share the same request. Closing the last view cancels the download.

## Consequences

A stale action prompts a fresh read. A failed read after a successful write must never replay that write. Opening a detail incurs one grouped query alongside its individual-copy query. Loss of cached artwork or a delayed exchange rate leaves the underlying records available.

## Alternatives considered

Reading copies and counts separately could show a changed location alongside the previous totals. A list index or mutable row quantity could apply an action to a different copy after sorting, filtering or moving it.

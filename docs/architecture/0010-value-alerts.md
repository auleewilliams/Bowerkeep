# 0010 · Alerts for a physical copy

## Status

Accepted for [issue #11](https://github.com/auleewilliams/Bowerkeep/issues/11).

## Context

Collection, Scan and Value must flag the same physical copies. A person may own copies of an exact printing in several decks. Only Near Mint cards should appear under the suggested manual buylist check.

## Decision

Store the threshold in the existing settings table as a canonical, nonnegative count of Australian cents. A missing key means A$20. A malformed setting produces a visible warning in Value and Settings and can be repaired there. Publish a change to all three tabs only after its transaction succeeds.

Group live copies by printing ID, finish and condition across all locations, including commanders. Apply the inclusive threshold to the [converted and rounded unit price](0005-indicative-values.md) and multiply that amount by quantity for the line total. Keep an unrepresentable total unavailable. List higher unit values first. Retain the stale label on qualifying cached prices and keep stale lower prices and missing inputs in a separate section. Fresh prices below the threshold remain in Collection.

Opening Value reads the local inventory and prices independently. A successful inventory read always replaces the displayed copies, even when the price cache is unavailable. Reuse the most recent quote for the exact printing and finish. Show an unpriced copy when no quote is available. Never record the temporary absence of a price as a new quote. If the inventory itself cannot be read, retain the last known quantities or show a load error on first use.

While Value is visible, the next price or rate expiry triggers local reclassification. Returning to the foreground also refreshes the displayed age. Explicit refresh checks the shared service and its 24-hour freshness policy, even on mobile data. Apply the result to the last known inventory and retained scan quotes. Read back the committed inventory and market so that changes made during the check are visible. If either local read fails, keep the successful result and flag the incomplete reload.

Scan registers each requested printing before its first lookup. If a lookup fails, a later manual refresh can still price that card. Keep the newest successful read for each printing and the latest exchange rate shared across the session. Record a monotonic instant when SQLite supplies each snapshot. This marker stays in memory and survives recalculation of the quote's age. A read started during a refresh may capture either the previous or the updated price. Delivery order can differ from capture order, and a wall clock can repeat or move backwards. Only a newer snapshot can replace a price or rate.

Returning to Scan, bringing it to the foreground or opening the summary checks retained printings locally. Recalculate their age even if that read fails. These checks make no network requests. Closing a review in the summary rechecks earlier cards as well. A search may have changed a different edition's price. After a delayed review, a suppressed repeat or a failed save, reload the visible inventory's cached values without filing another copy.

An edit in Collection updates the session's alerts with the committed finish and condition. A deleted copy no longer qualifies. Keep the original filing and its revision for the session count and Undo so that Undo cannot delete an edited copy. Starting a new session discards earlier corrections, requests and quotes.

The buylist button hands a fixed public URL to the system. It sends no card, price, quantity or collection data. Only the debug UI test host can intercept that handoff.

## Consequences

Moving a copy leaves its line total unchanged. Editing its condition can change its section. A stale value remains useful offline, and the user can see which source supplied it. Current acceptance terms must be checked on the buylist. An indicative retail value is never a confirmed offer.

## Alternatives considered

Summing before applying the threshold would flag piles of low-value cards. Grouping by card name could mix printings and finishes with different prices. Storing a separate alert per copy would require rewriting the collection when a price, rate or preference changed.

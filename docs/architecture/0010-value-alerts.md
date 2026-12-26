# 0010 · Alerts for a physical copy

## Status

Accepted for [issue #11](https://github.com/auleewilliams/Bowerkeep/issues/11).

## Context

Collection, Scan and Value must flag the same physical copies. A person may own copies of an exact printing in several decks. Only Near Mint cards should appear under the suggested manual buylist check.

## Decision

Store the threshold in the existing settings table as a canonical, nonnegative count of Australian cents. A missing key means A$20. A malformed setting produces a visible warning in Value and Settings and can be repaired there. Publish a change to all three tabs only after its transaction succeeds.

Group live copies by printing ID, finish and condition across all locations, including commanders. Apply the inclusive threshold to the [converted and rounded unit price](0005-indicative-values.md) and multiply that amount by quantity for the line total. Keep an unrepresentable total unavailable. List higher unit values first. Retain the stale label on qualifying cached prices and keep stale lower prices and missing inputs in a separate section. Fresh prices below the threshold remain in Collection.

Opening Value reads the local cache. The last complete inventory and its quotes remain available for a threshold change even if a read fails. While Value is visible, the next price or rate expiry triggers local reclassification. Returning to the foreground also refreshes the displayed age. Explicit refresh checks the shared service and its 24-hour freshness policy, even on mobile data. Read back the committed inventory and market after the check so a partial outage retains useful results. Refresh any retained scan quotes as well.

Scan registers each requested printing before its first lookup. If a lookup fails, a later manual refresh can still price that card. Keep the newest successful read for each printing and the latest exchange rate shared across the session. Order reads by request within the session because retrieval timestamps can tie or the clock can move backwards. When an automatic refresh succeeds, prevent unfinished local reads from replacing its price or exchange rate. Recheck the cache when requests overlap. A failed recheck leaves the successful result available.

Returning to Scan or bringing it to the foreground checks retained printings locally. Recalculate their age even if that read fails, and again when opening the summary. These checks make no network requests. When a delayed lookup requires review, reload the visible inventory's cached values in case the catalogue updated a price. Only the user's subsequent choice can file that copy. Starting a new session discards earlier requests and quotes.

The buylist button hands a fixed public URL to the system. It sends no card, price, quantity or collection data. Only the debug UI test host can intercept that handoff.

## Consequences

Moving a copy leaves its line total unchanged. Editing its condition can change its section. A stale value remains useful offline, and the user can see which source supplied it. Current acceptance terms must be checked on the buylist. An indicative retail value is never a confirmed offer.

## Alternatives considered

Summing before applying the threshold would flag piles of low-value cards. Grouping by card name could mix printings and finishes with different prices. Storing a separate alert per copy would require rewriting the collection when a price, rate or preference changed.

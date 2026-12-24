# 0002 · Offline catalogue lookups

## Status

Accepted for [issue #3](https://github.com/auleewilliams/Bowerkeep/issues/3).

## Context

Looking up the same printing for several physical copies should work without another request. A failed refresh must preserve both the existing printing and the time it was last retrieved. The scanner needs to distinguish no match, an unavailable service and a usable older result.

## Decision

Expose domain printings through `CardCatalog`. The Scryfall client uses an ephemeral HTTP session and a shared monotonic clock. It spaces all request starts by at least 150 ms. Each collection request contains at most 75 distinct printing IDs. Returned and explicitly missing IDs must account for the entire request. A 429 response stops the batch and blocks further requests until Retry-After expires, with a 60-second default. See the [Scryfall request guidance](https://scryfall.com/docs/faqs/i-m-having-trouble-accessing-the-scryfall-api-or-i-m-blocked-17) and [HTTP Retry-After definition](https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3).

Cache English paper printings in SQLite using Scryfall IDs. The third migration adds persistent aliases for successful fuzzy matches. Each alias uses a SHA-256 digest of the normalized query as the local lookup key. This avoids keeping the original query text and does not guarantee secrecy for predictable titles. The alias has its own retrieval date so refreshing a printing by ID cannot renew an old name match. Exact and batch queries share the same printing rows. A cache hit lasts 24 hours from retrieval. Failed lookups never advance that timestamp. A refresh can update catalogue fields, but it cannot change the identity of a printing or move any physical copy.

Name lookups first check English titles already stored by any endpoint. GRDB's Unicode case-insensitive collation handles accented titles. Fuzzy aliases cover other spellings. With the same UUID, name and language, a refresh can normalize capitalization of a set code or collector suffix.

Release dates and artwork are optional. A supplied date must be a valid Gregorian day in YYYY-MM-DD format. A selected image must use HTTPS on the Scryfall card image host without embedded credentials or a custom port. Malformed dates, invalid image references, missing required metadata and blank frame or type fields leave the previous entry and timestamp intact.

The named endpoint returns one printing. As long as one matching edition is fresh, return every known matching edition ordered by set, collector number and ID. After a successful name refresh, read the same ordered set. If any edition is older than the cache lifetime, mark the result stale. Only an individual refresh of that printing can advance its timestamp.

## Consequences

A failed refresh carries a warning so screens can explain why older data is in use. Mixed-age results can be stale without a network failure. Without cached data, a genuine miss returns an empty result. Malformed responses, throttling and outages surface as separate errors. An alias helps find a candidate. The recognition rules still determine whether there is enough evidence to identify the exact printing.

## Alternatives considered

An in-memory cache would lose matches on relaunch. An HTTP cache would make offline fallback depend on remote response headers and would duplicate entries across the three lookup endpoints.

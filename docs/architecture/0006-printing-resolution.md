# 0006 · Recognising one exact printing

## Status

Accepted for [issue #7](https://github.com/auleewilliams/Bowerkeep/issues/7).

## Context

The scanner reads one side of one English paper card. A fuzzy name may return just one edition of a card printed many times. Even an exact set and collector number can conflict with the title, the language or a reading from another side. The user needs to see the evidence before choosing among uncertain printings.

## Decision

Look up the set and collector number first. Only a fresh response containing a single matching printing can bypass review. Require the title, set and collector number. Compare the normalised title with the full printed name or the corresponding face. Preserve punctuation, accents and collector suffixes. A word on the other side cannot complete a reading. Each observed field has to clear 0.85 independently, including observed language and copyright year. Require English and check any observed year against the release year. Missing optional language or year is acceptable. Conflict, repair, stale data or a catalogue warning always requires review.

When the catalogue supplies face names, require both names in the same order as the full title before updating the cache. A detached digit or suffix in the footer on the same side makes the collector number uncertain, even when it shares a line with the set or language. After a network lookup, read all matching cached identities again to include any concurrent arrivals. Omit a printing from the choices if its ID refers to conflicting records in the same decision.

After a miss or disagreement, look up the title and keep the alternatives. A single fuzzy result or several cached editions with one shared Oracle ID may seed a complete printing search when the footer has clues to rank it. Show the matching clues in priority order, with stable ties by set, collector number and printing ID. A classic collector fraction alongside a pre-2003 copyright year can favour an older frame during ranking. This clue never authorises an automatic selection. Manual selection remains an explicit user action even when one printing is available. Both paths require a choice when multiple finishes are supported.

Use the [Oracle identity](https://github.com/scryfall/api-types/blob/main/src/objects/Card/CardFields.ts) to request English paper editions, including variations on every page. For a missing Oracle identity, use the quoted canonical name. Keep requests on Scryfall's search endpoint and require the [page counts](https://github.com/scryfall/api-types/blob/main/src/objects/List/List.ts) and distinct results to agree before replacing the cached search. Migration four separates complete edition searches from previously cached individual printings. Cache the membership, printing metadata and prices atomically for 24 hours. A later lookup that reveals another edition invalidates the completeness of the search immediately. Check for missing known editions again inside the write transaction before replacing the list. When a refresh fails, show the individually cached editions for that identity with a warning. Keep the complete search timestamp unchanged so that a later request can try again. No photo or raw OCR text enters this index.

## Consequences

An older frame, a spelling disagreement, an unavailable service or a missing footer can cost an extra tap. The resolver supplies a decision to the scan session. Only the session writes a physical copy.

## Alternatives considered

A confidence average can hide a poor collector reading. Treating the only cached edition as a complete search can conceal other printings. Taking the first fuzzy match would silently discard the user's decision.

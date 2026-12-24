# 0001 · Local inventory and versioned storage

## Status

Accepted for [issue #2](https://github.com/auleewilliams/Bowerkeep/issues/2).

## Context

Owned copies need independent identities, one current location and a history of changes. A later sync service must be able to distinguish moving a copy from adding another. Feature code should work with deterministic test doubles.

## Decision

Use a single `AppDatabase` actor and GRDB `DatabaseQueue` for the app-managed SQLite file. In tests a private in-memory queue is the default. The actor exposes domain values through `CollectionRepository`. GRDB statements and row decoding stay in the persistence layer.

Each physical copy has a client UUID. Its nullable deck reference is its location. Moving out of a deck clears its commander flag. Deleting a deck returns its live contents to Collection and tombstones the deck in one transaction. Group quantities come from counting live rows by printing, finish, condition, location and commander status.

The initial migration creates strict tables, foreign keys and the BOWK application identifier. The second adds lookup and live-inventory indexes. Append migrations in order. Keep SQLite's user version equal to the number of applied migrations. Opening a newer or discontinuous history fails before migrations run.

Check ownership before writing. An existing store must carry the BOWK identifier. A new store must have zero application ID, zero user version and no user schema objects. An empty GRDB migration history table may remain after an interrupted first migration.

UUIDs are 16-byte blobs. Dates store seconds since the Apple reference date as real numbers. Local edits advance the revision and preserve the creation timestamp and origin device. The database retains deleted rows. Prices use integer minor units and missing prices remain null. Scan history can contain candidate IDs and decisions, never camera images.

## Consequences

Serialized writes prevent interleaving during moves and deletion. Long operations occupy the writer, so queries should use indexes and aggregate in SQLite. The repeatable repository benchmark groups 100 synthetic printings of 100 copies each on an installed iPhone simulator. Its two-second ceiling guards against severe regressions. It measures the grouped read after insertion.

## Alternatives considered

A mutable quantity per printing loses per-copy condition, location and revision data. Separate deck and collection inventories require moving rows across tables and make it easier to double-count copies.

# 0004 · Verified collection restore

## Status

Accepted for [issue #12](https://github.com/auleewilliams/Bowerkeep/issues/12).

## Context

A collection includes physical copies, deck membership, deleted records, recognition decisions, cached printings, prices, rates and settings. Exporting rows individually risks mixing records from different points in time. A document selected in Files can change between inspection and confirmation. A restore can also be interrupted after the replacement has been installed.

## Decision

The database actor uses the SQLite backup API through GRDB to create a single `.bowerkeep` file. It tracks the destination file through SQLite's copy operation, closes the writer and verifies the standalone file. The file identity and digest must still match before sharing or installing a backup. The backup contains the application's private SQLite data, including stable identifiers. Treat exported files as private. Scan photographs never enter the database.

Settings records the time and active copy count from the verified snapshot only when the system reports that sharing completed. Cancelling a share preserves the previous receipt. Each share has its own temporary file. Its completion callback removes only that file, even if another share has started. The receipt lives in the existing settings table. Restoring a collection also restores its settings, including any receipt from before that snapshot was created. After a restore, a late callback can still remove its file but cannot update the restored receipt.

Inspection uses a security-scoped, coordinated read to copy a selected regular file into a private staging directory. If another accepted document arrives during inspection, the app discards the superseded snapshot and reviews the latest file, even when its URL is unchanged. Only this private copy receives owner read and write permissions. It validates the BOWK application identifier, schema version, schema objects and ordered migration history against the app's migrations. SQLite integrity and foreign key checks run alongside checks for readable printing metadata, valid finishes, active deck membership, positive revisions, candidate identifiers, decimal exchange rates and origin device identity. Migrations apply only to this staged copy. The confirmation shows the original schema version and the counts of active copies and decks. A one-use inspection identifier and a digest bind confirmation to those staged bytes. A new inspection or cancellation discards the previous candidate.

Inspection reserves the largest SQLite integer. An edit that would reach that revision fails within the existing transaction, including related copy moves or scan history writes. This keeps the collection eligible for verified backups and rollback after every successful edit. Deck names cannot consist solely of whitespace and newlines, including Unicode spaces. All stored dates, including optional sync timestamps and the last backup receipt, must lie between Foundation's distant past and distant future, inclusive. This keeps imported times safe to format and schedule. An exchange-rate observation must be no later than retrieval. Shared exports, inspection and confirmation all reject an observation later than the current device time. This prevents publishing a file that the same device would immediately reject. A device clock change may put the retrieval timestamp in the future. Recovery of the original local database remains independent of the device clock. A missing default condition uses Near Mint for older collections. A missing value threshold defaults to A$20. An unrecognised saved condition or a threshold other than a canonical nonnegative integer in cents fails inspection.

Selecting a backup in Files or opening a document routes it to Settings for inspection. A separate confirmation shows the counts and explicitly describes replacement. Cancel discards the staged file. A scan with an unresolved decision, queued capture or active write prevents confirmation. While restoring, the scanner cannot accept a still callback, apply Undo or authorize a deck deletion. After success, the old scanner stays retired even if the backup contains an identical deck ID and revision. Each set of tabs shares a count of outstanding Collection, Decks and Settings writes. A restore waits for all of them to finish and then refuses new writes from those tabs. A failed attempt re-enables the same controls, session and undo history. Success permanently retires those controls and rebuilds the tabs, scan session and camera together. Backup actions remain locked until the restored settings have loaded.

Catalogue, price and exchange-rate requests capture the current collection generation before they can suspend. The database actor checks that generation at each cache write, in the same operation as the write. Only a successful replacement advances the generation. A response that started before a restore cannot repopulate the replacement database. If a manual add finishes reloading its previous list after replacement, its retired controls also suppress the pending price request.

The debug simulator uses a new temporary SQLite file for each ordinary launch so that the Files picker can exercise the same replacement procedure. Only intentionally broken database fixtures use an in-memory writer. Simulator examples are disposable.

A snapshot can predate the first completed share. If it contains a backup receipt, inspection decodes it with the same reader used by Settings and rejects a negative copy count. The count describes an earlier snapshot and can differ from the current inventory.

On confirmation the database actor performs the following steps without suspending.

1. Recheck the candidate. Snapshot and verify the current database, including edits made since inspection. Record a digest of the verified rollback snapshot.
2. Compare both staged files with their recorded digests immediately before closing the writer. Any change aborts the operation with the original collection still open. With the writer closed, prepare a separate copy of the rollback snapshot. Verify its digest, save that digest atomically in staging and publish the extra copy as the pending file. Only then atomically rename the inspected candidate over the live path.
3. Reopen and verify the replacement. Exercise the writer with a zero-row update and compare the installed bytes with the digest from inspection. Both rollback copies must still match the saved digest. Remove the extra pending file, then rename the staged original to the retained rollback path as the final commit. Adopt the restored database's origin device identity.
4. If installation fails, recover the verified original and reopen it. Launch applies the same recovery before opening or creating any database. If either rollback copy was damaged or lost during installation, the other copy can recover the edits made since inspection.

A staged original accompanied by its digest signals an unfinished installation. A pending file alone also triggers recovery for compatibility. Recovery checks each copy for SQLite sidecars before comparing its digest. If the digest is lost or damaged, two standalone copies must agree byte for byte and independently pass validation. In that case recovery saves the repaired digest atomically before removing either copy. If the copies disagree and neither matches a recorded digest, recovery preserves both files and stops.

Only after verifying the selected original does recovery move aside journals belonging to the discarded copy or the unconfirmed replacement. This prevents SQLite from replaying a journal against the original collection and keeps leftover files from blocking a future restore. A second interruption leaves the recovery source in place until the final atomic rename. Without a recovery signal SQLite handles ordinary launch recovery itself.

## Consequences

The live database and the staging area share a filesystem. The single-writer design uses SQLite's default delete journal and requires closed standalone files before replacement. A future change to WAL or a pool of readers must revisit this protocol. Allow temporary space for the incoming database and two rollback copies. A failure to prepare either copy stops installation before the live path changes. One previous collection remains private after a successful restore. A digest detects changes to the inspected snapshot and provides no proof of who authored an imported file.

## Alternatives considered

Replacing the live file immediately after the user picks a document would require trusting an unverified import. Restoring table by table makes it easy to lose tombstones or miss a new table. A rollback flag separate from the recovery snapshot would introduce a second file to keep consistent during interruption.

import GRDB

extension AppDatabase {
    static var migrations: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-inventory") { db in
            // UUIDs use GRDB's 16-byte representation. Dates are seconds since the Apple reference date.
            let syncColumns = """
                createdAt REAL NOT NULL,
                modifiedAt REAL NOT NULL,
                deletedAt REAL,
                revision INTEGER NOT NULL CHECK (revision >= 1),
                originDeviceID BLOB NOT NULL CHECK (length(originDeviceID) = 16)
                """
            try db.execute(sql: """
                PRAGMA application_id = 1112495947; -- BOWK

                CREATE TABLE printings (
                    id BLOB PRIMARY KEY NOT NULL CHECK (length(id) = 16),
                    oracleID BLOB CHECK (length(oracleID) = 16),
                    name TEXT NOT NULL,
                    setCode TEXT NOT NULL,
                    setName TEXT NOT NULL,
                    collectorNumber TEXT NOT NULL,
                    language TEXT NOT NULL,
                    typeLine TEXT NOT NULL,
                    finishes TEXT NOT NULL CHECK (json_valid(finishes) AND json_type(finishes) = 'array'),
                    imageURL TEXT,
                    releaseYear INTEGER,
                    frame TEXT,
                    faceNames TEXT NOT NULL CHECK (json_valid(faceNames) AND json_type(faceNames) = 'array'),
                    cachedAt REAL
                ) STRICT;

                CREATE TABLE decks (
                    id BLOB PRIMARY KEY NOT NULL CHECK (length(id) = 16),
                    name TEXT NOT NULL CHECK (trim(name, char(9, 10, 11, 12, 13, 32)) <> ''),
                    \(syncColumns)
                ) STRICT;

                CREATE TABLE copies (
                    id BLOB PRIMARY KEY NOT NULL CHECK (length(id) = 16),
                    printingID BLOB NOT NULL REFERENCES printings(id),
                    finish TEXT NOT NULL CHECK (finish IN ('nonfoil', 'foil', 'etched')),
                    condition TEXT NOT NULL CHECK (condition IN ('nearMint', 'played', 'damaged')),
                    deckID BLOB REFERENCES decks(id),
                    isCommander INTEGER NOT NULL CHECK (isCommander IN (0, 1)),
                    \(syncColumns),
                    CHECK (isCommander = 0 OR deckID IS NOT NULL)
                ) STRICT;

                CREATE TABLE scanSessions (
                    id BLOB PRIMARY KEY NOT NULL CHECK (length(id) = 16),
                    deckID BLOB REFERENCES decks(id),
                    defaultCondition TEXT NOT NULL CHECK (defaultCondition IN ('nearMint', 'played', 'damaged')),
                    startedAt REAL NOT NULL,
                    endedAt REAL,
                    \(syncColumns)
                ) STRICT;

                CREATE TABLE recognitionEvents (
                    id BLOB PRIMARY KEY NOT NULL CHECK (length(id) = 16),
                    sessionID BLOB NOT NULL REFERENCES scanSessions(id),
                    recordedAt REAL NOT NULL,
                    outcome TEXT NOT NULL CHECK (outcome IN ('automatic', 'reviewed', 'unresolved', 'cancelled')),
                    confidence REAL,
                    candidates TEXT NOT NULL CHECK (json_valid(candidates) AND json_type(candidates) = 'array'),
                    -- A scan can identify a printing before it enters the local catalogue.
                    resolvedPrintingID BLOB CHECK (length(resolvedPrintingID) = 16),
                    corrected INTEGER CHECK (corrected IN (0, 1)),
                    latencyMilliseconds INTEGER CHECK (latencyMilliseconds >= 0),
                    \(syncColumns)
                ) STRICT;

                CREATE TABLE prices (
                    printingID BLOB NOT NULL REFERENCES printings(id),
                    finish TEXT NOT NULL CHECK (finish IN ('nonfoil', 'foil', 'etched')),
                    currency TEXT NOT NULL CHECK (currency = 'USD'),
                    minorUnits INTEGER CHECK (minorUnits >= 0),
                    source TEXT NOT NULL,
                    retrievedAt REAL NOT NULL,
                    PRIMARY KEY (printingID, finish)
                ) STRICT;

                CREATE TABLE exchangeRates (
                    base TEXT NOT NULL CHECK (base = 'USD'),
                    quote TEXT NOT NULL CHECK (quote = 'AUD'),
                    rate TEXT NOT NULL,
                    source TEXT NOT NULL,
                    effectiveAt REAL NOT NULL,
                    retrievedAt REAL NOT NULL,
                    PRIMARY KEY (base, quote)
                ) STRICT;

                CREATE TABLE settings (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                ) STRICT;

                PRAGMA user_version = 1;
                """)
        }
        migrator.registerMigration("v2-indexes") { db in
            try db.execute(sql: """
                CREATE INDEX printings_exact ON printings(setCode, collectorNumber, language);
                CREATE INDEX printings_name ON printings(name COLLATE NOCASE);
                CREATE INDEX decks_activeName ON decks(name COLLATE NOCASE, id) WHERE deletedAt IS NULL;
                CREATE INDEX copies_activeDeck ON copies(deckID, id) WHERE deletedAt IS NULL;
                CREATE INDEX copies_activePrinting ON copies(printingID) WHERE deletedAt IS NULL;
                CREATE INDEX copies_activeGroups ON copies(deckID, printingID, finish, condition, isCommander)
                    WHERE deletedAt IS NULL;
                CREATE INDEX scanSessions_startedAt ON scanSessions(startedAt);
                CREATE INDEX recognitionEvents_sessionDate ON recognitionEvents(sessionID, recordedAt);
                CREATE INDEX prices_retrievedAt ON prices(retrievedAt);
                CREATE INDEX exchangeRates_retrievedAt ON exchangeRates(retrievedAt);

                PRAGMA user_version = 2;
                """)
        }
        migrator.registerMigration("v3-catalogue") { db in
            try db.execute(sql: """
                CREATE TABLE catalogAliases (
                    queryKey BLOB PRIMARY KEY NOT NULL CHECK (length(queryKey) = 32),
                    printingID BLOB NOT NULL REFERENCES printings(id),
                    cachedAt REAL NOT NULL
                ) STRICT;
                CREATE INDEX printings_englishNumber
                    ON printings(setCode COLLATE NOCASE, collectorNumber COLLATE NOCASE)
                    WHERE language = 'en';
                CREATE INDEX printings_englishTitle
                    ON printings(name COLLATE swiftCaseInsensitiveCompare)
                    WHERE language = 'en';
                PRAGMA user_version = 3;
                """)
        }
        migrator.registerMigration("v4-printing-searches") { db in
            try db.execute(sql: """
                CREATE TABLE printingSearches (
                    queryKey BLOB NOT NULL CHECK (length(queryKey) = 32),
                    printingID BLOB NOT NULL REFERENCES printings(id),
                    cachedAt REAL NOT NULL,
                    PRIMARY KEY (queryKey, printingID)
                ) STRICT;
                PRAGMA user_version = 4;
                """)
        }
        return migrator
    }
}

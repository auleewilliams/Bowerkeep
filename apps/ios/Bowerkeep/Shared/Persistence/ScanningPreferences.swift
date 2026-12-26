import GRDB

extension AppDatabase: SettingsRepository {
    static func valueThreshold(in db: Database) throws -> Int64 {
        let raw = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'valueThreshold'")
        guard let raw else { return ValueThreshold.defaultCents }
        guard let cents = Int64(raw), cents >= 0, String(cents) == raw else { throw InventoryError.invalidRecord }
        return cents
    }

    func valueThreshold() throws -> Int64 {
        try store.read { try Self.valueThreshold(in: $0) }
    }

    func setValueThreshold(_ cents: Int64) throws {
        guard cents >= 0 else { throw InventoryError.invalidRecord }
        try store.write { db in
            try db.execute(sql: """
                INSERT INTO settings (key, value) VALUES ('valueThreshold', ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """, arguments: [String(cents)])
        }
    }

    func defaultCondition() throws -> CardCondition {
        try store.read { try Self.defaultCondition(in: $0) }
    }

    static func defaultCondition(in db: Database) throws -> CardCondition {
        let value = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'defaultCondition'")
        guard let value else { return .nearMint }
        guard let condition = CardCondition(rawValue: value) else { throw InventoryError.invalidRecord }
        return condition
    }

    func setDefaultCondition(_ condition: CardCondition) throws {
        try store.write { db in
            try db.execute(sql: """
                INSERT INTO settings (key, value) VALUES ('defaultCondition', ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """, arguments: [condition.rawValue])
        }
    }
}

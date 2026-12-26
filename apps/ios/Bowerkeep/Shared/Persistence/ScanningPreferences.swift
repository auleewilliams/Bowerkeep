import GRDB

extension AppDatabase: SettingsRepository {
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

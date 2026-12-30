// Возврат одного профиля. Из базы копии читаем только явно перечисленные поля, чужие связи не переносим.
import Foundation

struct BackupProfile: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let archived: Bool

    /// Для списка достаточно имён. Не открываем второй раз непроверенный файл и не читаем все заметки сразу.
    static func choices(_ db: SQLiteDatabase) throws -> [Self] {
        let rows = try db.query("""
            SELECT id, substr(name,1,256) AS name, state FROM profiles
            WHERE state IN ('active','archived') AND length(id)=36 ORDER BY sort_order, created_at, id
            """)
        return rows.compactMap { row in
            guard row.uuid("id") != nil else { return nil }
            let name = ProfileStore.oneLine(row.string("name")).trimmingCharacters(in: .whitespacesAndNewlines)
            return Self(id: row.string("id"), name: name.isEmpty ? String(localized: "Профиль") : name,
                        archived: row.string("state") == "archived")
        }
    }

    /// Один профиль из того же проверенного файла. Только чтение, без миграций и без паролей.
    func read(file: URL, checksum: String) throws -> Profile {
        guard !checksum.isEmpty, BackupFile.sha256(file: file) == checksum else { throw BackupError.damaged }
        let db = try SQLiteDatabase(path: file.path, readOnly: true)
        try db.execute("PRAGMA trusted_schema=OFF")
        let rows = try db.query("""
            SELECT color, icon, note, fingerprint_json, leak_json FROM profiles
            WHERE id=? AND state IN ('active','archived') LIMIT 2
            """, [id])
        guard rows.count == 1, let row = rows.first else { throw BackupError.damaged }
        // Конструктор даёт свои id и хранилище. Ни прокси, ни прямое подключение, ни фоновые действия не наследуются.
        var p = Profile(name: name)
        p.netMode = .proxy
        p.automation = ProfileAutomation(offMask: 7)
        p.color = ProfileColor(rawValue: row.string("color")) ?? .blue
        p.icon = ProfileStore.oneLine(row.string("icon"))
        p.note = row.string("note")
        p.fingerprintJSON = row.string("fingerprint_json")
        if let leak = try? JSONDecoder().decode(LeakSettings.self, from: Data(row.string("leak_json").utf8)) {
            p.leak = leak
        }
        return p
    }
}

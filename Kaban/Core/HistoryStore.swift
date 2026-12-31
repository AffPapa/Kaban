// История посещений профиля в базе: запись, поиск для подсказок, очистка.
import Foundation

struct HistoryEntry: Identifiable, Equatable, Sendable {
    var id: Int64
    var url: String
    var host: String
    var title: String
    var visitCount: Int
    var lastVisit: Date
}

/// История у каждого профиля своя. Приватные окна историю не пишут.
@MainActor
final class HistoryStore {
    private let db: SQLiteDatabase
    init(database: AppDatabase) { db = database.db }

    func record(_ profileID: UUID, url: URL, title: String, at date: Date = Date()) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
        let host = SiteSettingsStore.normalizedHost(url.host)
        _ = try? db.run("""
            INSERT INTO history(profile_id,url,host,title,visit_count,last_visit) VALUES(?,?,?,?,1,?)
            ON CONFLICT(profile_id,url) DO UPDATE SET visit_count=visit_count+1, last_visit=excluded.last_visit,
              title=CASE WHEN excluded.title<>'' THEN excluded.title ELSE title END
            """, [profileID, url.absoluteString, host, title, date])
    }

    /// Дописать заголовок уже записанному адресу: WebKit сообщает его позже конца загрузки. Счёт посещений не меняется.
    func setTitle(_ profileID: UUID, url: URL, title: String) {
        guard !title.isEmpty else { return }
        _ = try? db.run("UPDATE history SET title=? WHERE profile_id=? AND url=?", [title, profileID, url.absoluteString])
    }

    func recent(_ profileID: UUID, limit: Int = 200) -> [HistoryEntry] {
        rows("SELECT * FROM history WHERE profile_id=? ORDER BY last_visit DESC LIMIT ?", [profileID, limit])
    }

    func search(_ profileID: UUID, _ q: String, limit: Int = 50) -> [HistoryEntry] {
        // «_» в LIKE — «любой знак»: без этого «a_b» находил «axb».
        let q = q.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "\\", with: "")
        let like = q.replacingOccurrences(of: "_", with: "\\_")
        // У обычных латинских запросов остаётся быстрый LIKE. Остальные проверяем до LIMIT.
        let ascii = q.utf8.allSatisfy { $0 < 128 }
        let title = ascii ? "title LIKE ? ESCAPE '\\'" : "kaban_contains(title, ?)"
        return rows("""
            SELECT * FROM history WHERE profile_id=? AND (url LIKE ? ESCAPE '\\' OR \(title))
            ORDER BY (host LIKE ? ESCAPE '\\') DESC, visit_count DESC, last_visit DESC LIMIT ?
            """, [profileID, "%\(like)%", ascii ? "%\(like)%" : q, like + "%", limit])
    }

    func topSites(_ profileID: UUID, limit: Int = 12) -> [HistoryEntry] {
        rows("""
            SELECT id, host AS url, host, MAX(title) AS title, SUM(visit_count) AS visit_count, MAX(last_visit) AS last_visit
            FROM history WHERE profile_id=? GROUP BY host ORDER BY SUM(visit_count) DESC LIMIT ?
            """, [profileID, limit])
    }

    func delete(_ profileID: UUID, ids: [Int64]) {
        // Одной транзакцией: двести выделенных строк — одна запись на диск, а не двести.
        try? db.transaction {
            for id in ids { try db.run("DELETE FROM history WHERE profile_id=? AND id=?", [profileID, id]) }
        }
    }

    /// Вернуть удалённые строки как были («Вернуть» после удаления из истории). Адрес за это время открыли снова —
    /// строка уже есть: прежний счёт посещений прибавляется к ней, время остаётся более поздним.
    func restore(_ profileID: UUID, _ entries: [HistoryEntry]) {
        let merge = """
            ON CONFLICT(profile_id,url) DO UPDATE SET visit_count=visit_count+excluded.visit_count,
              last_visit=MAX(last_visit,excluded.last_visit), title=CASE WHEN title<>'' THEN title ELSE excluded.title END
            """
        try? db.transaction {
            for e in entries {
                // Номер строки мог достаться новой записи — тогда строка возвращается под новым номером.
                let free = ((try db.scalar("SELECT COUNT(*) FROM history WHERE id=?", [e.id]).int) ?? 0) == 0
                if free {
                    try db.run("INSERT INTO history(id,profile_id,url,host,title,visit_count,last_visit) VALUES(?,?,?,?,?,?,?) " + merge,
                               [e.id, profileID, e.url, e.host, e.title, e.visitCount, e.lastVisit])
                } else {
                    try db.run("INSERT INTO history(profile_id,url,host,title,visit_count,last_visit) VALUES(?,?,?,?,?,?) " + merge,
                               [profileID, e.url, e.host, e.title, e.visitCount, e.lastVisit])
                }
            }
        }
    }

    /// Очистить историю за период (nil — всё). false — база удаление не приняла, записи остались.
    @discardableResult
    func clear(_ profileID: UUID, since: Date?) -> Bool {
        if let since { return (try? db.run("DELETE FROM history WHERE profile_id=? AND last_visit>=?", [profileID, since])) != nil }
        return (try? db.run("DELETE FROM history WHERE profile_id=?", [profileID])) != nil
    }

    /// Убрать посещения сайта и его поддоменов: данные поддоменов стираются вместе с сайтом (`SiteSettingsStore.covers`).
    func clearHost(_ profileID: UUID, host: String) {
        let h = SiteSettingsStore.normalizedHost(host)
        guard !h.isEmpty else { return }
        _ = try? db.run("DELETE FROM history WHERE profile_id=? AND (host=? OR substr(host, -length(?)) = ?)", [profileID, h, "." + h, "." + h])
    }

    func count(_ profileID: UUID) -> Int {
        Int((try? db.scalar("SELECT COUNT(*) FROM history WHERE profile_id=?", [profileID]).int) ?? 0)
    }

    private func rows(_ sql: String, _ args: [SQLConvertible]) -> [HistoryEntry] {
        ((try? db.query(sql, args)) ?? []).map {
            HistoryEntry(id: $0["id"].int ?? 0, url: $0.string("url"), host: $0.string("host"), title: $0.string("title"),
                         visitCount: $0.int("visit_count"), lastVisit: $0.date("last_visit") ?? Date())
        }
    }
}

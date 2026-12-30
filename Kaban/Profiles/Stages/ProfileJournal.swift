import Foundation

/// Журнал профиля: создан, открыт, сменён прокси, прогрет, сменён этап. Копится в памяти и пишется пачкой раз в секунду:
/// правка 5000 профилей — одна запись в базу. У профиля хранятся последние `keep` событий.
/// Адресов прокси здесь нет: в событии только номер записи прокси, название подставляется при показе.
@MainActor
final class ProfileJournal {
    enum Kind: String { case created, opened, proxy, warmed, stage, reminder }

    struct Event: Identifiable, Equatable {
        let id: Int
        let kind: Kind
        let detail: String
        let date: Date
    }

    static let keep = 100
    /// Обрезка — когда лишнего накопилось столько: не на каждую запись.
    static let slack = 20
    /// Сколько незаписанных событий хранится, пока база не принимает запись.
    static let unsentLimit = 5000
    /// Повторное открытие раньше этого срока не пишется.
    static let openedGap: TimeInterval = 300

    private let db: SQLiteDatabase
    private var pending: [(profile: UUID, kind: Kind, detail: String, at: Date)] = []
    private var counts: [UUID: Int]?
    private var timer: Task<Void, Never>?
    /// Сколько команд записи ушло в базу (для тестов).
    private(set) var statements = 0
    var clock: () -> Date = { Date() }

    init(db: SQLiteDatabase) { self.db = db }

    func note(_ ids: [UUID], _ kind: Kind, _ detail: String = "") {
        guard !ids.isEmpty else { return }
        let now = clock()
        pending.append(contentsOf: ids.map { ($0, kind, detail, now) })
        guard timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Что изменилось у сохранённых профилей по сравнению с памятью.
    func compare(_ changed: [Profile], old: (UUID) -> Profile?) {
        var created: [UUID] = []
        var stages: [String: [UUID]] = [:], proxies: [UUID?: [UUID]] = [:]
        for p in changed {
            guard let o = old(p.id) else { created.append(p.id); continue }
            if o.status != p.status, !ProfileStages.same(o.status, p.status) { stages[p.status, default: []].append(p.id) }
            if o.proxyID != p.proxyID { proxies[p.proxyID, default: []].append(p.id) }
        }
        note(created, .created)
        for (s, ids) in stages { note(ids, .stage, s) }
        for (x, ids) in proxies { note(ids, .proxy, x?.uuidString ?? "") }
    }

    func opened(_ id: UUID, at date: Date, last: Date?) {
        if let last, date.timeIntervalSince(last) < Self.openedGap, date >= last { return }
        note([id], .opened)
    }

    /// Действие вернули («Вернуть» у напоминания): убрать последнюю такую строку, иначе журнал говорит неправду.
    func withdrawLast(_ profile: UUID, _ kind: Kind, _ detail: String) {
        // Событие ещё не записано (ждёт своей секунды или база его не приняла) — убираем из очереди его, а не
        // более раннюю такую же строку из базы.
        if let i = pending.lastIndex(where: { $0.profile == profile && $0.kind == kind && $0.detail == detail }) {
            pending.remove(at: i)
            return
        }
        flush()
        let gone = try? db.run("""
            DELETE FROM profile_events WHERE id =
              (SELECT id FROM profile_events WHERE profile_id=? AND kind=? AND detail=? ORDER BY id DESC LIMIT 1)
            """, [profile, kind.rawValue, detail])
        if gone != nil { counts = nil }   // счёт прочитается заново при следующей записи
    }

    func forget(_ ids: [UUID]) {
        let gone = Set(ids)
        pending.removeAll { gone.contains($0.profile) }
        for id in ids { counts?[id] = nil }
    }

    /// Записать накопленное: одна транзакция, по 200 строк в команде.
    func flush() {
        timer?.cancel()
        timer = nil
        guard !pending.isEmpty else { return }
        let batch = pending
        pending = []
        if counts == nil {
            var c: [UUID: Int] = [:]
            for r in (try? db.query("SELECT profile_id, COUNT(*) AS n FROM profile_events GROUP BY profile_id")) ?? [] {
                if let id = r.uuid("profile_id") { c[id] = r.int("n") }
            }
            counts = c
        }
        var after = counts ?? [:]
        for e in batch { after[e.profile, default: 0] += 1 }
        let over = Set(batch.map(\.profile)).filter { after[$0, default: 0] > Self.keep + Self.slack }
        do {
            try db.transaction {
                for from in stride(from: 0, to: batch.count, by: 200) {
                    let part = batch[from..<min(from + 200, batch.count)]
                    let marks = Array(repeating: "(?,?,?,?)", count: part.count).joined(separator: ",")
                    let args: [SQLConvertible] = part.flatMap { [$0.profile, $0.kind.rawValue, $0.detail, $0.at] as [SQLConvertible] }
                    try db.run("INSERT INTO profile_events(profile_id,kind,detail,created_at) VALUES \(marks)", args)
                    statements += 1
                }
                for id in over {
                    try db.run("""
                        DELETE FROM profile_events WHERE profile_id=? AND id <=
                          (SELECT id FROM profile_events WHERE profile_id=? ORDER BY id DESC LIMIT 1 OFFSET ?)
                        """, [id, id, Self.keep])
                    statements += 1
                    after[id] = Self.keep
                }
            }
            counts = after
        } catch {
            counts = nil
            // База не приняла — события не теряются: возвращаются в начало очереди и уйдут со следующей записью
            // (новое событие или выход). Запас ограничен, чтобы долгий отказ базы не копил память без конца.
            pending = Array((batch + pending).suffix(Self.unsentLimit))
            NSLog("Kaban: журнал профилей не записан: %@", String(describing: error))
        }
    }

    /// События профиля, новые сверху.
    func events(_ id: UUID, limit: Int = ProfileJournal.keep) -> [Event] {
        flush()
        return ((try? db.query("SELECT * FROM profile_events WHERE profile_id=? ORDER BY id DESC LIMIT ?", [id, limit])) ?? []).compactMap { r in
            guard let kind = Kind(rawValue: r.string("kind")), let date = r.date("created_at") else { return nil }
            return Event(id: r.int("id"), kind: kind, detail: r.string("detail"), date: date)
        }
    }
}

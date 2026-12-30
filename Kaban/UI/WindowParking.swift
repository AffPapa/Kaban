import AppKit

/// Вкладки закрытого профиля: закрыли последнее окно (красной кнопкой, ■, «Закрыть все») — снимок окна ложится
/// в те же таблицы `windows` и `tabs` с отметкой `held = 2` и ждёт, пока профиль откроют снова (`WindowManager.openWindow`).
/// `held = 1` — другое: окно отложили ворота прокси, и оно откроется само, когда прокси ответит.
extension WindowManager {
    /// Окон одного профиля, которые ждут его открытия, — не больше (остаются последние закрытые).
    static let parkedLimit = 8

    /// Страница, которую стоит вернуть: пустая новая вкладка — нет.
    private static func isWorthKeeping(_ t: TabSnapshot) -> Bool {
        guard let u = t.url?.absoluteString, !u.isEmpty else { return false }
        return !u.hasPrefix("kaban://start") && u != "about:blank"
    }

    /// Запомнить закрываемые окна профилей. Частные окна не пишутся никогда. `stamp` — метка этого закрытия:
    /// по ней «Вернуть» и ⇧⌘T узнают, что вкладки ещё ждут, а не вернулись вместе с профилем.
    func park(_ snaps: [WindowSnapshot], stamp: UUID) {
        guard !SmokeTest.isActive else { return }
        guard !BrowserApp.shared.settings.startsClean else { return forgetAutosaved(snaps) }
        let db = BrowserApp.shared.database.db
        var halves: [String: SplitSnapshot] = [:], owners = Set<UUID>(), rows: [String] = []
        let saved: Void? = try? db.transaction {
            for s in snaps {
                guard case .persistent(let pid) = s.ref, s.tabs.contains(where: Self.isWorthKeeping) else { continue }
                // Окон профиля больше нет: строки прошлого автосохранения вернули бы его при запуске вторым разом.
                if owners.insert(pid).inserted {
                    // Возврат сеанса ещё идёт: окна профиля, которые не успели открыться, не стираем — ждут вместе с закрытым.
                    for id in queuedRows(of: pid) { try db.run("UPDATE windows SET held=2 WHERE id=? AND held=0", [id]) }
                    try db.run("DELETE FROM windows WHERE held=0 AND profile_id=?", [pid])
                }
                let next = try db.query("SELECT COALESCE(MAX(sort_order), -1) + 1 AS n FROM windows WHERE held=2 AND profile_id=?", [pid]).first?.int("n") ?? 0
                let wid = try insert(s, profile: pid, order: Int(next), held: 2)
                halves[wid] = s.split
                rows.append(wid)
                try db.run("DELETE FROM windows WHERE held=2 AND profile_id=? AND sort_order<=?", [pid, Int(next) - Self.parkedLimit])
            }
        }
        guard saved != nil, !owners.isEmpty else { return }
        SplitMemory.save(halves)
        owners.forEach { parkStamps[$0] = stamp }
        parkRows[stamp, default: []] += rows
        if parkRows.count > 32, let old = parkRows.keys.first(where: { key in key != stamp && !parkStamps.values.contains(key) }) { parkRows[old] = nil }
    }

    /// «Начинать профиль с чистого окна»: ждать вкладкам незачем, но строки прошлого автосохранения закрытого профиля
    /// уходят — иначе после сбоя Kaban вернул бы окно, которое человек закрыл. Окна, что ещё возвращаются, не трогаем.
    private func forgetAutosaved(_ snaps: [WindowSnapshot]) {
        let db = BrowserApp.shared.database.db
        _ = try? db.transaction {
            for pid in Set(snaps.compactMap(\.ref.profileID)) {
                let queued = Set(queuedRows(of: pid))
                for id in try db.query("SELECT id FROM windows WHERE held=0 AND profile_id=?", [pid]).map({ $0.string("id") }) where !queued.contains(id) {
                    try db.run("DELETE FROM tabs WHERE window_id=?", [id])
                    try db.run("DELETE FROM windows WHERE id=?", [id])
                }
            }
        }
    }

    /// Сеанс, который при запуске не открывали («Открывать окна и вкладки прошлого сеанса» выключено или Kaban открыт
    /// ссылкой до возврата окон): вкладки ждут каждая в своём профиле, а не стираются первым же сохранением.
    func parkSavedSession() {
        let db = BrowserApp.shared.database.db
        if BrowserApp.shared.settings.startsClean { return }
        _ = try? db.run("UPDATE windows SET held=2 WHERE held<>2")
    }

    /// «Вернуть» после закрытия окон: окна встают из снимков, а ждавшие в базе копии убираются.
    /// Профиль за это время уже открыли, и вкладки вернулись вместе с ним, — второй раз не возвращаем.
    func undoClose(_ snaps: [WindowSnapshot], stamp: UUID, parked: Set<UUID>) {
        let back = snaps.filter { s in
            guard let id = s.ref.profileID, BrowserApp.shared.profiles.profile(id)?.state == .active else { return false }
            return !parked.contains(id) || parkStamps[id] == stamp
        }
        for id in Set(back.compactMap(\.ref.profileID)) where parked.contains(id) { forgetParked(id, stamp: stamp) }
        parkRows[stamp] = nil
        reopen(back)
    }

    /// Закрыть окна профиля насовсем (архив): вкладки ждут, пока профиль вернут и откроют.
    func parkAndCloseAll(of id: UUID) {
        let snaps = controllers.filter { $0.ref.profileID == id }.map { $0.snapshot() }
        closeAll(of: id)
        park(snaps, stamp: UUID())
    }

    /// Профили этого закрытия, чьи вкладки ждут в базе.
    func parkedProfiles(stamp: UUID) -> Set<UUID> { Set(parkStamps.filter { $0.value == stamp }.keys) }

    /// Убрать из базы копии окон, записанные этим закрытием. Вкладки, что ждали у профиля раньше (остались от прошлого
    /// закрытия, пока работало служебное окно), остаются ждать.
    private func forgetParked(_ id: UUID, stamp: UUID) {
        parkStamps[id] = nil
        let db = BrowserApp.shared.database.db
        for row in parkRows[stamp] ?? [] { _ = try? db.run("DELETE FROM windows WHERE id=? AND held=2 AND profile_id=?", [row, id]) }
        SplitMemory.prune()
    }
}

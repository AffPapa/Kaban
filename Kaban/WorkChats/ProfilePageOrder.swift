// Порядок страниц профиля в полосе панели сайтов и команды ⌘K для них — наравне с общими страницами.
// Порядок лежит в столбце `sort_order` таблицы `messenger_panels` (он там с первой версии): схема базы та же.
import AppKit

extension ProfileSidePages {
    /// Поставить страницу профиля на место `index` среди страниц её профиля (перетаскивание значка, «Поднять выше»).
    func reorder(_ id: UUID, to index: Int) {
        guard let p = panel(id) else { return }
        let before = pages(of: .persistent(p.profileID))
        var list = before
        guard let from = list.firstIndex(where: { $0.id == id }) else { return }
        let page = list.remove(at: from)
        list.insert(page, at: min(max(index, 0), list.count))
        guard list.map(\.id) != before.map(\.id) else { return }
        // Номера — подряд у всего списка: у прежних записей они могли совпадать (тогда порядок решало название).
        let db = BrowserApp.shared.database.db
        for (i, x) in list.enumerated() where x.sortOrder != i { _ = try? db.run("UPDATE messenger_panels SET sort_order=? WHERE id=?", [i, x.id]) }
        listChanged(p.profileID)
    }

    /// На шаг выше или ниже — то же с клавиатуры (пункты меню значка, «Команды» VoiceOver).
    func move(_ id: UUID, by step: Int) {
        guard let p = panel(id), let i = pages(of: .persistent(p.profileID)).firstIndex(where: { $0.id == id }) else { return }
        reorder(id, to: i + step)
    }

    /// Можно ли сдвинуть страницу на шаг: первая не поднимается, последняя не опускается.
    func canMove(_ id: UUID, by step: Int) -> Bool {
        guard let p = panel(id) else { return false }
        let list = pages(of: .persistent(p.profileID))
        return list.firstIndex { $0.id == id }.map { list.indices.contains($0 + step) } ?? false
    }

    /// ⌘K: по команде на каждую страницу профиля — видна и работает только в окне своего профиля.
    var quickOpenCommands: [QuickOpenCommand] {
        let words = ["панель сайтов", "панель", "сбоку", "колонка", "мессенджер", "этот профиль", "side panel", "web panel", "sidebar", "messenger"]
        var seen: Set<UUID> = []
        return BrowserApp.shared.windows.controllers.compactMap { $0.ref.isPrivate ? nil : $0.ref.profileID }.filter { seen.insert($0).inserted }.flatMap { pid in
            pages(of: .persistent(pid)).map { p in
                QuickOpenCommand("sidePage.own." + p.id.uuidString, ProfilePageWords.command(p), "sidebar.right",
                                 words + [p.title, URL(string: p.url)?.host ?? ""], in: .profileWindow(pid)) { ctx in
                    // Второй рубеж: чужому окну страницу не показываем, даже если команду вызвали в обход списка.
                    guard let wc = ctx.origin, wc.ref == .persistent(pid) else { AppFocus.beep(); return }
                    ProfileSidePages.shared.show(p.id, in: wc)
                }
            }
        }
    }
}

extension WorkChatsModel {
    /// Можно ли сдвинуть общую страницу на шаг в полосе значков.
    func canMove(_ id: UUID, by step: Int) -> Bool {
        store.chats.firstIndex { $0.id == id }.map { store.chats.indices.contains($0 + step) } ?? false
    }

    /// На шаг выше или ниже в полосе значков — то же, что перетаскивание, с клавиатуры.
    func moveInStrip(_ id: UUID, by step: Int) {
        guard let i = store.chats.firstIndex(where: { $0.id == id }), canMove(id, by: step) else { return }
        reorder(id, to: i + step)
    }
}

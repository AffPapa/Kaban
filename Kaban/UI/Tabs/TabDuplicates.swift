import AppKit

/// «Закрыть дубли»: вкладки окна с одним адресом — остаётся самая ранняя, остальные закрываются
/// так же, как обычно (попадают в «Недавно закрытые», вернуть можно ⇧⌘T).
enum TabDuplicates {
    /// Сколько вкладок закрылось бы и какие. Закреплённые не закрываем никогда; если в группе есть закреплённая,
    /// она и остаётся (обычные повторы закрываются). Страницы без адреса, стартовые, `kaban:` и «Настройки» — не дубли.
    @MainActor
    static func extras(in tabs: [BrowserTab]) -> [(keeper: BrowserTab, closing: [BrowserTab])] {
        var groups: [String: [BrowserTab]] = [:]
        var order: [String] = []
        for t in tabs where !t.isSettings && !t.isStartPage {
            guard let u = t.url ?? t.pendingURL, ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { continue }
            let key = u.absoluteString
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(t)
        }
        return order.compactMap { key in
            let g = groups[key] ?? []
            guard g.count > 1, let keeper = g.first(where: \.pinned) ?? g.first else { return nil }
            let closing = g.filter { $0 !== keeper && !$0.pinned }
            return closing.isEmpty ? nil : (keeper, closing)
        }
    }

    /// Текст вопроса. Список закрытых вкладок хранит не больше `ClosedTabsMemory.limit` — больше вернуть не обещаем.
    static func question(_ n: Int) -> String {
        let limit = ClosedTabsMemory.limit
        return n > limit
            ? String(localized: "Вкладок-повторов: \(n). У каждого адреса останется одна, самая ранняя. Вернуть можно будет только последние \(limit) закрытых: ⇧⌘T или «Недавно закрытые».")
            : String(localized: "Вкладок-повторов: \(n). У каждого адреса останется одна, самая ранняя. Закрытые можно вернуть: ⇧⌘T или «Недавно закрытые».")
    }

    @MainActor static func count(in tabs: [BrowserTab]) -> Int { extras(in: tabs).reduce(0) { $0 + $1.closing.count } }
}

extension BrowserWindowController {
    /// Сколько вкладок-повторов в окне.
    var duplicateCount: Int { TabDuplicates.count(in: tabs) }

    /// Спрашивает число и закрывает. Выбранная вкладка закрылась — выбирается та, что осталась вместо неё.
    func closeDuplicates() {
        let extras = TabDuplicates.extras(in: tabs)
        let n = extras.reduce(0) { $0 + $1.closing.count }
        guard n > 0 else { AppFocus.beep(); return }
        let a = NSAlert(String(localized: "Закрыть дубли?"), TabDuplicates.question(n),
                        buttons: [String(localized: "Закрыть"), String(localized: "Отмена")])
        a.whenConfirmed(in: window) { [weak self] in
            // В двух вкладках с одним адресом могут быть разные черновики: о набранном тексте — отдельный вопрос.
            UnsentTextGuard.closing(extras.flatMap(\.closing)) { self?.performCloseDuplicates(confirmed: extras.flatMap(\.closing)) }
        }
    }

    /// Закрыть пачку вкладок одной командой. Выбранная среди них — сначала выбирается та, что останется (`landing`
    /// или первая уцелевшая): иначе после каждой закрытой будилась бы следующая, которую тут же закроют.
    func closeMany(_ doomed: [BrowserTab], landing: BrowserTab?) {
        UnsentTextGuard.closing(doomed) { [weak self] in self?.closeManyNow(doomed, landing: landing) }
    }

    /// То же без вопроса о набранном тексте (его задаёт `closeMany`).
    func closeManyNow(_ doomed: [BrowserTab], landing: BrowserTab?) {
        let doomed = doomed.filter { t in tabs.contains { $0 === t } }   // пока спрашивали, часть могли закрыть
        func stays(_ t: BrowserTab) -> Bool { !doomed.contains { $0 === t } }
        if let selected = selectedTab, !stays(selected),
           let stay = landing.flatMap({ l in tabs.contains { $0 === l } && stays(l) ? l : nil }) ?? tabs.first(where: stays) {
            select(stay)
        }
        doomed.forEach(close)
    }

    /// Без вопроса (его задаёт `closeDuplicates`); для проверок.
    /// `confirmed` — вкладки, о которых спрашивали: пока вопрос висел, страницы могли уйти на другие адреса, и закрыть
    /// можно только то, что и названо в вопросе, и остаётся повтором сейчас.
    func performCloseDuplicates(confirmed: [BrowserTab]? = nil) {
        var extras = TabDuplicates.extras(in: tabs)
        if let confirmed {
            extras = extras.compactMap { e in
                let closing = e.closing.filter { t in confirmed.contains { $0 === t } }
                return closing.isEmpty ? nil : (e.keeper, closing)
            }
        }
        let selected = selectedTab
        // Выбранная вкладка — повтор: сразу выбираем ту, что остаётся вместо неё, соседей зря не будим.
        closeManyNow(extras.flatMap(\.closing), landing: extras.first { $0.closing.contains { $0 === selected } }?.keeper)
    }
}

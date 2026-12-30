// Запись панели сайтов, которая не открывается: что о ней показать человеку и как её убрать.
import AppKit

/// Запись списка страниц, которую прочесть не удалось либо которая называет хранилище, занятое профилем или другой
/// записью. В списке она лежит как была — её хранилище не сочтут ничьим, — а человек видит строку
/// «Страница не открывается: запись повреждена» и может запись убрать.
struct BrokenPage: Identifiable, Equatable {
    /// Место среди нечитаемых записей — только для показа; убирают запись по содержимому (`raw`).
    let id: Int
    /// Название из записи или сайт её адреса; пусто — в записи нет ни того, ни другого.
    let name: String
    /// Сама запись, как она лежит в списке.
    let raw: String
}

extension WorkChatStore {
    /// Длиннее название повреждённой записи не показываем: оно из файла, которому верить нельзя.
    nonisolated static let brokenNameLimit = 40

    /// Записи, которые не открываются, — для управления страницами.
    var broken: [BrokenPage] {
        unreadable.enumerated().map { BrokenPage(id: $0.offset, name: Self.brokenName($0.element), raw: Self.rawText($0.element)) }
    }

    /// Убрать запись из списка — только её: хранилище, которое она называет, не открываем и не стираем (оно может
    /// быть чужим). false — такой записи в списке уже нет.
    @discardableResult
    func dropBroken(_ page: BrokenPage) -> Bool {
        guard let i = unreadable.firstIndex(where: { Self.rawText($0) == page.raw }) else { return false }
        dropUnreadable(at: i)
        return true
    }

    nonisolated static func rawText(_ item: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: [item], options: .sortedKeys)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    /// Одна строка без управляющих знаков, не длиннее `brokenNameLimit`.
    nonisolated static func brokenName(_ item: Any) -> String {
        guard let d = item as? [String: Any] else { return "" }
        let title = (d["title"] as? String ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        var name = String(String.UnicodeScalarView(title)).trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = (d["url"] as? String).flatMap { URL(string: $0)?.host } ?? "" }
        return name.count > brokenNameLimit ? String(name.prefix(brokenNameLimit)) + "…" : name
    }
}

extension WorkChatsModel {
    var brokenPages: [BrokenPage] { store.broken }

    /// Убрать повреждённую запись. Зовёт вопрос (`SidePageAsk.removeBroken`) после ответа человека.
    func dropBroken(_ page: BrokenPage) {
        if store.dropBroken(page) { revision += 1 }
    }
}

extension SidePageAsk {
    /// Подменяется в тестах: настоящих вопросов там не показывают. Третье зовут, если человек ответил «Убрать запись».
    static var confirmBroken: (BrokenPage, NSWindow?, @escaping @MainActor () -> Void) -> Void = { page, window, yes in
        brokenAlert(page).whenConfirmed(in: window, yes)
    }

    static func brokenAlert(_ page: BrokenPage) -> NSAlert {
        NSAlert(SidePanelWords.brokenTitle(page), SidePanelWords.brokenText, buttons: [String(localized: "Убрать запись"), String(localized: "Отмена")], destructive: true)
    }

    /// «Убрать запись» у строки о повреждённой записи: вопрос, и только после «да» — запись из списка.
    static func removeBroken(_ page: BrokenPage, in window: NSWindow?) {
        confirmBroken(page, window) { WorkChatsModel.shared.dropBroken(page) }
    }
}

extension SidePanelStrip {
    /// Показ меню под кнопкой; в тестах подменяется — настоящих меню там не открывают.
    static var popUp: (NSMenu, NSView) -> Void = { menu, view in menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY), in: view) }

    /// Подсказка «+»: что он делает, а при повреждённой записи — и о ней.
    static func plusTip(canAdd: Bool, broken: Bool) -> String {
        let add = canAdd ? String(localized: "Добавить страницу") : SidePanelWords.full
        return broken ? add + "\n" + SidePanelWords.broken + ". " + String(localized: "Убрать запись — в меню этой кнопки") : add
    }

    /// Меню «+», пока в списке есть записи, которые не открываются: «Добавить страницу…», строка о повреждённой
    /// записи и «Убрать запись…» на каждую. Таких записей нет — меню нет: «+» сразу открывает лист добавления.
    static func plusMenu(in wc: BrowserWindowController?, canAdd: Bool) -> NSMenu? {
        let pages = WorkChatsModel.shared.brokenPages
        guard !pages.isEmpty else { return nil }
        let m = NSMenu()
        m.autoenablesItems = false
        let add = ClosureMenuItem(title: "Добавить страницу…") { [weak wc] in SidePageAsk.present(.add(nil), in: wc) }
        add.identifier = NSUserInterfaceItemIdentifier("side.add")
        add.isEnabled = canAdd
        if !canAdd { add.toolTip = SidePanelWords.full }
        m.addItem(add)
        m.addItem(.separator())
        m.addItem(note(SidePanelWords.broken, key: "side.broken"))
        for p in pages {
            let it = ClosureMenuItem(plain: SidePanelWords.removeBroken(p)) { [weak wc] in SidePageAsk.removeBroken(p, in: wc?.window) }
            it.identifier = NSUserInterfaceItemIdentifier("side.broken.remove")
            m.addItem(it)
        }
        return m
    }
}

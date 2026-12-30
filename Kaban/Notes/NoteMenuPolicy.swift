// Что в системном меню и жестах редактора заметок не должно быть. Заметка — личный текст: ни он, ни адрес ссылки
// в ней не уходят «наружу» без решения человека, а то, что уходит, идёт мимо прокси профиля. Поэтому убраны:
// «Найти в словаре / Искать в…», «Перевести», «Поделиться…», «Службы», «Инструменты письма», «Открыть ссылку»
// и предпросмотр ссылки (Force Click, три пальца). В окне страницы то же сделано в `BrowserTab` (`allowsLinkPreview`).
// Проверка правописания остаётся: она системная и локальная.
import AppKit

@MainActor
enum NoteMenuPolicy {
    /// Куски имени действия, по которым пункт убирается. Имена нижнего регистра.
    static let forbiddenActionParts = ["_rvmenuitemaction", "share", "sharing", "translat", "lookup", "definition", "google", "searchwith",
                                       "quicklook", "writingtool", "services", "openlink", "_openlink", "reveal", "dictation", "emoji"]
    /// Куски идентификатора пункта (нижний регистр).
    static let forbiddenIdentifierParts = ["services", "writingtools", "share", "translate", "lookup", "openlink"]

    static func isForbidden(_ item: NSMenuItem) -> Bool {
        let action = item.action.map(NSStringFromSelector)?.lowercased() ?? ""
        let identifier = item.identifier?.rawValue.lowercased() ?? ""
        if forbiddenActionParts.contains(where: action.contains) || forbiddenIdentifierParts.contains(where: identifier.contains) { return true }
        if action.contains("search"), action.contains("web") { return true }
        if let sub = item.submenu, sub === NSApp.servicesMenu { return true }
        return false
    }

    /// Убрать запрещённое, лишние разделители и пустые подменю — на месте.
    static func clean(_ menu: NSMenu) {
        for item in menu.items {
            if isForbidden(item) { menu.removeItem(item); continue }
            if let sub = item.submenu { clean(sub); if sub.items.isEmpty { menu.removeItem(item) } }
        }
        while let first = menu.items.first, first.isSeparatorItem { menu.removeItem(first) }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        var i = 1
        while i < menu.items.count {
            if menu.items[i].isSeparatorItem, menu.items[i - 1].isSeparatorItem { menu.removeItem(at: i) } else { i += 1 }
        }
    }

    /// Настройки текстового поля заметки: ничего не подставляется, не предугадывается и не отправляется системой.
    static func harden(_ v: NSTextView) {
        v.isAutomaticLinkDetectionEnabled = false
        v.isAutomaticDataDetectionEnabled = false
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false
        v.isAutomaticTextCompletionEnabled = false
        v.isGrammarCheckingEnabled = false
        v.inlinePredictionType = .no
        if #available(macOS 15.0, *) {
            v.writingToolsBehavior = .none
            v.mathExpressionCompletionType = .no
        }
    }
}

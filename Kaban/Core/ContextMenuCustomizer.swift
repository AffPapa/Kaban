import AppKit
import WebKit

/// Пункты контекстного меню страницы: «Открыть ссылку в профиле…», «Открыть в Safari».
/// Идентификаторы пунктов WebKit стабильны годами (WKMenuItemIdentifier…).
@MainActor
enum ContextMenuCustomizer {
    /// Сколько профилей показывать прямо в меню.
    static let profileLimit = 30

    /// Куски идентификатора системного пункта (нижний регистр), который ходит в сеть мимо прокси профиля или отдаёт
    /// текст и адрес страницы наружу: «Найти в словаре / Look Up» (в окошке — сетевые подсказки Siri), «Искать в Google»
    /// (открывает Safari), «Поделиться», «Перевести», «Инструменты письма», поиск по картинке, «Службы».
    /// Идентификаторы WebKit: WKMenuItemIdentifierLookUp, …SearchWeb, …ShareMenu, …Translate, …WritingTools,
    /// …RevealImage / …LookUpImage, …CopySubject остаётся (работает на этом Mac).
    static let offProxyIdentifierParts = ["lookup", "searchweb", "share", "translate", "writingtools", "revealimage", "services"]
    /// Куски имени действия (нижний регистр): пункты, которые добавляет не WebKit, а AppKit, идентификатора не имеют.
    static let offProxyActionParts = ["_rvmenuitemaction", "share", "sharing", "translat", "lookup", "searchwith", "writingtool", "services"]

    static func goesOffProxy(_ item: NSMenuItem) -> Bool {
        let identifier = item.identifier?.rawValue.lowercased() ?? ""
        let action = item.action.map(NSStringFromSelector)?.lowercased() ?? ""
        if offProxyIdentifierParts.contains(where: identifier.contains) || offProxyActionParts.contains(where: action.contains) { return true }
        if let sub = item.submenu, sub === NSApp.servicesMenu { return true }
        return false
    }

    /// У страницы с прокси убрать системные пункты, которые ходят мимо него (образец — `NoteMenuPolicy`), и лишние разделители.
    static func stripOffProxy(_ menu: NSMenu) {
        for item in menu.items {
            if goesOffProxy(item) { menu.removeItem(item); continue }
            if let sub = item.submenu { stripOffProxy(sub); if sub.items.isEmpty { menu.removeItem(item) } }
        }
        while let first = menu.items.first, first.isSeparatorItem { menu.removeItem(first) }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        var i = 1
        while i < menu.items.count {
            if menu.items[i].isSeparatorItem, menu.items[i - 1].isSeparatorItem { menu.removeItem(at: i) } else { i += 1 }
        }
    }

    static func customize(_ menu: NSMenu, tab: BrowserTab) {
        if tab.context.proxy != nil || tab.context.gate != nil { stripOffProxy(menu) }   // до своих пунктов: их правило не трогает
        NotesPlace.customize(menu, tab: tab)   // выделен текст — «В заметку»
        if tab.ref.workChatID != nil {   // рабочий чат: печать за человека, перенос страницы и ссылок в профили сюда не относятся
            // Пункт WebKit «Открыть ссылку в новом окне» шёл бы как окно скрипта — у сайта это окно входа с хранилищем
            // панели, а не вкладка профиля. Вместо него свой пункт: ссылка под мышью уходит в профиль теми же правилами,
            // что и нажатая (`openLink`). В самом окне входа пункта нет: оттуда в профиль не уходит ничего.
            for item in menu.items where item.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" {
                let at = menu.index(of: item)
                menu.removeItem(item)
                if SidePagePopup.owns(tab) { continue }
                menu.insertItem(ClosureMenuItem(plain: String(localized: "Открыть ссылку в профиле")) { [weak tab] in
                    if let tab, let link = tab.lastContextLink { WorkChatsModel.shared.openLink(link, from: tab) }
                }, at: at)
            }
            return
        }
        let ids = menu.items.map { $0.identifier?.rawValue ?? "" }
        let hasLink = ids.contains("WKMenuItemIdentifierOpenLinkInNewWindow") || ids.contains("WKMenuItemIdentifierCopyLink")
        // «Открыть ссылку в новом окне» в WebKit создаёт окно через UI-делегат — переименуем в «новой вкладке».
        for item in menu.items where item.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" {
            item.title = String(localized: "Открыть ссылку в новой вкладке")
        }
        if hasLink {
            if let wc = tab.owner as? BrowserWindowController {
                menu.insertItem(ClosureMenuItem(plain: SplitText.openLink) { [weak tab, weak wc] in
                    if let tab, let link = tab.lastContextLink { wc?.openLinkBeside(link, from: tab) }
                }, at: min(1, menu.items.count))
            }
            let others = BrowserApp.shared.profiles.active.filter { $0.id != tab.ref.profileID }
            // На тысячах профилей меню открывалось бы с заметной задержкой: здесь недавние (открытые или только что созданные), остальные — выбором с поиском.
            let profiles = others.count <= profileLimit ? others
                : Array(others.sorted { ($0.lastOpenedAt ?? $0.createdAt) > ($1.lastOpenedAt ?? $1.createdAt) }.prefix(profileLimit))
            if !profiles.isEmpty {
                let sub = NSMenu()
                for p in profiles {
                    let it = NSMenuItem(title: ProfileNameMask.title(p), action: #selector(BrowserWindowController.openLinkInProfileFromMenu(_:)), keyEquivalent: "")
                    it.representedObject = p.id
                    sub.addItem(it)
                }
                if others.count > profiles.count {
                    sub.addItem(.separator())
                    sub.addItem(ClosureMenuItem(plain: String(localized: "Выбрать другой профиль…")) { [weak tab] in
                        guard let link = tab?.lastContextLink else { return }
                        let (scope, origin, anchor) = QuickOpen.frontContext()
                        LinkInProfile.start(url: link, scope: scope, origin: origin, anchor: anchor)
                    })
                }
                menu.insertItem(.parent(String(localized: "Открыть ссылку в профиле"), sub), at: min(2, menu.items.count))
            }
        }
        QuickReplyActions.shared.customize(menu, tab: tab)   // поле ввода: быстрые ответы и «печать руками»
        // Щёлкнули по видео (WebKit добавил свои пункты про медиа) — рядом наш «Видео в отдельном окне».
        if ids.contains(where: { $0.contains("Media") || $0.contains("Video") || $0.contains("PictureInPicture") }) {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(plain: VideoWindows.shared.title(for: tab)) { [weak tab] in tab.map(VideoWindows.shared.toggle) })
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Открыть страницу в Safari"), action: #selector(BrowserWindowController.openInSafari(_:)), keyEquivalent: ""))
    }
}

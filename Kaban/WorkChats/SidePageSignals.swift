// Звук, уведомления и число непрочитанного у общей страницы панели — три отдельных решения человека.
// «Без звука» не прячет число и не отменяет уведомления; «Уведомления» выключены — страница работает и число считается.
import AppKit

extension WorkChatsModel {
    /// «Без звука»: страницу не слышно — и уже открытые окна входа этой страницы тоже.
    func setSound(_ id: UUID, muted: Bool) {
        setMuted(id, muted)
        SidePagePopup.popups(of: id).forEach { $0.tab.setMuted(muted) }
    }

    /// «Уведомления»: показывать ли плашки этой страницы. Страницу не останавливает и из аккаунта не выводит.
    func setNotifies(_ id: UUID, _ on: Bool) {
        store.update(id) { $0.notifies = on }
        revision += 1
    }

    /// «Показывать число»: число непрочитанного на значке страницы и в шапке колонки.
    func setShowsCount(_ id: UUID, _ on: Bool) {
        store.update(id) { $0.showsCount = on }
        revision += 1
    }

    /// Число для значка и шапки колонки: 0 — человек число этой страницы выключил.
    func shownUnread(_ c: WorkChat) -> Int { c.showsCount ? unread(c.id) : 0 }

    /// Уведомления страницы панели (и её окна входа) выключены человеком: плашки и звука нет (`SiteNotifications`).
    func silenced(_ tab: BrowserTab) -> Bool { tab.ref.workChatID.flatMap(store.chat)?.notifies == false }
}

/// Подсказки трёх переключателей в меню страницы.
@MainActor
enum SidePageSignalWords {
    static var mute: String { String(localized: "Страницу и её окно входа не слышно. Уведомления и число на значке остаются.") }
    static var notify: String { String(localized: "Плашки о новом на этой странице. Без них страница работает как раньше, и число на значке считается.") }
    static var count: String { String(localized: "Число непрочитанного на значке этой страницы и в шапке колонки. На значке Kaban в Dock число общее.") }
}

// Очистка истории профиля: посещённые страницы и списки, которые помнят те же адреса.
import Foundation

/// «Очистить историю» — за час, за сегодня или всю. Вместе с посещёнными страницами за тот же срок уходят недавно
/// закрытые вкладки профиля (⇧⌘T) и строки его списка загрузок: адрес закрытой вкладки и адрес, откуда скачан файл, —
/// та же история. Файлы остаются на диске. Чего по времени не разобрать (записи прежней версии без времени), уходит
/// при любой очистке.
@MainActor
enum HistoryCleanup {
    /// false — посещённые страницы остались в базе (она отказала): об успехе не сообщаем, очистку можно повторить.
    /// Списки закрытых вкладок и загрузок уходят в любом случае — они в памяти и от базы не зависят.
    @discardableResult
    static func clear(_ profileID: UUID, since: Date?) -> Bool {
        let app = BrowserApp.shared
        let cleared = app.history.clear(profileID, since: since)
        app.windows.forgetClosedTabs(of: profileID, since: since)
        app.downloads.forget(profile: profileID, since: since)
        return cleared
    }

    static var failedText: String { String(localized: "Историю очистить не удалось: база не ответила. Повторите очистку") }

    /// Слова вопроса перед очисткой всей истории: что уйдёт и что останется. `entries` — сколько записей (в списке «История»).
    nonisolated static func warning(entries: Int? = nil) -> String {
        let goes = String(localized: "Удалятся список посещённых страниц этого профиля, его недавно закрытые вкладки (⇧⌘T) и список загрузок. Вернуть их не получится. Скачанные файлы, куки и входы на сайты останутся.")
        return entries.map { String(localized: "Записей: \($0).") + " " + goes } ?? goes
    }
}

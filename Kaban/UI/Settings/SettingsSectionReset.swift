import SwiftUI

/// «Вернуть эти настройки как были»: по разделам, с возвратом. Только то, что безопасно вернуть одной кнопкой:
/// «Защита» (замок, пароли), «Копия базы» и «Прогрев» не сбрасываются никогда — их человек меняет осознанно.
/// «Вид» возвращает свой `LookReset`.
@MainActor
enum SettingsSectionReset {
    /// Ключи таблицы `settings` по разделам; пустое значение после сброса — «как после установки».
    static let keys: [SettingsTab: [String]] = [
        .general: ["restoreSession", "startsClean", "searchEngine", "searchSuggestions", "downloadsByProfile"],
        .sites: ["blocker", "cookieBanners", "externalLinkMode", "externalLinkProfile"],
        // Текст сообщения возвращается к «не показывать». Выключенные уведомления сайтов (`siteNotifications`) и скрытое
        // имя профиля (`siteNotificationProfile`) сброс не трогает: их обычное значение слабее того, что выбрал человек.
        .notifications: ["showUnread", "siteNotificationText"],
        .advanced: ["developerMode", "hibernateMin"],
    ]

    private static var db: AppDatabase { BrowserApp.shared.database }

    static func canReset(_ tab: SettingsTab) -> Bool { keys[tab] != nil }

    /// Есть что возвращать: хоть одно значение записано.
    static func isChanged(_ tab: SettingsTab) -> Bool {
        // «Настройки — отдельным окном» лежит не в таблице настроек, а в `UserDefaults`: это тоже строка раздела «Дополнительно».
        (keys[tab] ?? []).contains { db.setting($0) != nil } || tab == .advanced && SettingsPlace.opensSeparately
    }

    static func run(_ tab: SettingsTab) {
        guard let list = keys[tab] else { return }
        let done = clear(list)
        let separate = tab == .advanced && SettingsPlace.opensSeparately
        if separate { SettingsPlace.opensSeparately = false }
        refresh()
        let partly = isChanged(tab)   // что-то осталось записанным: база не приняла изменение
        guard !done.isEmpty || separate else {
            if partly { Toast.show(verbatim: notSaved, in: SettingsPlace.window, isError: true) }
            return
        }
        let message = partly ? String(localized: "Раздел «\(tab.title)» сброшен не полностью: часть настроек не записалась")
                             : String(localized: "Раздел «\(tab.title)» — как после установки")
        UndoCenter.offerReporting(message, actionName: String(localized: "возврат раздела настроек"), in: SettingsPlace.window, profiles: []) {
            let outcome = restore(done)
            if separate { SettingsPlace.opensSeparately = true }
            refresh()
            return outcome
        }
    }

    static var notSaved: String { String(localized: "Настройки не записались. Проверьте свободное место на диске.") }

    /// Убрать записи настроек. Ответ — что действительно убрано (ключ и прежнее значение): «Вернуть» возвращает только это.
    /// Настройка, которой и не было, в возврат не входит; запись, которая не прошла, сброшенной не считается.
    static func clear(_ keys: [String]) -> [(key: String, value: String)] {
        let old = keys.compactMap { k in db.setting(k).map { (key: k, value: $0) } }
        for k in keys { db.setSetting(k, nil) }
        return old.filter { db.setting($0.key) == nil }
    }

    /// Вернуть убранное сбросом. Настройку, которую человек успел поменять после сброса, не трогаем (иначе «Вернуть»
    /// стёр бы, например, только что выключенные подсказки поисковика); запись, которая не прошла, за возврат не выдаём.
    static func restore(_ done: [(key: String, value: String)]) -> UndoOutcome {
        var kept = 0, failed = 0
        for (k, v) in done {
            guard db.setting(k) == nil else { kept += 1; continue }
            db.setSetting(k, v)
            if db.setting(k) != v { failed += 1 }
        }
        if failed > 0 { return failed + kept == done.count ? .failed(notSaved) : .partial(notSaved) }
        return kept == 0 ? .restored : .partial(String(localized: "Возвращено. Изменённое после сброса оставлено как есть: \(kept)"))
    }

    /// Блокировщик включили, выключили или сбросили: правила встают на все открытые страницы сразу — и вкладки, и страницы
    /// панели, — а не со следующего перехода. Иначе щит показывал бы защиту, которой у открытой страницы ещё нет.
    /// Запрет местных адресов и экономия трафика при этом остаются (`BrowserTab.applyBlocker`).
    static func applyBlocker() {
        for t in LivePages.all { t.resetBlockerState(); t.applyBlocker(host: t.host) }
    }

    /// Показать новое там, где настройка уже «разошлась»: страницы, значки, поиск.
    private static func refresh() {
        applyBlocker()
        LivePages.applyInspector()
        UnreadCenter.shared.settingChanged()
        SettingsTabView.updateChrome()
        SettingsLive.shared.changed()
    }
}

struct SettingsSectionResetRow: View {
    let tab: SettingsTab
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        SettingRow("Обычные значения", "Только этот раздел станет таким, как сразу после установки. Вернуть можно сразу.") {
            Button("Вернуть раздел как был") { SettingsSectionReset.run(tab) }.disabled(!SettingsSectionReset.isChanged(tab))
        }
    }
}

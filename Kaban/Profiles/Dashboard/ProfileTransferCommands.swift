import AppKit

/// Профильная часть таблицы команд ⌘K (`QuickOpenCommand.all`) — то, чего нет в строке меню: перенос профилей
/// (в меню — только «Перенести профили…» и «Добавить из файла…», остальное находится по имени) и пункты меню «+»
/// и меню строки таблицы (шаблоны, новая группа, дублировать, сохранить как шаблон).
extension QuickOpenCommand {
    /// Выбранные в пульте профили, а если ничего не выбрано — все видимые строки. Читать до `ProfilesWindow.show()`:
    /// переход с «Главной» возвращает фильтр «Всех профилей», выделенное может скрыться, и цель стала бы «все строки».
    private static var targetProfiles: [UUID] {
        let m = ProfilesWindow.model
        return m.selectedVisible.isEmpty ? m.rows.map(\.id) : m.selectedVisible
    }

    /// Один выбранный в пульте профиль (для команд над одним профилем); не один — nil.
    private static var singleProfile: UUID? {
        let s = ProfilesWindow.model.selectedVisible
        return s.count == 1 ? s[0] : nil
    }

    static var profileCommands: [QuickOpenCommand] {
        let rows: [QuickOpenCommand] = [
            QuickOpenCommand("transferProfiles", String(localized: "Перенести профили…"), "square.and.arrow.up",
                             ["перенести", "экспорт", "сохранить", "csv", "kabanprofile", "transfer", "export"]) { _ in
                let ids = targetProfiles; ProfilesWindow.show(); ProfilesWindow.model.transfer(ids) },
            // Единственная команда добавления из файла: тот же выбор, что у «+» — файл профиля, таблицу и список прокси узнаёт сам.
            QuickOpenCommand("addProfilesFromFile", String(localized: "Добавить профили из файла…"), "square.and.arrow.down",
                             ["импорт", "добавить", "файл", "таблица", "csv", "txt", "список прокси", "kabanprofile", "adspower", "dolphin",
                              "import", "proxy list"]) { _ in
                ProfilesWindow.show(); ProfileImportChooser.choose() },
            QuickOpenCommand("exportProfileFiles", String(localized: "Перенести профили на другой Mac…"), "doc.badge.arrow.up",
                             ["экспорт", "kabanprofile", "export", "пароль", "зашифровать", "шифр", "encrypt", "password"]) { _ in
                let ids = targetProfiles; ProfilesWindow.show(); ProfilesWindow.model.transfer(ids, format: .kaban) },
            QuickOpenCommand("exportProfilesCSV", String(localized: "Сохранить профили таблицей (CSV)…"), "tablecells",
                             ["экспорт", "таблица", "csv", "excel", "numbers", "export"]) { _ in
                let ids = targetProfiles; ProfilesWindow.show(); ProfilesWindow.model.transfer(ids, format: .csv) },
            QuickOpenCommand("profileTemplates", String(localized: "Шаблоны профилей…"), "square.on.square.dashed",
                             ["шаблон", "шаблоны", "template"]) { _ in ProfilesWindow.show(); ProfileTemplateSheets.showManager() },
            QuickOpenCommand("newProfileGroup", String(localized: "Новая группа"), "folder.badge.plus",
                             ["группа", "папка", "group", "folder"]) { _ in ProfilesWindow.show(); ProfileGroupEditing.createAndRename() },
            QuickOpenCommand("remindProfile", String(localized: "Напомнить…"), "bell.badge",
                             ["напомнить", "напоминание", "дело", "срок", "remind", "reminder"], in: .anywhere, namesProfile: true) { c in
                let ids = c.profileID.map { [$0] } ?? ProfilesWindow.model.selectedVisible
                ProfilesWindow.show()
                if ids.isEmpty { Toast.show("Выберите профили в таблице", in: Toast.controlCenterWindow) } else { ReminderEditor.show(ids) } },
            QuickOpenCommand("editStages", String(localized: "Настроить этапы…"), "flag",
                             ["этап", "этапы", "статус", "воронка", "stage", "stages", "status"]) { _ in ProfilesWindow.show(); StageEditor.show() },
            QuickOpenCommand("dealProxies", String(localized: "Раздать прокси…"), "arrow.triangle.branch",
                             ["раздать", "назначить", "прокси", "assign", "proxy", "deal"]) { _ in
                let ids = ProfilesWindow.model.selectedVisible; ProfilesWindow.show(); ProxyAssignSheet.show(profileIDs: ids) },
            QuickOpenCommand("duplicate", String(localized: "Дублировать профиль"), "plus.square.on.square",
                             ["дублировать", "копия", "без данных", "без куки", "duplicate"]) { _ in
                guard let id = singleProfile else { AppFocus.beep(); return }
                ProfilesWindow.show(); ProfilesWindow.model.duplicate(id) },
            QuickOpenCommand("saveAsTemplate", String(localized: "Сохранить как шаблон"), "square.and.arrow.down.on.square",
                             ["шаблон", "template"]) { _ in
                guard let id = singleProfile else { AppFocus.beep(); return }
                ProfilesWindow.show(); ProfilesWindow.model.saveAsTemplate(id) },
        ]
        return rows
    }
}

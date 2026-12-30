import Foundation
import SwiftUI

/// «Мало профилей»: что в пульте показывать, пока профилей единицы. Все пороги — здесь, в одном месте.
///
/// Правило: при `quietUpTo` + 1 (9) и более активных профилях пульт полный (пустые столбцы таблицы прячутся при любом
/// числе, `autoHidden`). Пока профилей мало, прячется только пустое
/// и то, что на пяти строках ничего не даёт; всё спрятанное остаётся в меню «+», меню заголовка таблицы и меню строки,
/// а то, чем человек уже пользуется (выбранный раздел, включённый фильтр, свой список, группа), не прячется.
/// Счёт — активные профили вместе с «Личным».
enum PultScale {
    /// До стольких профилей нет постоянной кнопки «Новая группа» (кнопка «+» подписана словами всегда).
    static let labeledUpTo = 5
    /// До стольких профилей пульт «тихий»: нет «Запущенных», пустого «Архива», «Фильтра», номера на плашке.
    static let quietUpTo = 8

    /// Сколько активных профилей сейчас (вместе с «Личным»).
    @MainActor static var count: Int {
        if let fixedCount { return fixedCount }
        return BrowserApp.shared.profiles.activeCount
    }

    /// Подменяется в тестах: проверки вида «как при тысяче профилей» не заводят тысячу профилей.
    @MainActor static var fixedCount: Int?

    static func isQuiet(_ profiles: Int) -> Bool { profiles <= quietUpTo }

    // MARK: Панель инструментов

    /// Ширина раздела (таблица вместе с карточкой), с которой на панели помещаются и слова «Новый профиль», и кнопка
    /// «Столбцы», и поле поиска целиком. В окне 980 раздел — около 755 точек: там поле поиска сворачивалось в кнопку
    /// (сторож — `WPultGG1Tests.testSearchPromptIsWhole`), поэтому в тесном окне состав панели — как до KK24.
    static let roomyFrom: Double = 900

    /// Ширина раздела, с которой «Фильтр» и «Столбцы» в панели подписаны словами; уже — значок с подсказкой
    /// (иначе поле поиска сворачивается в лупу, `WPultGG1Tests.testSearchPromptIsWhole`). Окно 1440 — раздел около 1100.
    static let wordsFrom: Double = 1040

    /// Шестерёнка «Настройки» в панели над таблицей профилей — только в просторном окне: в тесном ей места нет, поле поиска
    /// свернулось бы в кнопку (`WPultGG1Tests.testSearchPromptIsWhole`). Остальные разделы ставят её сами (`ControlCenterView`);
    /// настройки всегда есть в меню слева, по ⌘, и в «Настройки…» меню Kaban.
    /// UK1: шестерёнку во всех разделах ставит одно место — `PultSidePanelView` (правило `showsGear`), поэтому панель таблицы
    /// профилей её больше не рисует: иначе она стояла то в общей группе, то одна справа.
    static func showsSettingsButton(roomy: Bool) -> Bool { false }

    /// Шестерёнка «Настройки» в строке окна пульта: всегда на одном месте — в начале кнопок раздела, рядом с «Панелью сайтов».
    /// На самих «Настройках» её нет; над таблицей профилей — только в просторном окне (поле поиска остаётся целым).
    static func showsGear(pane: ControlPane, table: Bool, width: Double) -> Bool {
        if table { return width >= roomyFrom }
        return pane != .settings
    }

    /// Кнопка «+» со словами «Новый профиль». В просторном окне — при любом числе профилей: освоенная кнопка не
    /// превращается в значок, когда профилей стало больше. В тесном окне слова уступают место полю поиска, как только
    /// на панели появляется «Фильтр» (с девятого профиля).
    static func plusHasTitle(_ profiles: Int, roomy: Bool = true, filterActive: Bool = false, lists: Int = 0) -> Bool {
        roomy || !showsFilter(profiles, filterActive: filterActive, lists: lists)
    }

    /// Кнопки панели над таблицей профилей, слева направо.
    enum BarItem: String, CaseIterable { case homeCustomize, filter, columns, card, newProfile }

    /// Состав панели при таком числе профилей. Правило роста: с числом профилей кнопки только добавляются (слева от
    /// «Карточки профиля»), ни одна не пропадает и не меняет подпись; «Новый профиль» — всегда последняя, у поиска.
    static func toolbar(_ profiles: Int, filterActive: Bool = false, lists: Int = 0, home: Bool = false, roomy: Bool = true) -> [BarItem] {
        var items: [BarItem] = home ? [.homeCustomize] : []
        if showsFilter(profiles, filterActive: filterActive, lists: lists) { items.append(.filter) }
        if showsColumnsButton(profiles, lists: lists, roomy: roomy) { items.append(.columns) }
        return items + [.card, .newProfile]
    }

    /// Кнопка «Столбцы»: на восьми строках хватает меню заголовка таблицы (оно есть всегда). Свои списки её возвращают:
    /// список помнит свои столбцы. В тесном окне кнопки нет — столбцы настраиваются меню заголовка.
    static func showsColumnsButton(_ profiles: Int, lists: Int, roomy: Bool = true) -> Bool { roomy && (!isQuiet(profiles) || lists > 0) }

    /// Кнопка «Фильтр»: на восьми строках отбирать нечего. Включённый фильтр и свои списки её возвращают.
    static func showsFilter(_ profiles: Int, filterActive: Bool, lists: Int) -> Bool {
        !isQuiet(profiles) || filterActive || lists > 0
    }

    /// Подсказка в поле поиска: полная — когда есть что искать. Длиннее нельзя: в окне 980 она обрежется.
    /// На «Главной» кнопок наверху на одну больше, поле уже — и подсказка короче.
    static func searchPrompt(_ profiles: Int, home: Bool = false) -> String {
        if isQuiet(profiles) { return String(localized: "Поиск") }
        return home ? String(localized: "Имя или прокси") : String(localized: "Имя, аккаунт, прокси")
    }

    // MARK: Таблица профилей блоком на «Главной»

    /// Поле поиска над таблицей-блоком «Главной»: до пяти профилей все строки и так перед глазами. Набранный поиск
    /// поле не прячет; поиск по всему — «Найти» (⌘K) в строке окна — есть всегда.
    static func showsHomeSearch(_ profiles: Int, searching: Bool) -> Bool { profiles > labeledUpTo || searching }

    /// Что стоит в строке над таблицей-блоком «Главной». Пусто — строки нет совсем: у новичка с одним–пятью профилями
    /// над таблицей нет ни поиска, ни «Фильтра», ни «Столбцов» (столбцы — в меню заголовка таблицы). Правило роста то же,
    /// что у панели «Всех профилей»: с числом профилей кнопки только добавляются.
    enum HomeBarItem: String, CaseIterable { case search, filter, columns }
    static func homeBar(_ profiles: Int, searching: Bool = false, filterActive: Bool = false, lists: Int = 0) -> [HomeBarItem] {
        var items: [HomeBarItem] = []
        if showsHomeSearch(profiles, searching: searching || filterActive) { items.append(.search) }
        if showsFilter(profiles, filterActive: filterActive, lists: lists) { items.append(.filter) }
        if showsColumnsButton(profiles, lists: lists) { items.append(.columns) }
        return items
    }

    /// «Первые шаги» — новичку: набралось девять профилей — он уже разобрался. `on` — включены и не закрыты.
    static func showsFirstSteps(_ profiles: Int, on: Bool) -> Bool { on && isQuiet(profiles) }

    /// Напоминание о копии базы: от девяти профилей (у новичка с двумя копировать нечего, и «Первые шаги» заняты).
    static func showsBackupReminder(_ profiles: Int) -> Bool { !isQuiet(profiles) }

    // MARK: Боковое меню

    /// «Открытые»: пока все профили видны в одной таблице, отдельный раздел не нужен. Выбранный — остаётся.
    static func showsRunning(_ profiles: Int, selected: Bool) -> Bool { !isQuiet(profiles) || selected }

    /// «Архив»: пустой не показывается; появляется с первым профилем в архиве. Выбранный — остаётся.
    static func showsArchive(_ profiles: Int, archived: Int, selected: Bool) -> Bool {
        !isQuiet(profiles) || archived > 0 || selected
    }

    /// Постоянная кнопка «Новая группа» под боковым меню (в меню «+» она есть всегда).
    static func showsNewGroupButton(_ profiles: Int, groups: Int) -> Bool { profiles > labeledUpTo || groups > 0 }

    /// «Этапы» со счётчиками: на восьми строках этап виден в самой таблице. Выбранный — остаётся.
    static func showsStages(_ profiles: Int, selected: Bool) -> Bool { !isQuiet(profiles) || selected }

    // MARK: Таблица профилей

    /// Столбцы, которые прячутся сами, пока в них нечего показать.
    static let dataColumns = ["accounts", "group", "tags", "status"]

    /// Что есть в базе для столбцов таблицы профилей.
    struct ColumnData: Equatable {
        var accounts = false, groups = false, tags = false, statuses = false

        func has(_ column: String) -> Bool {
            switch column {
            case "accounts": accounts
            case "group": groups
            case "tags": tags
            case "status": statuses
            default: true
            }
        }
    }

    /// Какие столбцы спрятать самим: в столбце пусто во всей базе, и человек видимость этого столбца
    /// не менял (`untouched`). Включил столбец сам — он не прячется никогда; появилось первое значение — столбец вернулся.
    static func autoHidden(data: ColumnData, untouched: (String) -> Bool) -> [String] {
        dataColumns.filter { !data.has($0) && untouched($0) }
    }

    @MainActor private static var counted: (store: ObjectIdentifier, version: Int, accounts: Int, data: ColumnData)?

    /// Собрать `ColumnData`. Зовётся на каждую перерисовку таблицы: проход по профилям — только когда они менялись.
    @MainActor static func columnData() -> ColumnData {
        let store = BrowserApp.shared.profiles, cache = ProfileListCache.shared
        let accounts = cache.accounts, id = ObjectIdentifier(store)
        if let c = counted, c.store == id, c.version == store.version, c.accounts == cache.accountReloads { return c.data }
        let list = store.profiles
        let data = ColumnData(accounts: !accounts.isEmpty && list.contains { $0.state == .active && accounts[$0.id] != nil },
                              groups: !cache.groups.isEmpty,
                              tags: !cache.tags.isEmpty,
                              statuses: list.contains { $0.state == .active && !$0.status.trimmingCharacters(in: .whitespaces).isEmpty })
        counted = (id, store.version, cache.accountReloads, data)
        return data
    }

    // MARK: Окно профиля

    /// Номер профиля («· #37») на плашке окна и в меню «Окно»: при нескольких профилях он ничего не добавляет к имени.
    static func showsNumber(_ profiles: Int) -> Bool { !isQuiet(profiles) }
}

/// Кнопка панели над таблицей: просторно — значок со словом, тесно — один значок (слово остаётся в подсказке и для VoiceOver).
struct PultBarLabelStyle: LabelStyle {
    let titled: Bool

    func makeBody(configuration: Configuration) -> some View {
        if titled { Label(configuration) .labelStyle(.titleAndIcon) } else { Label(configuration).labelStyle(.iconOnly) }
    }
}

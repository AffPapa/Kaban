// Верх раздела «Прокси» в строке окна (K6, единый верх `PaneTop`): фильтр, «Проверить», «Раздать профилям…»,
// «+ Прокси» и поиск. Отдельным файлом, чтобы `ProxiesWindow.swift` менялся одной строкой.
import AppKit
import SwiftUI

extension ProxiesView {
    /// `words` — раздел широкий, у «Проверить» видно слово; `hasRows` — в таблице есть строки.
    static func top(_ model: ProxiesModel, words: Bool, hasRows: Bool) -> PaneTop {
        let filtered = model.state != .all || model.project != nil, some = !model.selection.isEmpty
        return PaneTop(
            search: .init(Binding(get: { model.query }, set: { model.query = $0 }), prompt: String(localized: "Поиск")),
            create: .button(String(localized: "Прокси"), help: String(localized: "Добавить прокси: вставьте одну строку или целый список")) { model.adding = true },
            items: [
                // Отбор включён — значок залит: в узком окне слов у кнопки нет.
                .menu(model.filterTitle, symbol: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                      help: String(localized: "Показать прокси по состоянию или одного проекта")) { PaneTop.menu(filterRows(model)) },
                .button(some ? String(localized: "Проверить") : String(localized: "Проверить все"), symbol: "checkmark.shield",
                        help: some ? String(localized: "Проверить выбранные прокси") : String(localized: "Проверить все прокси: IP, страна, задержка"),
                        titled: words, enabled: hasRows) {
                    model.check(model.selection.isEmpty ? model.rows.map(\.id) : Array(model.selection))
                },
                // Значок раздачи без слова не угадать — слово остаётся и в узком окне.
                .button(String(localized: "Раздать профилям…"), symbol: "person.2.badge.gearshape",
                        help: String(localized: "Раздать прокси профилям: каждому свой или по очереди"),
                        titled: true, enabled: !BrowserApp.shared.proxies.proxies.isEmpty) {
                    ProxyAssignSheet.show(profileIDs: [], proxyIDs: Array(model.selection))
                },
            ])
    }

    /// Меню фильтра: состояние и, если проекты есть, проект. Собирается при нажатии.
    static func filterRows(_ model: ProxiesModel) -> [PaneTop.Row] {
        var rows: [PaneTop.Row] = [.header(String(localized: "Состояние"))]
        rows += ProxyStateFilter.allCases.map { f in .item(f.title, on: model.state == f) { model.state = f } }
        let projects = model.projects
        if !projects.isEmpty {
            rows += [.header(String(localized: "Проект")), .item(String(localized: "Все проекты"), on: model.project == nil) { model.project = nil }]
            rows += projects.map { p in .item(p, on: model.project == p) { model.project = p } }
        }
        return rows
    }
}

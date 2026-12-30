import AppKit
import SwiftUI

// Таблица раздела «Профили» — на системной `NSTableView`, а не на `Table` из SwiftUI: та на каждое изменение проходит
// все строки (на 5000 профилей сортировка 250–300 мс вместо 60). Здесь спрашиваются только видимые строки, ячейки
// рисуют себя сами. Цифры — `docs/redesign/записки/T1-своя-таблица.md`.

/// Столбец таблицы профилей.
struct ProfileGridColumn {
    let id: String
    let title: String
    let min: CGFloat
    let ideal: CGFloat
    let max: CGFloat
    /// Имя столбца в записи сортировки (`ProfileViewMemory`); nil — по столбцу не сортируют.
    let sortKey: String?

    static let unlimited: CGFloat = 100_000
    /// Наименьшая ширина столбца, которому её не задавали (как у таблицы SwiftUI).
    static let defaultMin: CGFloat = 10

    /// «Прокси» не растягивается на полокна («Без прокси» не нужно 650 точек): остаток отходит «Группе», «Тегам» и «Профилю».
    static let proxyMax: CGFloat = 280

    @MainActor static let all: [ProfileGridColumn] = [
        .init(id: "number", title: String(localized: "№"), min: 30, ideal: 38, max: 60, sortKey: "number"),
        .init(id: "name", title: String(localized: "Профиль"), min: 170, ideal: 230, max: unlimited, sortKey: "name"),
        .init(id: "launch", title: String(localized: "Открыть"), min: 56, ideal: 60, max: 68, sortKey: nil),
        .init(id: "accounts", title: String(localized: "Аккаунты"), min: 80, ideal: 170, max: unlimited, sortKey: "accounts"),
        .init(id: "proxy", title: ProxyWords.single, min: 110, ideal: 170, max: proxyMax, sortKey: "proxy"),
        .init(id: "group", title: String(localized: "Группа"), min: 90, ideal: 140, max: unlimited, sortKey: "group"),
        .init(id: "tags", title: String(localized: "Теги"), min: 50, ideal: 110, max: unlimited, sortKey: "tags"),
        .init(id: "status", title: String(localized: "Этап"), min: 70, ideal: 96, max: unlimited, sortKey: "status"),
        .init(id: "note", title: String(localized: "Заметка"), min: defaultMin, ideal: 140, max: unlimited, sortKey: "note"),
        .init(id: "lastOpened", title: String(localized: "Открывался"), min: defaultMin, ideal: 110, max: unlimited, sortKey: "lastOpened"),
    ]

    /// Столбец, который нельзя спрятать.
    static let alwaysShown = "name"

    /// Спрятан ли столбец при таком выборе человека (и спрятанном нами поверх него, см. `ProfilesTableColumns.shown`).
    static func isHidden(_ id: String, in c: TableColumnCustomization<ProfileRow>) -> Bool {
        guard id != alwaysShown else { return false }
        switch c[visibility: id] {
        case .hidden: return true
        case .visible: return false
        default: return ProfilesTableColumns.hiddenByDefault.contains(id)
        }
    }
}

/// Порядок и ширины столбцов между запусками (видимость — отдельно, в `ProfilesTableColumns.key`: её записала ещё 1.0).
struct ProfileGridLayout: Codable, Equatable {
    var order: [String] = []
    var widths: [String: CGFloat] = [:]

    static let key = "profiles.table.own.layout.v1"

    static func load(_ defaults: UserDefaults = .standard) -> ProfileGridLayout {
        guard let data = defaults.data(forKey: key), let l = try? JSONDecoder().decode(ProfileGridLayout.self, from: data) else {
            // Первый показ после 1.0: ширины — те, что человек выставил там.
            return ProfileGridLayout(order: [], widths: inheritedWidths(defaults.data(forKey: ProfilesTableColumns.key)))
        }
        return l
    }

    /// Ширины столбцов из записи версии 1.0 (`ProfilesTableColumns.key`, таблица SwiftUI): в ней подряд идут пары
    /// «имя столбца» и «его состояние» (`{"base":{"explicit":{"_0":"name"}}}, {"currentWidth":404,…}`).
    /// Запись чужая, без обещаний о формате: не разобралась — ширины будут обычные.
    static func inheritedWidths(_ data: Data?) -> [String: CGFloat] {
        guard let data, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let states = root["perColumnState"] as? [Any] else { return [:] }
        var out: [String: CGFloat] = [:]
        var i = 0
        while i + 1 < states.count {
            defer { i += 2 }
            guard let base = (states[i] as? [String: Any])?["base"] as? [String: Any],
                  let id = (base["explicit"] as? [String: Any])?["_0"] as? String,
                  let w = (states[i + 1] as? [String: Any])?["currentWidth"] as? Double, w >= 10, w < 5000 else { continue }
            out[id] = CGFloat(w)
        }
        return out
    }

    func save(_ defaults: UserDefaults = .standard) {
        if order.isEmpty, widths.isEmpty { defaults.removeObject(forKey: Self.key); return }
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// Порядок столбцов: запомненный, а чего в записи нет (новый столбец) — на своём обычном месте после соседа слева.
    func ordered(_ ids: [String]) -> [String] {
        // Повтор в записи (испорченный список) берётся один раз: иначе порядок вышел бы длиннее таблицы,
        // и перестановка столбца ушла бы за её край.
        var met = Set<String>()
        var out = order.filter { ids.contains($0) && met.insert($0).inserted }
        for (i, id) in ids.enumerated() where !out.contains(id) {
            let before = ids[..<i].last { out.contains($0) }
            let at = before.flatMap { out.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            out.insert(id, at: at)
        }
        return out
    }
}

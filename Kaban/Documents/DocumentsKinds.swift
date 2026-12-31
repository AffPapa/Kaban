// Два типа документов и два раздела пульта: «Таблицы» и «Документы» (тексты, PDF, прочие файлы). Порядок списка.
// Чистые правила без интерфейса: что куда относится, в каком разделе показывается, как сортируется, что запоминается.
import Foundation

/// Тип документа, как его видит человек: таблица или документ.
enum DocGroup: String, CaseIterable, Sendable {
    case sheets, docs

    /// Расширения файлов-таблиц: такой файл — «Таблица», даже когда Kaban его только показывает.
    static let sheetExtensions: Set<String> = ["xls", "xlsx", "numbers", "csv", "tsv", "ods"]

    static func of(_ c: DocCard) -> DocGroup {
        switch c.kind {
        case .sheet: .sheets
        case .text: .docs
        case .file: sheetExtensions.contains(c.ext.lowercased()) ? .sheets : .docs
        }
    }

    var title: String {
        switch self {
        case .sheets: String(localized: "Таблицы")
        case .docs: String(localized: "Документы")
        }
    }

    /// Раздел пульта этого типа (S13): таблицы и документы лежат в одном хранилище, а показываются в разных разделах.
    var pane: ControlPane { self == .sheets ? .sheets : .documents }
    var section: ControlSection { self == .sheets ? .sheets : .documents }
    /// Что создаёт «+» раздела.
    var kind: DocKind { self == .sheets ? .sheet : .text }
    var filter: DocFilter { self == .sheets ? .sheets : .docs }
}

extension ControlPane {
    /// Тип документов раздела; nil — раздел не про документы.
    var docGroup: DocGroup? {
        switch self {
        case .documents: .docs
        case .sheets: .sheets
        default: nil
        }
    }
}

/// Какой тип отдаёт список модели. В пульте тип задаёт раздел («Документы» или «Таблицы»); «Все» — для общих списков.
enum DocFilter: String, CaseIterable, Identifiable, Sendable {
    case all, docs, sheets

    var id: String { rawValue }
    var group: DocGroup? { self == .all ? nil : (self == .sheets ? .sheets : .docs) }
    var title: String { group?.title ?? String(localized: "Все") }
}

/// Порядок списка. Закреплённые при любом порядке стоят сверху.
enum DocSort: String, CaseIterable, Identifiable, Sendable {
    case modified, title, created

    var id: String { rawValue }
    var title: String {
        switch self {
        case .modified: String(localized: "По изменению")
        case .title: String(localized: "По названию")
        case .created: String(localized: "По дате создания")
        }
    }
}

enum DocShelf {
    static let filterKey = "documents.filter", sortKey = "documents.sort"

    static func savedFilter(_ d: UserDefaults = .standard) -> DocFilter { d.string(forKey: filterKey).flatMap(DocFilter.init) ?? .all }
    static func savedSort(_ d: UserDefaults = .standard) -> DocSort { d.string(forKey: sortKey).flatMap(DocSort.init) ?? .modified }

    /// Список в нужном порядке. `created` — когда документ появился в Kaban; нет даты — берётся дата изменения.
    static func sorted(_ cards: [DocCard], by sort: DocSort, created: (DocCard) -> Date? = { _ in nil }) -> [DocCard] {
        let born: [UUID: Date] = sort == .created ? Dictionary(cards.map { ($0.id, created($0) ?? $0.modified) }, uniquingKeysWith: { a, _ in a }) : [:]
        return cards.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            switch sort {
            case .title:
                let order = a.title.localizedStandardCompare(b.title)
                if order != .orderedSame { return order == .orderedAscending }
            case .created:
                let (x, y) = (born[a.id] ?? a.modified, born[b.id] ?? b.modified)
                if x != y { return x > y }
            case .modified: break
            }
            return a.modified != b.modified ? a.modified > b.modified : a.id.uuidString < b.id.uuidString
        }
    }

    /// Разделы списка при «Все»: сначала таблицы, потом документы; пустой раздел не показывается.
    static func sections(_ cards: [DocCard]) -> [(group: DocGroup, cards: [DocCard])] {
        DocGroup.allCases.compactMap { g in
            let part = cards.filter { DocGroup.of($0) == g }
            return part.isEmpty ? nil : (g, part)
        }
    }

    /// Подпись документа в быстром поиске ⌘K: таблица названа таблицей, остальное — документом своего вида.
    static func quickSubtitle(_ c: DocCard) -> String {
        DocGroup.of(c) == .sheets ? DocWords.kind(c) : String(localized: "Документ · \(DocWords.kind(c))")
    }
}

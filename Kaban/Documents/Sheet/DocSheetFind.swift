import Foundation

/// Поиск по листу таблицы: чистые функции без интерфейса, работают на любом потоке.
/// Большой лист `DocSheetController` ищет ими в стороне, по снимку ячеек; после правки — перепроверяет только сменившиеся ячейки.
enum DocSheetFind {
    /// Показанный в ячейке текст содержит искомое (без учёта регистра и надстрочных знаков).
    static func matches(_ cell: DocCell, _ needle: String, _ locale: DocLocale) -> Bool {
        DocShow.text(cell, locale).range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Все места листа с искомым, по порядку строк и столбцов. nil — поиск отменили.
    static func scan(_ cells: [CellRef: DocCell], _ needle: String, _ locale: DocLocale,
                     isCancelled: () -> Bool = { Task.isCancelled }) -> [CellRef]? {
        var out: [CellRef] = [], seen = 0
        for (ref, cell) in cells {
            seen += 1
            if seen & 1023 == 0, isCancelled() { return nil }
            if matches(cell, needle, locale) { out.append(ref) }
        }
        return out.sorted()
    }

    /// Прежние находки с поправкой на сменившиеся ячейки: итог тот же, что у нового поиска по всему листу.
    static func patched(_ hits: [CellRef], changed: Set<CellRef>, in cells: [CellRef: DocCell], _ needle: String, _ locale: DocLocale) -> [CellRef] {
        let add = changed.filter { ref in cells[ref].map { matches($0, needle, locale) } ?? false }.sorted()
        var out: [CellRef] = [], k = 0
        out.reserveCapacity(hits.count + add.count)
        for h in hits where !changed.contains(h) {
            while k < add.count, add[k] < h { out.append(add[k]); k += 1 }
            out.append(h)
        }
        out.append(contentsOf: add[k...])
        return out
    }
}

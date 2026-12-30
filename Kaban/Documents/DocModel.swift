import AppKit
import SwiftUI

/// Общий каркас раздела «Документы»: что такое таблица и текст, пока они открыты. Хранение, вид, форматы файлов
/// и формулы — в соседних файлах. Ничего здесь не ходит ни в сеть, ни на диск.

/// Что за документ в списке. `file` — чужой файл, который можно только смотреть.
enum DocKind: String, Codable, Sendable, CaseIterable { case sheet, text, file }

/// Место ячейки: строка и столбец с нуля («B3» — строка 2, столбец 1).
struct CellRef: Hashable, Codable, Sendable, Comparable {
    var row: Int
    var column: Int
    init(_ row: Int, _ column: Int) { self.row = row; self.column = column }
    static func < (a: Self, b: Self) -> Bool { (a.row, a.column) < (b.row, b.column) }
}

/// Значение ячейки. Дата — число дней от 30.12.1899, как в Excel; что это дата, говорит вид ячейки.
enum DocValue: Equatable, Codable, Sendable {
    case empty, text(String), number(Double), bool(Bool)
    /// «#DIV/0!», «#REF!»: пишется так же, как в Excel.
    case error(String)
}

struct DocCellStyle: Equatable, Hashable, Codable, Sendable {
    enum Format: String, Codable, Sendable { case general, number, percent, money, date, dateTime, checkbox, text }
    enum Align: String, Codable, Sendable { case natural, left, center, right }
    var format = Format.general
    /// Знаков после запятой; nil — сколько нужно.
    var decimals: Int?
    /// Значок валюты для `money`.
    var currency: String?
    var bold = false
    var italic = false
    var align = Align.natural
    /// Заливка и цвет текста: «RRGGBB»; nil — обычные цвета темы.
    var fill: String?
    var color: String?
    /// Вид числа, как он записан в чужом файле («h:mm», «#,##0 "шт."»); nil — обычный для `format`. Нужен, чтобы файл
    /// вернулся наружу таким же. Менять при смене вида не надо: не совпал с `format` — не действует (`DocNumberFormat.code`).
    var pattern: String?
    static let plain = DocCellStyle()
}

struct DocCell: Equatable, Codable, Sendable {
    /// Формула без «=», английские имена и запятые, как в файле Excel; nil — просто значение.
    var formula: String?
    /// Значение или последний итог формулы.
    var value = DocValue.empty
    var style = DocCellStyle.plain
    var isBlank: Bool { formula == nil && value == .empty && style == .plain }
}

struct DocSheet: Equatable, Codable, Sendable {
    var name: String
    var cells: [CellRef: DocCell] = [:]
    /// Ширина столбца в точках; нет — обычная.
    var widths: [Int: Double] = [:]
    /// Сколько верхних строк стоит на месте при прокрутке.
    var frozenRows = 0
    /// Строка → профиль Kaban. Только ссылка: в профиль ничего не пишется.
    var profiles: [Int: UUID] = [:]
    /// Живые столбцы: в связанных строках значение берётся из профиля (`DocLive`).
    var live: [Int: DocLiveColumn] = [:]

    /// Занятая часть листа: последняя строка и последний столбец с чем-то, плюс один.
    var used: (rows: Int, columns: Int) {
        var r = 0, c = 0
        for k in cells.keys { r = max(r, k.row + 1); c = max(c, k.column + 1) }
        return (r, c)
    }
    subscript(_ ref: CellRef) -> DocCell {
        get { cells[ref] ?? DocCell() }
        set { cells[ref] = newValue.isBlank ? nil : newValue }
    }
}

extension DocSheet {
    /// Нового поля в старой записи нет, а незнакомый вид столбца — просто обычный столбец: документ всё равно открывается.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        cells = try c.decode([CellRef: DocCell].self, forKey: .cells)
        widths = try c.decodeIfPresent([Int: Double].self, forKey: .widths) ?? [:]
        frozenRows = try c.decodeIfPresent(Int.self, forKey: .frozenRows) ?? 0
        profiles = try c.decodeIfPresent([Int: UUID].self, forKey: .profiles) ?? [:]
        live = (try? c.decodeIfPresent([Int: String].self, forKey: .live))?.compactMapValues(DocLiveColumn.init) ?? [:]
    }
}

struct DocBook: Equatable, Codable, Sendable {
    var sheets: [DocSheet]
    init(sheets: [DocSheet] = [DocSheet(name: "1")]) { self.sheets = sheets }
}

/// Что не перенеслось при открытии или сохранении: готовые слова для человека («графики», «макросы»).
struct DocLoss: Equatable, Sendable {
    var items: [String] = []
    var isEmpty: Bool { items.isEmpty }
}

enum DocFileError: Error, Equatable {
    case unsupported, damaged, tooBig, locked
}

/// Открытая таблица. Правит сетка, сохраняет хранилище; любая правка кончается `touch()`.
@MainActor
final class DocBookModel: ObservableObject {
    var book: DocBook
    let undo = UndoManager()
    @Published private(set) var revision = 0
    var onChange: () -> Void = {}
    /// Дописать начатую правку ячейки в книгу. Ставит сетка; звать перед сохранением при выходе и запирании.
    var finishEditing: @MainActor () -> Void = {}
    /// Кто сейчас показывает и считает эту таблицу (сетка); нужен отмене, которая пережила закрытие сетки.
    weak var editor: AnyObject?
    init(_ book: DocBook) { self.book = book }
    func touch() { revision += 1; onChange() }
}

/// Открытый текст: общее хранилище, его же показывает редактор.
@MainActor
final class DocTextModel: ObservableObject {
    let storage: NSTextStorage
    let undo = UndoManager()
    @Published private(set) var revision = 0
    var onChange: () -> Void = {}
    init(_ text: NSAttributedString) { storage = NSTextStorage(attributedString: text) }
    func touch() { revision += 1; onChange() }
}

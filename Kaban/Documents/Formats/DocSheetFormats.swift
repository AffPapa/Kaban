import Foundation

/// Таблицы из файлов и в файлы. Работа тяжёлая: звать не с главного потока (`Task.detached`); отмена задачи обрывает чтение.
/// Ничего не ходит в сеть и не пишет на диск; ссылки, связи с другими файлами и макросы не исполняются и не сохраняются.
enum DocSheetFormats {
    nonisolated static let readable = ["xlsx", "csv", "tsv", "ods"]
    nonisolated static let writable = ["xlsx", "csv"]

    /// Свои пределы, больше, чем у импорта профилей (`XlsxLimits.standard`).
    nonisolated static let limits = XlsxLimits(fileBytes: 100 << 20, entryBytes: 256 << 20, totalBytes: 400 << 20, rows: 200_000,
                                               cells: 1_500_000, textBytes: 128 << 20)

    nonisolated static func read(_ data: Data, ext: String) throws -> (book: DocBook, loss: DocLoss) {
        try read(data, ext: ext, limits: limits)
    }

    nonisolated static func read(_ data: Data, ext: String, limits: XlsxLimits) throws -> (book: DocBook, loss: DocLoss) {
        guard data.count <= limits.fileBytes else { throw DocFileError.tooBig }
        do {
            var (book, loss) = switch ext {
            case "xlsx", "xlsm": try DocXlsxReader.read(data, limits: limits)
            case "ods": try DocOdsReader.read(data, limits: limits)
            case "csv", "tsv": try DocCsv.read(data, tab: ext == "tsv", limits: limits)
            default: throw DocFileError.unsupported
            }
            // Файлы, собранные программами, бывают с формулами без итогов: без пересчёта на их месте было бы пусто.
            if book.sheets.contains(where: { $0.cells.values.contains { $0.formula != nil && $0.value == .empty } }) {
                DocFormula.recalculate(&book)
            }
            return (book, loss)
        } catch let e as XlsxError {
            throw switch e {
            case .legacyOrProtected: DocFileError.locked
            case .notSpreadsheet, .unsupported: DocFileError.unsupported
            case .damaged: DocFileError.damaged
            case .tooBig: DocFileError.tooBig
            }
        }
    }

    /// Архив с проверкой на раздутость: настоящие листы сжимаются в 10–50 раз, а не в сотни.
    nonisolated static func archive(_ data: Data, limits: XlsxLimits) throws -> XlsxZip {
        let zip = try XlsxZip(data, limits: limits)
        guard !zip.entries.values.contains(where: { $0.size > 16 << 20 && $0.size / max($0.packed, 1) > 200 }) else { throw DocFileError.tooBig }
        return zip
    }

    nonisolated static func write(_ book: DocBook, ext: String) throws -> (data: Data, loss: DocLoss) {
        try write(book, ext: ext, sheet: 0)
    }

    /// `sheet` — какой лист уйдёт в .csv (в этом формате лист один); для .xlsx не важен.
    nonisolated static func write(_ book: DocBook, ext: String, sheet: Int) throws -> (data: Data, loss: DocLoss) {
        switch ext {
        case "xlsx": try DocXlsxWriter.write(book)
        case "csv": try DocCsv.write(book, sheet: sheet)
        default: throw DocFileError.unsupported
        }
    }

    /// Расчёт перед записью упёрся в предел работы: в файл уходят прежние итоги — это называется словами,
    /// и человека спрашивают до записи. `sheet` — лист, который пишется один (.csv); nil — вся книга.
    nonisolated static func noting(_ report: DocFormula.Report, sheet: Int? = nil, in got: (data: Data, loss: DocLoss)) -> (data: Data, loss: DocLoss) {
        let n = sheet.map { report.unfinished[$0]?.count ?? 0 } ?? report.unfinished.values.reduce(0) { $0 + $1.count }
        guard n > 0 else { return got }
        var got = got
        got.loss.items.insert(String(localized: "недосчитанные формулы (\(n)): в файле останутся прежние итоги"), at: 0)
        return got
    }
}

/// Потери без повторов, в порядке появления.
struct DocLossList {
    private(set) var items: [String] = []
    mutating func add(_ s: String) { if !items.contains(s) { items.append(s) } }
    mutating func add(_ s: String, if condition: Bool) { if condition { add(s) } }
    var loss: DocLoss { DocLoss(items: items) }

    // Слова, общие для нескольких форматов.
    static var charts: String { String(localized: "графики") }
    static var pictures: String { String(localized: "картинки и фигуры") }
    static var macros: String { String(localized: "макросы") }
    static var notes: String { String(localized: "примечания к ячейкам") }
    static var merged: String { String(localized: "объединение ячеек") }
    static var hiddenSheets: String { String(localized: "скрытые листы: открыты как обычные") }
    static var hiddenRows: String { String(localized: "скрытые строки и столбцы: показаны как обычные") }
    static var frozenColumns: String { String(localized: "закрепление столбцов") }
    static var links: String { String(localized: "ссылки в ячейках: остался только текст") }
    static var richText: String { String(localized: "оформление части текста внутри ячейки") }
    static var conditional: String { String(localized: "условное оформление") }
    static var validation: String { String(localized: "списки выбора и проверка ввода") }
}

/// Счёт прочитанного против пределов — общий для всех листов книги.
struct DocBudget {
    let limits: XlsxLimits
    private var cells = 0, blanks = 0, text = 0
    /// Пустых ячеек с одним лишь видом: дальше они отбрасываются молча, а не раздувают книгу.
    static let maxBlanks = 100_000

    init(_ limits: XlsxLimits) { self.limits = limits }

    /// Сначала число ячеек, потом текст: длина, умноженная на число повторов из файла, могла не поместиться в `Int`.
    /// Свой числовой вид («# ##0,00 ₽») считается тоже: в рабочей копии он записан у каждой ячейки заново.
    mutating func take(_ cell: DocCell, times: Int = 1) throws {
        guard times >= 0, times <= limits.cells - cells else { throw DocFileError.tooBig }
        cells += times
        var bytes = (cell.formula?.utf8.count ?? 0) + (cell.style.pattern?.utf8.count ?? 0)
        if case .text(let s) = cell.value { bytes += s.utf8.count }
        guard bytes == 0 || times <= (limits.textBytes - text) / bytes else { throw DocFileError.tooBig }
        text += bytes * times
    }

    /// false — вид пустых ячеек больше не копим.
    mutating func takeBlank(times: Int = 1) -> Bool {
        guard times <= 1024, blanks + times <= Self.maxBlanks else { return false }
        blanks += times
        return true
    }
}

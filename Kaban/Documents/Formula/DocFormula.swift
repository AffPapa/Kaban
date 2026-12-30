import Foundation

/// Формулы таблиц: разбор, расчёт, язык записи, правка ссылок. Ни интерфейса, ни диска, ни сети; работает на любом потоке.
/// В `DocCell.formula` — запись файла: без «=», английские имена, запятые, точка в дробях.
enum DocFormula {
    /// Чем кончился пересчёт.
    struct Report: Sendable {
        enum Stop: Sendable { case none, cancelled, limit }
        var stop = Stop.none
        /// Сколько формул посчитано.
        var evaluated = 0
        /// Ячейки, у которых итог изменился: номер листа → места.
        var updated: [Int: [CellRef]] = [:]
        /// Где есть незнакомое и показано сохранённое значение: номер листа → места (только среди пересчитанных).
        var unknown: [Int: Set<CellRef>] = [:]
        /// Не посчитано из-за предела работы: значения прежние и могут быть неверны.
        var unfinished: [Int: Set<CellRef>] = [:]
    }

    /// Итог расчёта без записи в книгу: что в какой ячейке стало.
    struct Results: Sendable {
        var report = Report()
        /// Номер листа → место и новое значение (те же места, что в `report.updated`).
        var values: [Int: [(CellRef, DocValue)]] = [:]
    }

    /// Предел работы: просмотренные ячейки и действия. В выпускной сборке это порядка секунды-другой.
    nonisolated static let defaultLimit = 100_000_000

    /// Пересчитать книгу. `changed` — какие ячейки листа правили; nil — всё. Правка снаружи `changed` ничего не трогает, кроме
    /// зависимых ячеек и TODAY/NOW. Отмена (по умолчанию — отмена текущей задачи) оставляет книгу как была.
    /// `cache` — запомненные разборы формул; nil — разбирать каждую формулу заново (так сверяют тесты).
    @discardableResult
    nonisolated static func recalculate(_ book: inout DocBook, sheet: Int = 0, changed: Set<CellRef>? = nil,
                                        now: Date = Date(), timeZone: TimeZone = .current, russian: Bool = CountWords.isRussian,
                                        limit: Int = defaultLimit, cache: FParseCache? = .shared, isCancelled: () -> Bool = { Task.isCancelled }) -> Report {
        withoutActuallyEscaping(isCancelled) { stop in
            FPass(book: book, clock: FDates.serial(now, timeZone), russian: russian, limit: limit, cache: cache, isCancelled: stop)
                .run(&book, sheet: sheet, changed: changed)
        }
    }

    /// Тот же расчёт для фоновой задачи: книгу не правит, итоги отдаёт списком. Снимок книги берёт из коробки и отпускает
    /// сразу после раскладки по столбцам — пока идёт сам счёт, у книги одна ссылка, и правка в главном потоке её не копирует.
    /// nil — коробка пуста. Отменённый расчёт отдаёт `report.stop == .cancelled` без значений.
    nonisolated static func results(_ once: DocOnce<DocBook>, sheet: Int = 0, changed: Set<CellRef>? = nil,
                                    now: Date = Date(), timeZone: TimeZone = .current, russian: Bool = CountWords.isRussian,
                                    limit: Int = defaultLimit, cache: FParseCache? = .shared, isCancelled: () -> Bool = { Task.isCancelled }) -> Results? {
        withoutActuallyEscaping(isCancelled) { stop in
            // Отдельная функция: её снимок книги умирает вместе с ней, до начала счёта.
            func seeded() -> FPass? {
                guard let book = once.take() else { return nil }
                let pass = FPass(book: book, clock: FDates.serial(now, timeZone), russian: russian, limit: limit, cache: cache, isCancelled: stop)
                pass.seed(book, sheet: sheet, changed: changed)
                return pass
            }
            return seeded()?.count()
        }
    }

    /// Что набрал человек («=СУММ(A1;B2)») → запись файла («SUM(A1,B2)»). nil — не формула или запись с ошибкой.
    nonisolated static func parse(_ typed: String) -> String? { parse(typed, russian: CountWords.isRussian) }
    nonisolated static func parse(_ typed: String, russian: Bool) -> String? { FRewrite.parse(typed, russian: russian) }

    /// Запись файла → запись для поля ввода на языке программы, с «=» впереди.
    nonisolated static func display(_ formula: String) -> String { display(formula, russian: CountWords.isRussian) }
    nonisolated static func display(_ formula: String, russian: Bool) -> String { FRewrite.display(formula, russian: russian) }

    /// В формуле есть то, чего Kaban не считает (функция, имя диапазона, другой файл): в ячейке — сохранённое значение.
    nonisolated static func isUnknown(_ formula: String) -> Bool {
        FParser.parse(formula, sheet: 0, sheets: [:]).map(\.hasUnknown) ?? true
    }

    /// Каким видом показать итог, если у ячейки обычный вид: «=СЕГОДНЯ()» — дата, а не 46000.
    nonisolated static func suggestedFormat(_ formula: String) -> DocCellStyle.Format? {
        guard case .call(let f, _)? = FParser.parse(formula, sheet: 0, sheets: [:])?.node else { return nil }
        switch f {
        case .TODAY, .DATE, .EDATE, .EOMONTH: return .date
        case .NOW: return .dateTime
        default: return nil
        }
    }

    // MARK: Ссылки

    /// Формула, скопированная на `rows` строк ниже и `columns` столбцов правее. То же — для строки, переехавшей при сортировке.
    nonisolated static func shifted(_ formula: String, rows: Int, columns: Int) -> String {
        FRewrite.shifted(formula, rows: rows, columns: columns)
    }

    /// Что сделали с листом. Номера строк и столбцов — с нуля, до правки.
    enum Edit: Sendable {
        case insertRows(at: Int, count: Int), removeRows(at: Int, count: Int)
        case insertColumns(at: Int, count: Int), removeColumns(at: Int, count: Int)
        case renamed(to: String), removed
        var inserts: Bool {
            switch self {
            case .insertRows, .insertColumns: return true
            default: return false
            }
        }
    }

    /// Поправить ссылки одной формулы. `home` — лист, где она стоит, `target` — лист, который правили (прежнее имя).
    nonisolated static func adjusted(_ formula: String, home: String, target: String, _ edit: Edit) -> String {
        FRewrite.adjusted(formula, home: home, target: target, edit)
    }

    /// Поправить ссылки на лист `target` во всех формулах книги. Сами ячейки не двигает: это дело сетки, до или после — всё равно.
    /// Лист `home` каждой формулы берётся по нынешнему имени, поэтому переименование — до вызова или после: `target` передаётся явно.
    nonisolated static func adjust(_ book: inout DocBook, target: String, _ edit: Edit) {
        for s in book.sheets.indices {
            let home = book.sheets[s].name
            for (ref, cell) in book.sheets[s].cells {
                guard let old = cell.formula else { continue }
                let new = adjusted(old, home: home, target: target, edit)
                if new != old { book.sheets[s].cells[ref]?.formula = new }
            }
        }
    }

    // MARK: Слова

    /// Что значит ошибка в ячейке — для подсказки. nil — это не ошибка Excel.
    nonisolated static func explain(_ error: String) -> String? {
        switch FErr(rawValue: error) {
        case .div0: return String(localized: "Деление на ноль или на пустую ячейку.")
        case .value: return String(localized: "Здесь нужно число, а в ячейке текст, или значение не подходит функции.")
        case .ref: return String(localized: "Ячейки, на которую ссылается формула, больше нет.")
        case .name: return String(localized: "Имя функции или диапазона не распознано. Проверьте, нет ли опечатки.")
        case .num: return String(localized: "Число слишком большое или не подходит для этого расчёта.")
        case .na: return String(localized: "Значение не найдено.")
        case .null: return String(localized: "Указанные диапазоны не пересекаются.")
        case .circle: return String(localized: "Формула ссылается сама на себя, прямо или через другие ячейки.")
        case .spill, .calc: return String(localized: "Kaban не считает формулы, которые заполняют сразу несколько ячеек.")
        case nil: return nil
        }
    }
}

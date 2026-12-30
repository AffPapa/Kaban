import Foundation

/// Функции, которые Kaban считает. Имя случая — английское имя, как в файле.
enum Fn: String, CaseIterable, Sendable {
    case SUM, AVERAGE, MIN, MAX, COUNT, COUNTA, COUNTBLANK, PRODUCT, SUMPRODUCT, MEDIAN, LARGE, SMALL
    case ROUND, ROUNDUP, ROUNDDOWN, TRUNC, ABS, INT, MOD, POWER, SQRT, SIGN, PI
    case IF, IFS, AND, OR, NOT, IFERROR, IFNA, CHOOSE, TRUE, FALSE, NA
    case ISBLANK, ISNUMBER, ISTEXT, ISERROR, ISNA
    case SUMIF, SUMIFS, COUNTIF, COUNTIFS, AVERAGEIF, AVERAGEIFS, MAXIFS, MINIFS
    case VLOOKUP, HLOOKUP, XLOOKUP, INDEX, MATCH, ROW, COLUMN, ROWS, COLUMNS
    case LEFT, RIGHT, MID, LEN, TRIM, UPPER, LOWER, PROPER, SUBSTITUTE, REPLACE, FIND, SEARCH, EXACT, REPT
    case TEXT, VALUE, CONCAT, CONCATENATE, TEXTJOIN
    case TODAY, NOW, DATE, YEAR, MONTH, DAY, DAYS, WEEKDAY, EDATE, EOMONTH, TIME, HOUR, MINUTE, SECOND

    struct Info: Sendable { var russian: String; var min: Int; var max: Int }
}

enum FNames {
    private static let many = 255

    static let info: [Fn: Fn.Info] = {
        var t: [Fn: Fn.Info] = [:]
        func add(_ f: Fn, _ ru: String, _ min: Int, _ max: Int) { t[f] = Fn.Info(russian: ru, min: min, max: max) }
        add(.SUM, "СУММ", 1, many); add(.AVERAGE, "СРЗНАЧ", 1, many); add(.MIN, "МИН", 1, many); add(.MAX, "МАКС", 1, many)
        add(.COUNT, "СЧЁТ", 1, many); add(.COUNTA, "СЧЁТЗ", 1, many); add(.COUNTBLANK, "СЧИТАТЬПУСТОТЫ", 1, 1)
        add(.PRODUCT, "ПРОИЗВЕД", 1, many); add(.SUMPRODUCT, "СУММПРОИЗВ", 1, many); add(.MEDIAN, "МЕДИАНА", 1, many)
        add(.LARGE, "НАИБОЛЬШИЙ", 2, 2); add(.SMALL, "НАИМЕНЬШИЙ", 2, 2)
        add(.ROUND, "ОКРУГЛ", 2, 2); add(.ROUNDUP, "ОКРУГЛВВЕРХ", 2, 2); add(.ROUNDDOWN, "ОКРУГЛВНИЗ", 2, 2); add(.TRUNC, "ОТБР", 1, 2)
        add(.ABS, "ABS", 1, 1); add(.INT, "ЦЕЛОЕ", 1, 1); add(.MOD, "ОСТАТ", 2, 2); add(.POWER, "СТЕПЕНЬ", 2, 2)
        add(.SQRT, "КОРЕНЬ", 1, 1); add(.SIGN, "ЗНАК", 1, 1); add(.PI, "ПИ", 0, 0)
        add(.IF, "ЕСЛИ", 2, 3); add(.IFS, "ЕСЛИМН", 2, many); add(.AND, "И", 1, many); add(.OR, "ИЛИ", 1, many); add(.NOT, "НЕ", 1, 1)
        add(.IFERROR, "ЕСЛИОШИБКА", 2, 2); add(.IFNA, "ЕСНД", 2, 2); add(.CHOOSE, "ВЫБОР", 2, many)
        add(.TRUE, "ИСТИНА", 0, 0); add(.FALSE, "ЛОЖЬ", 0, 0); add(.NA, "НД", 0, 0)
        add(.ISBLANK, "ЕПУСТО", 1, 1); add(.ISNUMBER, "ЕЧИСЛО", 1, 1); add(.ISTEXT, "ЕТЕКСТ", 1, 1); add(.ISERROR, "ЕОШИБКА", 1, 1); add(.ISNA, "ЕНД", 1, 1)
        add(.SUMIF, "СУММЕСЛИ", 2, 3); add(.SUMIFS, "СУММЕСЛИМН", 3, many); add(.COUNTIF, "СЧЁТЕСЛИ", 2, 2); add(.COUNTIFS, "СЧЁТЕСЛИМН", 2, many)
        add(.AVERAGEIF, "СРЗНАЧЕСЛИ", 2, 3); add(.AVERAGEIFS, "СРЗНАЧЕСЛИМН", 3, many); add(.MAXIFS, "МАКСЕСЛИ", 3, many); add(.MINIFS, "МИНЕСЛИ", 3, many)
        add(.VLOOKUP, "ВПР", 3, 4); add(.HLOOKUP, "ГПР", 3, 4); add(.XLOOKUP, "ПРОСМОТРX", 3, 6); add(.INDEX, "ИНДЕКС", 2, 3); add(.MATCH, "ПОИСКПОЗ", 2, 3)
        add(.ROW, "СТРОКА", 0, 1); add(.COLUMN, "СТОЛБЕЦ", 0, 1); add(.ROWS, "ЧСТРОК", 1, 1); add(.COLUMNS, "ЧИСЛСТОЛБ", 1, 1)
        add(.LEFT, "ЛЕВСИМВ", 1, 2); add(.RIGHT, "ПРАВСИМВ", 1, 2); add(.MID, "ПСТР", 3, 3); add(.LEN, "ДЛСТР", 1, 1); add(.TRIM, "СЖПРОБЕЛЫ", 1, 1)
        add(.UPPER, "ПРОПИСН", 1, 1); add(.LOWER, "СТРОЧН", 1, 1); add(.PROPER, "ПРОПНАЧ", 1, 1); add(.SUBSTITUTE, "ПОДСТАВИТЬ", 3, 4); add(.REPLACE, "ЗАМЕНИТЬ", 4, 4)
        add(.FIND, "НАЙТИ", 2, 3); add(.SEARCH, "ПОИСК", 2, 3); add(.EXACT, "СОВПАД", 2, 2); add(.REPT, "ПОВТОР", 2, 2)
        add(.TEXT, "ТЕКСТ", 2, 2); add(.VALUE, "ЗНАЧЕН", 1, 1); add(.CONCAT, "СЦЕП", 1, many); add(.CONCATENATE, "СЦЕПИТЬ", 1, many); add(.TEXTJOIN, "ОБЪЕДИНИТЬ", 3, many)
        add(.TODAY, "СЕГОДНЯ", 0, 0); add(.NOW, "ТДАТА", 0, 0); add(.DATE, "ДАТА", 3, 3); add(.YEAR, "ГОД", 1, 1); add(.MONTH, "МЕСЯЦ", 1, 1); add(.DAY, "ДЕНЬ", 1, 1)
        add(.DAYS, "ДНИ", 2, 2); add(.WEEKDAY, "ДЕНЬНЕД", 1, 2); add(.EDATE, "ДАТАМЕС", 2, 2); add(.EOMONTH, "КОНМЕСЯЦА", 2, 2)
        add(.TIME, "ВРЕМЯ", 3, 3); add(.HOUR, "ЧАС", 1, 1); add(.MINUTE, "МИНУТЫ", 1, 1); add(.SECOND, "СЕКУНДЫ", 1, 1)
        return t
    }()

    /// Имя без служебной приставки файла: «_xlfn.XLOOKUP» → «XLOOKUP».
    static func bare(_ name: String) -> String {
        var s = name.uppercased()
        for prefix in ["_XLFN.", "_XLWS."] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        return s
    }

    static let byName: [String: Fn] = Dictionary(uniqueKeysWithValues: Fn.allCases.map { ($0.rawValue, $0) })

    static func function(_ name: String) -> Fn? { byName[name] ?? byName[bare(name)] }

    /// Новые функции Excel пишет в файл с приставкой; без неё он показывает «#NAME?», пока формулу не введут заново.
    private static let prefixed: Set<String> = ["IFS", "CONCAT", "TEXTJOIN", "XLOOKUP", "MAXIFS", "MINIFS", "DAYS", "IFNA",
                                                "SWITCH", "XOR", "XMATCH", "ISOWEEKNUM", "UNIQUE", "SEQUENCE", "LET", "NUMBERVALUE", "FORMULATEXT"]

    /// Имена, которые не считаем, но узнаём по-русски: формула из русского Excel должна уйти в файл верной.
    private static let namesOnly: [(String, String)] = [
        ("PMT", "ПЛТ"), ("PV", "ПС"), ("FV", "БС"), ("NPV", "ЧПС"), ("IRR", "ВСД"), ("RATE", "СТАВКА"), ("NPER", "КПЕР"),
        ("SUBTOTAL", "ПРОМЕЖУТОЧНЫЕ.ИТОГИ"), ("AGGREGATE", "АГРЕГАТ"), ("INDIRECT", "ДВССЫЛ"), ("OFFSET", "СМЕЩ"), ("LOOKUP", "ПРОСМОТР"),
        ("RANK", "РАНГ"), ("STDEV", "СТАНДОТКЛОН"), ("VAR", "ДИСП"), ("MODE", "МОДА"), ("CEILING", "ОКРВВЕРХ"), ("FLOOR", "ОКРВНИЗ"),
        ("MROUND", "ОКРУГЛТ"), ("EVEN", "ЧЁТН"), ("ODD", "НЕЧЁТ"), ("EXP", "EXP"), ("LN", "LN"), ("LOG", "LOG"), ("LOG10", "LOG10"),
        ("RAND", "СЛЧИС"), ("RANDBETWEEN", "СЛУЧМЕЖДУ"), ("SUMSQ", "СУММКВ"), ("SWITCH", "ПЕРЕКЛЮЧ"), ("XOR", "ИСКЛИЛИ"),
        ("DATEDIF", "РАЗНДАТ"), ("DATEVALUE", "ДАТАЗНАЧ"), ("TIMEVALUE", "ВРЕМЗНАЧ"), ("NETWORKDAYS", "ЧИСТРАБДНИ"), ("WORKDAY", "РАБДЕНЬ"),
        ("WEEKNUM", "НОМНЕДЕЛИ"), ("YEARFRAC", "ДОЛЯГОДА"), ("CHAR", "СИМВОЛ"), ("CODE", "КОДСИМВ"), ("CLEAN", "ПЕЧСИМВ"), ("T", "Т"), ("N", "Ч"),
        ("HYPERLINK", "ГИПЕРССЫЛКА"), ("TRANSPOSE", "ТРАНСП"), ("ISERR", "ЕОШ"), ("ISLOGICAL", "ЕЛОГИЧ"), ("ISNONTEXT", "ЕНЕТЕКСТ"),
        ("CELL", "ЯЧЕЙКА"), ("ADDRESS", "АДРЕС"), ("UNIQUE", "УНИК"), ("WEBSERVICE", "ВЕБСЛУЖБА"),
    ]

    /// е и ё не различаем: «СЧЕТЕСЛИ» — та же функция.
    private static func key(_ s: String) -> String {
        s.uppercased().replacingOccurrences(of: "Ё", with: "Е").replacingOccurrences(of: "Х", with: "X")
    }

    /// Русское имя → английское.
    static let toEnglish: [String: String] = {
        var t: [String: String] = [:]
        for (f, i) in info { t[key(i.russian)] = f.rawValue }
        for (en, ru) in namesOnly { t[key(ru)] = en }
        // Другие имена тех же функций в разных выпусках русского Excel.
        for (ru, en) in [("УСЛОВИЯ", "IFS"), ("ТЕКСТ.ОБЪЕДИНИТЬ", "TEXTJOIN"), ("МАКСЕСЛИМН", "MAXIFS"), ("МИНЕСЛИМН", "MINIFS")] { t[key(ru)] = en }
        return t
    }()

    static let toRussian: [String: String] = {
        var t: [String: String] = [:]
        for (en, ru) in namesOnly { t[en] = ru }
        for (f, i) in info { t[f.rawValue] = i.russian }
        return t
    }()

    /// Имя, набранное человеком на любом из двух языков, — в запись файла.
    static func forFile(_ typed: String) -> String {
        var name = bare(typed)
        if let en = toEnglish[key(typed)] { name = en }
        return prefixed.contains(name) ? "_xlfn." + name : name
    }

    static func isRussianName(_ typed: String) -> Bool { typed.utf8.contains { $0 >= 128 } }

    static let russianErrors: [(String, FErr)] = [
        ("#ПУСТО!", .null), ("#ДЕЛ/0!", .div0), ("#ЗНАЧ!", .value), ("#ССЫЛКА!", .ref), ("#ИМЯ?", .name), ("#ЧИСЛО!", .num), ("#Н/Д", .na),
    ]

    /// Русские буквы, которые выглядят как латинские: два байта записи → латинская буква.
    static let lookalike: [UInt16: UInt8] = {
        var t: [UInt16: UInt8] = [:]
        for (ru, en) in zip("АВЕКМНОРСТХУавекмнорстху", "ABEKMHOPCTXYABEKMHOPCTXY") {
            let u = Array(String(ru).utf8)
            t[UInt16(u[0]) << 8 | UInt16(u[1])] = Array(String(en).utf8)[0]
        }
        return t
    }()
}

import Foundation

/// Как человек пишет числа и даты: запятая или точка, чем делятся тысячи, что раньше — день или месяц.
struct DocLocale: Sendable, Equatable {
    var decimal: Character
    /// Чем делить тысячи на экране (в русском — неразрывный пробел).
    var group: String
    /// Месяц раньше дня («12/27/2026»).
    var monthFirst: Bool
    var dateSeparator: String
    /// Значок валюты стоит перед числом («$5»).
    var currencyFirst: Bool
    var currency: String

    static let ru = DocLocale(decimal: ",", group: "\u{00A0}", monthFirst: false, dateSeparator: ".", currencyFirst: false, currency: "₽")
    static let en = DocLocale(decimal: ".", group: ",", monthFirst: true, dateSeparator: "/", currencyFirst: true, currency: "$")
    static let current = make(.current)

    static func make(_ l: Locale) -> DocLocale {
        let pattern = DateFormatter.dateFormat(fromTemplate: "yMMdd", options: 0, locale: l) ?? "dd.MM.y"
        let day = pattern.firstIndex(of: "d"), month = pattern.firstIndex(of: "M")
        var group = l.groupingSeparator ?? "\u{00A0}"
        if group.isEmpty || group == " " || group == "\u{202F}" { group = "\u{00A0}" }
        let decimal = (l.decimalSeparator ?? ",").first ?? ","
        return DocLocale(decimal: decimal, group: group,
                         monthFirst: day.flatMap { d in month.map { $0 < d } } ?? false,
                         dateSeparator: pattern.contains("/") ? "/" : pattern.contains("-") ? "-" : ".",
                         currencyFirst: decimal == ".",
                         currency: l.currencySymbol ?? "₽")
    }
}

/// Дата ↔ число дней от 30.12.1899, без календарей системы: одинаково во всех часовых поясах.
enum DocDate {
    static func serial(year: Int, month: Int, day: Int) -> Double? {
        guard (1900...9999).contains(year), (1...12).contains(month), day >= 1, day <= days(in: month, of: year) else { return nil }
        return Double(civil(year, month, day) + 25569)
    }
    static func days(in month: Int, of year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }
    static func parts(_ serial: Double) -> (year: Int, month: Int, day: Int)? {
        guard serial.isFinite, serial >= 0, serial < 2_958_466 else { return nil }
        let z = Int(serial.rounded(.down)) - 25569 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, doy - (153 * mp + 2) / 5 + 1)
    }
    /// Дней от 01.01.1970.
    private static func civil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = y / 400
        let yoe = y - era * 400
        let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }
}

/// Значение ячейки → текст на экране и в поле ввода.
enum DocShow {
    static let yes = String(localized: "ИСТИНА"), no = String(localized: "ЛОЖЬ")

    /// Ошибка формулы словами Excel на языке программы: в книге и в файле — «#DIV/0!», в русской ячейке — «#ДЕЛ/0!».
    private static let errorNames: [String: String] = CountWords.isRussian
        ? Dictionary(FNames.russianErrors.map { ($0.1.rawValue, $0.0) }, uniquingKeysWith: { a, _ in a }) : [:]
    static func error(_ e: String) -> String { errorNames[e] ?? e }

    /// Что видно в ячейке.
    static func text(_ cell: DocCell, _ l: DocLocale = .current) -> String {
        switch cell.value {
        case .empty: return ""
        case .text(let s): return s
        case .bool(let b): return b ? yes : no
        case .error(let e): return error(e)
        case .number(let n):
            let s = cell.style
            switch s.format {
            case .general, .checkbox, .text: return s.decimals.map { fixed(n, $0, group: false, l) } ?? general(n, l)
            case .number: return s.decimals.map { fixed(n, $0, group: true, l) } ?? grouped(general(n, l), l)
            case .percent: return (s.decimals.map { fixed(n * 100, $0, group: true, l) } ?? general(n * 100, l)) + "%"
            case .money:
                let sign = s.currency ?? l.currency
                let body = fixed(abs(n), s.decimals ?? 2, group: true, l)
                let minus = n < 0 ? "-" : ""
                return l.currencyFirst ? minus + sign + body : "\(minus)\(body)\u{00A0}\(sign)"
            case .date: return date(n, l) ?? general(n, l)
            case .dateTime: return time(n, s) ?? dateTime(n, l) ?? general(n, l)
            }
        }
    }

    /// Что стоит в поле ввода: формула как набрана, число целиком, а не округлённым.
    static func edit(_ cell: DocCell, _ l: DocLocale = .current) -> String {
        if let f = cell.formula { return DocFormula.display(f) }
        guard case .number(let n) = cell.value else { return text(cell, l) }
        switch cell.style.format {
        case .percent: return general(n * 100, l) + "%"
        case .date: return date(n, l) ?? general(n, l)
        case .dateTime: return time(n, cell.style) ?? dateTime(n, l) ?? general(n, l)
        default: return general(n, l, digits: 15)   // в поле правки — все знаки, что хранятся: копейки длинной суммы не теряются
        }
    }

    /// Число без лишних знаков: 0,1 + 0,2 — это «0,3».
    static func general(_ n: Double, _ l: DocLocale, digits: Int = 12) -> String {
        guard n.isFinite else { return "#NUM!" }
        if n == n.rounded(), abs(n) < 1e15 { return String(Int(n)) }
        var s = String(format: "%.\(digits)g", n)
        if abs(n) < 1e12, s.contains("e"), abs(n) > 1e-7 { s = trimmed(String(format: "%.12f", n)) }
        return l.decimal == "." ? s : s.replacingOccurrences(of: ".", with: String(l.decimal))
    }

    static func fixed(_ n: Double, _ decimals: Int, group: Bool, _ l: DocLocale) -> String {
        guard n.isFinite else { return "#NUM!" }
        let d = min(max(decimals, 0), 10)
        // Округление «как в школе»: 2,675 до копеек — 2,68, а не 2,67 из-за двоичной записи.
        let p = pow(10, Double(d)), scaled = n * p
        let r = abs(scaled) < 1e15 ? (scaled + scaled * 4e-16).rounded(.toNearestOrAwayFromZero) / p : n
        var s = String(format: "%.\(d)f", r == 0 ? 0 : r)
        if l.decimal != "." { s = s.replacingOccurrences(of: ".", with: String(l.decimal)) }
        return group ? grouped(s, l) : s
    }

    private static func trimmed(_ s: String) -> String {
        guard s.contains(".") else { return s }
        var t = Substring(s)
        while t.last == "0" { t = t.dropLast() }
        return String(t.last == "." ? t.dropLast() : t)
    }

    private static func grouped(_ s: String, _ l: DocLocale) -> String {
        if s.contains("e") { return s }
        let start = s.hasPrefix("-") ? s.index(after: s.startIndex) : s.startIndex
        let end = s[start...].firstIndex(of: l.decimal) ?? s.endIndex
        let digits = Array(s[start..<end])
        guard digits.count > 3 else { return s }
        var out = String(s[..<start])
        for (i, c) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out += l.group }
            out.append(c)
        }
        return out + s[end...]
    }

    private static func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    static func date(_ n: Double, _ l: DocLocale) -> String? {
        guard let p = DocDate.parts(n) else { return nil }
        let s = l.dateSeparator
        return l.monthFirst ? "\(two(p.month))\(s)\(two(p.day))\(s)\(p.year)" : "\(two(p.day))\(s)\(two(p.month))\(s)\(p.year)"
    }
    /// Время без даты: «14:30», а для длительности («[h]:mm») — все часы подряд, «36:15». nil — у ячейки дата есть.
    static func time(_ n: Double, _ s: DocCellStyle) -> String? {
        guard let p = s.pattern?.lowercased(), DocNumberFormat.isTimeOnly(p), n.isFinite, n >= 0, n < 1e6 else { return nil }
        let withSeconds = p.contains("s"), span = p.contains("[h")
        let total = withSeconds ? Int((n * 86400).rounded()) : Int((n * 1440).rounded()) * 60
        let hours = span ? total / 3600 : total / 3600 % 24
        return "\(hours):\(two(total / 60 % 60))" + (withSeconds ? ":\(two(total % 60))" : "")
    }
    static func dateTime(_ n: Double, _ l: DocLocale) -> String? {
        // Сначала до целой минуты, потом делим на день и время: иначе 23:59:59 показалось бы как «24:00».
        let minutes = (n * 1440).rounded()
        guard minutes.isFinite, minutes >= 0, let day = date((minutes / 1440).rounded(.down), l) else { return nil }
        let m = Int(minutes.truncatingRemainder(dividingBy: 1440))
        return "\(day) \(two(m / 60)):\(two(m % 60))"
    }

    /// Адрес столбца: 0 → A, 26 → AA.
    static func column(_ c: Int) -> String {
        var n = c + 1, s = ""
        while n > 0 { let r = (n - 1) % 26; s = String(UnicodeScalar(UInt8(65 + r))) + s; n = (n - 1) / 26 }
        return s
    }
    static func address(_ r: CellRef) -> String { column(r.column) + String(r.row + 1) }
}

/// Набранный или вставленный текст → содержимое ячейки.
enum DocInput {
    /// Что распознано: значение и вид, который ему к лицу (nil — вид не менять).
    struct Parsed: Equatable {
        var value: DocValue
        var format: DocCellStyle.Format?
        var decimals: Int?
        var currency: String?
        /// Время без даты — как в файле Excel.
        var pattern: String?
    }

    /// Новая ячейка вместо `old`. `badFormula` — начиналось с «=», но не разобрано: сохранено текстом, набранное не потеряно.
    static func cell(_ typed: String, over old: DocCell, _ l: DocLocale = .current) -> (cell: DocCell, badFormula: Bool) {
        var c = old
        c.formula = nil
        if typed.isEmpty { c.value = .empty; return (c, false) }
        if old.style.format == .text { c.value = .text(typed); return (c, false) }
        if typed.first == "=", typed.count > 1 {
            guard let f = DocFormula.parse(typed) else { c.value = .text(typed); return (c, true) }
            c.formula = f
            c.value = .empty
            if c.style.format == .general, let format = DocFormula.suggestedFormat(f) { c.style.format = format }
            return (c, false)
        }
        let p = parse(typed, l)
        c.value = p.value
        guard case .number(let n) = p.value else { return (c, false) }
        let now = old.style.format
        switch p.format {
        case nil, .number?:
            if now == .percent { c.value = .number(n / 100) }          // «15» в ячейке с процентами — это 15%
            if now == .date || now == .dateTime || now == .checkbox { c.style.format = .general }
            if c.style.format == .general, p.format == .number { c.style.format = .number; c.style.decimals = p.decimals }
        case let f?:
            // Дата поверх времени суток или длительности: запись «ч:мм» спрятала бы день, и в .csv ушло бы «00:00:00».
            let hidden = f == .date && now == .dateTime && DocShow.time(0, c.style) != nil
            let sameKind = (now == f || (f == .date && now == .dateTime)) && !hidden
            if !sameKind { c.style.format = f; c.style.decimals = p.decimals }
            if hidden { c.style.pattern = nil }
            if f == .money { c.style.currency = p.currency }
            // Время в ячейку со временем: её запись («чч:мм:сс», длительность) остаётся.
            if f == .dateTime, p.pattern == nil || DocShow.time(0, c.style) == nil { c.style.pattern = p.pattern }
        }
        return (c, false)
    }

    static func parse(_ typed: String, _ l: DocLocale = .current) -> Parsed {
        // Частый случай — обычные слова: дальше первой буквы не смотрим.
        guard let first = typed.unicodeScalars.first(where: { $0 != " " && $0 != "\u{00A0}" }) else { return Parsed(value: .text(typed)) }
        if first == "'" { return Parsed(value: .text(String(typed.drop { $0 == " " }.dropFirst()))) }
        if CharacterSet.letters.contains(first) {
            switch typed.trimmingCharacters(in: .whitespaces).uppercased() {
            case "ИСТИНА", "TRUE": return Parsed(value: .bool(true))
            case "ЛОЖЬ", "FALSE": return Parsed(value: .bool(false))
            default: return Parsed(value: .text(typed))
            }
        }
        guard typed.utf8.count <= 40 else { return Parsed(value: .text(typed)) }
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = date(s, l) ?? time(s) { return d }
        var format: DocCellStyle.Format?, currency: String?
        if s.hasSuffix("%") { format = .percent; s.removeLast(); s = s.trimmingCharacters(in: .whitespaces) } else {
            for (word, sign) in [("₽", "₽"), ("руб.", "₽"), ("руб", "₽"), ("$", "$"), ("€", "€"), ("£", "£"), ("₴", "₴"), ("₸", "₸")] {
                if s.hasSuffix(word) { s.removeLast(word.count) }
                else if s.hasPrefix(word) { s.removeFirst(word.count) }
                else if s.hasPrefix("-" + word) { s = "-" + s.dropFirst(word.count + 1) }
                else { continue }
                format = .money; currency = sign
                s = s.trimmingCharacters(in: .whitespaces)
                break
            }
        }
        guard let n = number(s, l, plain: format == nil) else { return Parsed(value: .text(typed)) }
        switch format {
        case .percent?: return Parsed(value: .number(n.value / 100), format: .percent, decimals: n.decimals == 0 ? nil : n.decimals)
        case .money?: return Parsed(value: .number(n.value), format: .money, decimals: n.decimals == 0 ? 0 : max(2, n.decimals), currency: currency)
        default: return n.grouped ? Parsed(value: .number(n.value), format: .number, decimals: n.decimals) : Parsed(value: .number(n.value))
        }
    }

    /// Число в русской или английской записи. `plain` — без знака валюты и процента: тогда «007», «+7916…» и длинные
    /// номера остаются текстом, иначе у телефона пропал бы плюс, а у номера карты — последние цифры.
    static func number(_ text: String, _ l: DocLocale, plain: Bool = true) -> (value: Double, decimals: Int, grouped: Bool)? {
        var s = text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{2212}", with: "-")
        var negative = false, plus = false
        if s.hasPrefix("-") { negative = true; s.removeFirst() } else if s.hasPrefix("+") { plus = true; s.removeFirst() }
        guard let head = s.first, head.isASCII, head.isNumber || head == "." || head == ",", s.contains(where: { $0.isASCII && $0.isNumber }) else { return nil }
        // Степень: «1,5E+10».
        if let e = s.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            let tail = s[s.index(after: e)...]
            guard let m = number(String(s[..<e]), l, plain: false), !m.grouped, let p = Int(tail), (-299...299).contains(p) else { return nil }
            return ((negative ? -1 : 1) * m.value * pow(10, Double(p)), 0, false)
        }
        guard s.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," || $0 == " " }) else { return nil }
        let commas = s.filter { $0 == "," }.count, dots = s.filter { $0 == "." }.count, spaces = s.contains(" ")
        var decimal: Character?
        if commas > 0, dots > 0 {                                      // «1,234.56» или «1.234,56»: дробная часть — после последнего знака
            decimal = s.lastIndex(of: ",")! > s.lastIndex(of: ".")! ? "," : "."
            if (decimal == "," ? commas : dots) != 1 { return nil }
        } else if commas == 1 {
            // «1,234» — тысяча только там, где запятой делят тысячи.
            let after = s.split(separator: ",", omittingEmptySubsequences: false)
            decimal = !spaces && l.group == "," && after[1].count == 3 && (1...3).contains(after[0].count) && after[0] != "0" ? nil : ","
        } else if dots == 1 { decimal = "." }
        let split = decimal.flatMap { s.lastIndex(of: $0) }
        let whole = split.map { String(s[..<$0]) } ?? s
        let fraction = split.map { String(s[s.index(after: $0)...]) } ?? ""
        guard fraction.allSatisfy(\.isNumber) else { return nil }
        let groups = whole.split(omittingEmptySubsequences: false) { $0 == " " || $0 == "," || $0 == "." }
        let isGrouped = groups.count > 1
        if isGrouped {
            guard Set(whole.filter { !$0.isNumber }).count == 1, (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        }
        let digits = groups.joined()
        if plain {
            if digits.count > 1, digits.first == "0" { return nil }
            if digits.count > 15 || (plus && digits.count > 9) { return nil }
        }
        guard let v = Double("\(digits.isEmpty ? "0" : digits).\(fraction.isEmpty ? "0" : fraction)") else { return nil }
        return (negative ? -v : v, fraction.count, isGrouped)
    }

    /// «14:30», «14:30:05»; больше суток («36:15») — длительность.
    private static func time(_ s: String) -> Parsed? {
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2 || p.count == 3, (1...4).contains(p[0].count), p.dropFirst().allSatisfy({ $0.count == 2 }),
              p.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let n = p.compactMap { Int($0) }
        guard n[1] < 60, n.count == 2 || n[2] < 60 else { return nil }
        let seconds = n[0] * 3600 + n[1] * 60 + (n.count == 3 ? n[2] : 0)
        return Parsed(value: .number(Double(seconds) / 86400), format: .dateTime, pattern: (n[0] >= 24 ? "[h]:mm" : "h:mm") + (n.count == 3 ? ":ss" : ""))
    }

    /// «27.12.2026», «27.12.26», «27/12/2026», «2026-12-27», с часами или без. Без года («27.12») датой не считаем: это чаще число.
    private static func date(_ s: String, _ l: DocLocale) -> Parsed? {
        let halves = s.replacingOccurrences(of: "T", with: " ").split(separator: " ")
        guard halves.count == 1 || halves.count == 2, let d = halves.first else { return nil }
        guard let sep = d.first(where: { !$0.isNumber }), sep == "." || sep == "/" || sep == "-" else { return nil }
        let p = d.split(separator: sep, omittingEmptySubsequences: false)
        guard p.count == 3, p.allSatisfy({ (1...4).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let n = p.compactMap { Int($0) }
        var serial: Double?
        if p[0].count == 4 { serial = DocDate.serial(year: n[0], month: n[1], day: n[2]) } else {
            guard p[2].count == 4 || p[2].count == 2 else { return nil }
            let year = p[2].count == 2 ? (n[2] < 70 ? 2000 : 1900) + n[2] : n[2]
            let american = sep == "/" && l.monthFirst
            serial = DocDate.serial(year: year, month: american ? n[0] : n[1], day: american ? n[1] : n[0])
        }
        guard let day = serial else { return nil }
        guard halves.count == 2 else { return Parsed(value: .number(day), format: .date) }
        // Пустая часть («12::30») и буквы вместо секунд («12:30:xx») — не время: набранное остаётся текстом.
        let t = halves[1].split(separator: ":", omittingEmptySubsequences: false).map { Int($0.prefix { $0 != "." }) }
        guard t.count == 2 || t.count == 3, let h = t[0], let m = t[1], (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        if t.count == 3, t[2] == nil { return nil }
        // Секунды — только настоящие: огромное число переполняло сложение и роняло программу.
        let sec = t.count == 3 ? (t[2] ?? 0) : 0
        guard (0..<60).contains(sec) else { return nil }
        return Parsed(value: .number(day + Double(h * 3600 + m * 60 + sec) / 86400), format: .dateTime)
    }
}

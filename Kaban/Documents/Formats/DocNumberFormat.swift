import Foundation

/// Виды чисел: код из файла Excel («#,##0.00 "₽"», «dd.mm.yyyy») ↔ `DocCellStyle`, и дата ↔ число дней.
enum DocNumberFormat {
    struct Kind: Equatable {
        var format = DocCellStyle.Format.general
        var decimals: Int?
        var currency: String?
    }

    /// Коды, которые в файле заменены номерами (в таблице стилей их нет).
    static func builtin(_ id: Int) -> String? {
        switch id {
        case 0: "General"
        case 1: "0"
        case 2: "0.00"
        case 3, 37, 38, 41: "#,##0"
        case 4, 39, 40, 43: "#,##0.00"
        case 5, 6, 42: "\"$\"#,##0"
        case 7, 8, 44: "\"$\"#,##0.00"
        case 9: "0%"
        case 10: "0.00%"
        case 11: "0.00E+00"
        case 12: "# ?/?"
        case 13: "# ??/??"
        case 14, 27...31, 36, 50...54, 57, 58: dateCode
        case 15: "d-mmm-yy"
        case 16: "d-mmm"
        case 17: "mmm-yy"
        case 18: "h:mm AM/PM"
        case 19: "h:mm:ss AM/PM"
        case 20, 32, 34, 55: "h:mm"
        case 21, 33, 35, 56: "h:mm:ss"
        case 22: dateTimeCode
        case 45: "mm:ss"
        case 46: "[h]:mm:ss"
        case 47: "mm:ss.0"
        case 48: "##0.0E+0"
        case 49: "@"
        default: nil
        }
    }
    /// Номера 14 и 22 каждая программа показывает по-своему, в порядке страны человека, — их и пишем для обычных дат.
    static let dateCode = "m/d/yyyy", dateTimeCode = "m/d/yy h:mm"

    private static let signs: Set<String> = ["$", "€", "£", "¥", "₽", "₴", "₸", "₺", "₹", "₿", "₩", "₾", "֏", "₼", "zł", "kč", "kr", "лв",
                                            "р", "р.", "руб", "руб.", "грн", "грн.", "тг", "сум", "сом", "br"]
    private static func isCurrency(_ s: String) -> Bool {
        signs.contains(s.lowercased()) || (3...5).contains(s.utf8.count) && s.utf8.allSatisfy { $0 >= 65 && $0 <= 90 }
    }

    static func kind(_ code: String) -> Kind {
        let section = parts(code)
        let letters = section.letters.lowercased()
        if letters.isEmpty || letters.hasPrefix("general") || letters.hasPrefix("standard") {
            return section.currency.map { Kind(format: .money, decimals: nil, currency: $0) } ?? Kind()
        }
        if letters.contains("@") { return Kind(format: .text) }
        let bare = letters.replacingOccurrences(of: "am/pm", with: "").replacingOccurrences(of: "a/p", with: "")
        let digits = bare.contains("0") || bare.contains("#") || bare.contains("?")
        let time = section.elapsed || bare.contains("h") || bare.contains("s")
        if time || bare.contains("y") || bare.contains("d") || (bare.contains("m") && !digits) {
            let day = bare.contains("y") || bare.contains("d") || (!time && bare.contains("m"))
            return Kind(format: day && !time ? .date : .dateTime)
        }
        var decimals: Int? = bare.contains("/") ? nil : 0
        if let dot = bare.firstIndex(of: ".") {
            decimals = bare[bare.index(after: dot)...].prefix { "0#?".contains($0) }.count
        }
        if bare.contains("%") { return Kind(format: .percent, decimals: decimals) }
        if let c = section.currency { return Kind(format: .money, decimals: decimals, currency: c) }
        return digits ? Kind(format: .number, decimals: decimals) : Kind()
    }

    /// Только время суток или длительность: такая дата не сдвигается при отсчёте от 1904 года и пишется как «14:30:00».
    static func isTimeOnly(_ code: String) -> Bool {
        let s = parts(code)
        let bare = s.letters.lowercased().replacingOccurrences(of: "am/pm", with: "")
        return kind(code).format == .dateTime && !bare.contains("y") && !bare.contains("d")
    }

    /// Первая часть кода (до «;») без слов в кавычках, экранированных знаков и вставок в скобках.
    private static func parts(_ code: String) -> (letters: String, currency: String?, elapsed: Bool) {
        var letters = "", currency: String?, elapsed = false
        let u = Array(code)
        var i = 0
        while i < u.count, u[i] != ";" {
            switch u[i] {
            case "\"":
                let end = u[(i + 1)...].firstIndex(of: "\"") ?? u.count
                let word = String(u[(i + 1)..<end]).trimmingCharacters(in: .whitespaces)
                if currency == nil, isCurrency(word) { currency = word }
                i = end
            case "\\", "_", "*":
                if u[i] == "\\", i + 1 < u.count, currency == nil, isCurrency(String(u[i + 1])) { currency = String(u[i + 1]) }
                i += 1
            case "[":
                let end = u[i...].firstIndex(of: "]") ?? u.count
                let inside = String(u[(i + 1)..<max(i + 1, end)])
                if inside.hasPrefix("$") {
                    let sign = String(inside.dropFirst().prefix { $0 != "-" })
                    if !sign.isEmpty, currency == nil { currency = sign }
                } else if ["h", "hh", "m", "mm", "s", "ss"].contains(inside.lowercased()) {
                    elapsed = true
                }
                i = end
            default:
                if currency == nil, isCurrency(String(u[i])), !"рР".contains(u[i]) { currency = String(u[i]) } else { letters.append(u[i]) }
            }
            i += 1
        }
        return (letters.trimmingCharacters(in: .whitespaces), currency, elapsed)
    }

    /// Код для записи. Исходный код файла (`pattern`) берётся, только пока человек не сменил вид ячейки.
    static func code(_ s: DocCellStyle, value: DocValue = .empty) -> String {
        if let p = s.pattern, kind(p) == Kind(format: s.format, decimals: s.decimals, currency: s.currency) { return p }
        return standard(s, value: value)
    }

    static func standard(_ s: DocCellStyle, value: DocValue = .empty) -> String {
        func digits(_ missing: Int) -> String {
            let n = min(max(s.decimals ?? missing, 0), 30)
            return n == 0 ? "" : "." + String(repeating: "0", count: n)
        }
        switch s.format {
        // Обычный вид с выставленным числом знаков («Меньше знаков»): без кода файл показал бы все знаки.
        case .general where s.decimals != nil: return "0" + digits(0)
        case .general, .checkbox: return "General"
        case .text: return "@"
        case .date: return dateCode
        case .dateTime: return dateTimeCode
        case .number: return s.decimals == nil ? "General" : "#,##0" + digits(0)
        case .percent:
            var need = 0
            if case .number(let d) = value, abs(d) < 1e9, abs((d * 100).rounded() - d * 100) > 1e-9 { need = 2 }
            return "0" + digits(need) + "%"
        case .money:
            let sign = (s.currency ?? "").replacingOccurrences(of: "\"", with: "")
            let n = "#,##0" + digits(2)
            if sign.isEmpty { return n }
            return ["$", "€", "£", "¥"].contains(sign) ? "\"\(sign)\"" + n : n + " \"\(sign)\""
        }
    }

    // MARK: Даты

    /// Число дней от 30.12.1899 → год, месяц, день (счёт по григорианскому календарю, без часовых поясов).
    static func day(_ serial: Int) -> (year: Int, month: Int, day: Int) {
        let z = serial - 25_569 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, doy - (153 * mp + 2) / 5 + 1)
    }

    /// nil — такого дня нет (31.02).
    static func serial(_ year: Int, _ month: Int, _ day: Int) -> Int? {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        let y = month <= 2 ? year - 1 : year
        let era = y / 400
        let yoe = y - era * 400
        let doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let n = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468 + 25_569
        let back = self.day(n)
        return back.year == year && back.month == month && back.day == day ? n : nil
    }

    /// «2026-12-27», «2026-12-27T14:30:05.5», «2026-12-27 14:30»; хвост «Z» отбрасывается. `time` — было ли время.
    static func iso(_ s: String) -> (serial: Double, time: Bool)? {
        let u = Array(s.utf8)
        guard u.count >= 10, u[4] == 45, u[7] == 45, let y = number(u[0..<4]), let m = number(u[5..<7]), let d = number(u[8..<10]),
              let n = serial(y, m, d) else { return nil }
        if u.count == 10 { return (Double(n), false) }
        guard u[10] == 84 || u[10] == 32, let t = clock(String(decoding: u[11...], as: UTF8.self)) else { return nil }
        return (Double(n) + t, true)
    }

    /// «14:30», «14:30:05», «14:30:05.250» → доля суток.
    static func clock(_ s: String) -> Double? {
        var t = Substring(s)
        if t.hasSuffix("Z") { t = t.dropLast() }
        let p = t.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2 || p.count == 3, p[0].utf8.count <= 2, p[1].utf8.count == 2, let h = number(Array(p[0].utf8)[...]), let m = number(Array(p[1].utf8)[...]),
              h < 24, m < 60 else { return nil }
        var sec = 0.0
        if p.count == 3 {
            guard p[2].utf8.count >= 2, p[2].utf8.allSatisfy({ $0 == 46 || ($0 >= 48 && $0 <= 57) }), let v = Double(p[2]), v < 60 else { return nil }
            sec = v
        }
        return (Double(h * 3600 + m * 60) + sec) / 86_400
    }

    private static func number(_ u: ArraySlice<UInt8>) -> Int? {
        guard !u.isEmpty else { return nil }
        var n = 0
        for c in u { guard c >= 48, c <= 57 else { return nil }; n = n * 10 + Int(c - 48) }
        return n
    }

    /// Дата словами файла: «2026-12-27», «2026-12-27 14:30:00», для одного времени — «14:30:00». nil — число не дата.
    static func dateText(_ v: Double, _ style: DocCellStyle) -> String? {
        guard style.format == .date || style.format == .dateTime, v.isFinite, v >= 0, v < 2_958_466 else { return nil }
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        let total = Int((v * 86_400).rounded())
        let clock = two(total % 3600 / 60) + ":" + two(total % 60)
        if let p = style.pattern, isTimeOnly(p), code(style) == p {
            return (p.contains("[") ? two(total / 3600) : two(total / 3600 % 24)) + ":" + clock
        }
        let d = day(total / 86_400)
        let year = String(repeating: "0", count: max(0, 4 - String(d.year).count)) + String(d.year)
        let date = "\(year)-\(two(d.month))-\(two(d.day))"
        return style.format == .date && total % 86_400 == 0 ? date : date + " " + two(total / 3600 % 24) + ":" + clock
    }

    /// Число из файла — только десятичная запись. Системный разбор принял бы и «0x10» (16), и «0x1p3» (8):
    /// такая ячейка — текст, а не число.
    static func decimal(_ s: String) -> Double? {
        guard !s.isEmpty, s.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || $0 == 46 || $0 == 43 || $0 == 45 || $0 == 101 || $0 == 69 }),
              let d = Double(s), d.isFinite else { return nil }
        return d
    }

    /// Число для файла: без «.0» и лишних знаков. Не конечное — nil.
    static func plain(_ d: Double) -> String? {
        guard d.isFinite else { return nil }
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return "\(d)"
    }
}

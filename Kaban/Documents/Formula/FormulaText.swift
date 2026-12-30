import Foundation

/// Числа и текст друг в друга, шаблоны «*» и «?», маски функции TEXT.
enum FText {
    /// Длиннее Excel в ячейке не держит.
    static let maxLength = 32_767

    /// Число обычным видом, до 15 значащих цифр: «0,5», «1E+21».
    static func string(_ n: Double, russian: Bool) -> String {
        if n == n.rounded(), abs(n) < 1e15 { return String(Int(n)) }
        let bits = String(format: "%.14e", n).split(separator: "e")
        guard bits.count == 2, let power = Int(bits[1]) else { return String(n) }
        let negative = bits[0].hasPrefix("-")
        var digits = bits[0].filter { $0 != "." && $0 != "-" }
        while digits.count > 1, digits.hasSuffix("0") { digits.removeLast() }
        var out: String
        if power >= 21 || power < -19 {
            out = String(digits.prefix(1)) + (digits.count > 1 ? "." + digits.dropFirst() : "")
            out += "E" + (power < 0 ? "-" : "+") + (abs(power) < 10 ? "0" : "") + String(abs(power))
        } else if power < 0 {
            out = "0." + String(repeating: "0", count: -power - 1) + digits
        } else if digits.count <= power + 1 {
            out = digits + String(repeating: "0", count: power + 1 - digits.count)
        } else {
            out = digits.prefix(power + 1) + "." + digits.dropFirst(power + 1)
        }
        if russian { out = out.replacingOccurrences(of: ".", with: ",") }
        return negative ? "-" + out : out
    }

    /// Текст, который Excel примет за число: «5», «1,5», «1 200», «12%», «1E3», дата или время. nil — просто текст.
    static func number(_ text: String, russian: Bool) -> Double? {
        // Быстрый отказ: у обычного слова первый знак не цифра.
        guard let b = text.utf8.first(where: { $0 != 32 && $0 != 9 }) else { return nil }
        guard FLexer.isDigit(b) || b == 43 || b == 45 || b == 46 || b == 44 || b == 40 || b == 0xC2 else { return nil }
        var s = text.replacingOccurrences(of: "\u{A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ").trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s.utf8.count <= 64 else { return nil }
        if let d = FDates.parse(s, russian: russian) { return d }
        var scale = 1.0
        if s.hasSuffix("%") { s.removeLast(); s = s.trimmingCharacters(in: .whitespaces); scale = 0.01 }
        if s.hasPrefix("("), s.hasSuffix(")") { s = "-" + s.dropFirst().dropLast() }
        let commas = s.filter { $0 == "," }.count, dots = s.filter { $0 == "." }.count
        if s.contains(" ") {
            guard grouped(s, " ") else { return nil }
            s = s.replacingOccurrences(of: " ", with: "")
        }
        if commas > 0 {
            if dots == 1, !russian || commas > 1 || s.lastIndex(of: ",")! < s.lastIndex(of: ".")! {
                guard grouped(s, ",") else { return nil }
                s = s.replacingOccurrences(of: ",", with: "")
            } else if dots == 0, commas > 1 || (!russian && grouped(s, ",")) {
                guard grouped(s, ",") else { return nil }
                s = s.replacingOccurrences(of: ",", with: "")
            } else if dots == 0 { s = s.replacingOccurrences(of: ",", with: ".") } else { return nil }
        }
        // `Double` берёт и «inf», «0x10», «nan»: пускаем только обычную запись.
        guard s.utf8.allSatisfy({ FLexer.isDigit($0) || $0 == 46 || $0 == 43 || $0 == 45 || $0 == 69 || $0 == 101 }), s.utf8.contains(where: FLexer.isDigit) else { return nil }
        if s.hasSuffix(".") { s.removeLast() }
        guard let v = Double(s), v.isFinite else { return nil }
        return scale == 1 ? v : v / 100
    }

    /// Разделители тысяч стоят через три цифры.
    private static func grouped(_ s: String, _ mark: Character) -> Bool {
        let whole = s.prefix { $0 != (mark == "," ? "." : ",") && $0 != "." }
        let bits = whole.split(separator: mark, omittingEmptySubsequences: false)
        guard bits.count > 1, let head = bits.first else { return false }
        let first = head.drop { $0 == "-" || $0 == "+" }
        return (1...3).contains(first.count) && bits.dropFirst().allSatisfy { $0.count == 3 && $0.utf8.allSatisfy(FLexer.isDigit) }
    }

    static func hasWildcard(_ s: String) -> Bool { s.utf16.count <= Pattern.maxLength && s.utf8.contains { $0 == 42 || $0 == 63 || $0 == 126 } }

    /// Шаблон: «*» — сколько угодно, «?» — один знак, «~» — следующий знак буквально. Оба текста уже строчными.
    struct Pattern {
        enum Part: Equatable { case any, one, char(Character) }
        /// Длиннее шаблонов Excel не принимает.
        static let maxLength = 255
        var parts: [Part] = []
        init(_ s: String) {
            var tilde = false
            for c in s {
                if tilde { if c != "*", c != "?", c != "~" { parts.append(.char("~")) }; parts.append(.char(c)); tilde = false; continue }
                switch c {
                case "~": tilde = true
                case "*": if parts.last != .any { parts.append(.any) }
                case "?": parts.append(.one)
                default: parts.append(.char(c))
                }
            }
            if tilde { parts.append(.char("~")) }
        }

        /// Совпадение целиком. Без возвратов вглубь: время — не больше длины, умноженной на длину.
        func matches(_ text: [Character]) -> Bool { match(text, from: 0, prefix: false).found }

        /// Первое место, с которого текст подходит под шаблон.
        func first(in text: [Character]) -> Int? {
            for k in 0...text.count {
                let m = match(text, from: k, prefix: true)
                if m.found { return k }
                // Дошли до «*» и не нашли остаток — дальше его тем более нет.
                if m.starred { return nil }
            }
            return nil
        }

        private func match(_ text: [Character], from: Int, prefix: Bool) -> (found: Bool, starred: Bool) {
            var t = from, p = 0, star = -1, mark = 0
            while true {
                if p == parts.count, prefix || t == text.count { return (true, star >= 0) }
                if p < parts.count, parts[p] == .any { star = p; mark = t; p += 1; continue }
                if t < text.count, p < parts.count, parts[p] == .one || parts[p] == .char(text[t]) { t += 1; p += 1; continue }
                guard star >= 0, mark < text.count else { return (false, star >= 0) }
                mark += 1; t = mark; p = star + 1
            }
        }
    }

    // MARK: Маска функции TEXT

    /// nil — маску не понимаем.
    static func format(_ n: Double, _ mask: String, russian: Bool) -> String? {
        let sections = split(mask)
        var section = sections[0], value = n, minus = n < 0
        if sections.count > 1, n < 0 { section = sections[1]; value = -n; minus = false }
        else if sections.count > 2, n == 0 { section = sections[2] }
        let bare = plain(section)
        if bare.lowercased() == "general" || bare.lowercased() == "основной" || bare == "@" { return string(value, russian: russian) }
        if isDate(bare) { return dateText(value, section, russian) }
        return numberText(abs(value), minus: minus, section, russian)
    }

    /// Последняя, четвёртая часть маски — для текста: «@».
    /// nil — итог длиннее предела ячейки: каждая «@» подставляет текст целиком, «@@» удваивает его.
    static func formatText(_ s: String, _ mask: String) -> String? {
        let sections = split(mask)
        let section = sections.count > 3 ? sections[3] : sections[0]
        guard plain(section).contains("@") else { return s }
        var out = "", length = 0
        let size = s.utf16.count
        walk(section) { c, literal in
            guard length <= maxLength else { return }
            let whole = !literal && c == "@"
            length += whole ? size : c.utf16.count
            if length <= maxLength { out += whole ? s : String(c) }
        }
        return length <= maxLength ? out : nil
    }

    /// Обойти маску: буквальные знаки — в кавычках и после «\»; «[Красный]» выбрасывается.
    private static func walk(_ mask: String, _ body: (Character, Bool) -> Void) {
        var quoted = false, escaped = false, bracket = false, padding = false
        for c in mask {
            if escaped { body(c, true); escaped = false }
            else if padding { body(" ", true); padding = false }
            else if quoted { if c == "\"" { quoted = false } else { body(c, true) } }
            else if bracket { if c == "]" { bracket = false } }
            else if c == "\"" { quoted = true } else if c == "\\" { escaped = true } else if c == "[" { bracket = true }
            else if c == "_" { padding = true } else { body(c, false) }
        }
    }

    private static func plain(_ mask: String) -> String {
        var out = ""
        walk(mask) { c, literal in if !literal { out.append(c) } }
        return out
    }

    private static func split(_ mask: String) -> [String] {
        var out = [""], quoted = false, escaped = false
        for c in mask {
            if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted.toggle() }
            else if c == ";", !quoted { out.append(""); continue }
            out[out.count - 1].append(c)
        }
        return out
    }

    /// Русские буквы масок: «ДД.ММ.ГГГГ чч:мм».
    private static let letters: [Character: Character] = ["д": "d", "м": "m", "г": "y", "ч": "h", "с": "s", "d": "d", "m": "m", "y": "y", "h": "h", "s": "s"]

    private static func isDate(_ bare: String) -> Bool {
        !bare.contains("0") && !bare.contains("#") && bare.lowercased().contains { letters[$0] != nil }
    }

    static let monthsRussian = ["январь", "февраль", "март", "апрель", "май", "июнь", "июль", "август", "сентябрь", "октябрь", "ноябрь", "декабрь"]
    static let monthsEnglish = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    static let daysRussian = ["воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота"]
    static let daysEnglish = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let shortDaysRussian = ["Вс", "Пн", "Вт", "Ср", "Чт", "Пт", "Сб"]

    private static func dateText(_ n: Double, _ mask: String, _ russian: Bool) -> String? {
        guard let p = FDates.parts(n) else { return nil }
        // Части: буква и сколько раз подряд, либо буквальный знак.
        var runs: [(Character, Int, Bool)] = []
        var cyrillic = false
        walk(mask) { c, literal in
            let low = Character(c.lowercased())
            if !literal, let l = letters[low] {
                if !c.isASCII { cyrillic = true }
                if let last = runs.last, last.2, last.0 == l { runs[runs.count - 1].1 += 1 } else { runs.append((l, 1, true)) }
            } else { runs.append((c, 1, false)) }
        }
        let russian = russian || cyrillic
        let marks = runs.indices.filter { runs[$0].2 }
        // «AM/PM»: буква m внутри — не месяц.
        let twelve = mask.uppercased().contains("AM/PM")
        func isMinute(_ i: Int) -> Bool {
            guard let k = marks.firstIndex(of: i), runs[i].1 <= 2 else { return false }
            return (k > 0 && runs[marks[k - 1]].0 == "h") || (k + 1 < marks.count && runs[marks[k + 1]].0 == "s")
        }
        func pad(_ v: Int, _ count: Int) -> String { count >= 2 && v < 10 ? "0\(v)" : "\(v)" }
        var out = "", i = 0
        while i < runs.count {
            let (c, count, mark) = runs[i]
            if twelve, !mark, c == "A" || c == "a", i + 3 < runs.count { out += p.hour < 12 ? "AM" : "PM"; i += runs[i...].prefix { "AaMmPp/".contains($0.0) }.count; continue }
            guard mark else { out.append(c); i += 1; continue }
            switch c {
            case "d":
                let w = FDates.weekday(n) - 1
                if count <= 2 { out += pad(p.day, count) }
                else if count == 3 { out += russian ? shortDaysRussian[w] : String(daysEnglish[w].prefix(3)) }
                else { out += russian ? daysRussian[w] : daysEnglish[w] }
            case "m":
                if isMinute(i) { out += pad(p.minute, count) }
                else if count <= 2 { out += pad(p.month, count) }
                else {
                    let name = russian ? monthsRussian[p.month - 1] : monthsEnglish[p.month - 1]
                    if count == 3 { out += name.prefix(3) } else if count == 5 { out += name.prefix(1).uppercased() }
                    else { out += russian ? name.prefix(1).uppercased() + name.dropFirst() : name }
                }
            case "y": out += count <= 2 ? pad(p.year % 100, 2) : String(p.year)
            case "h": let h = twelve ? (p.hour + 11) % 12 + 1 : p.hour; out += pad(h, count)
            default: out += pad(p.second, count)
            }
            i += 1
        }
        return out
    }

    private static func numberText(_ n: Double, minus: Bool, _ mask: String, _ russian: Bool) -> String? {
        let bare = plain(mask)
        guard bare.contains(where: { $0 == "0" || $0 == "#" || $0 == "?" }) else {
            var out = ""
            walk(mask) { c, _ in out.append(c) }
            return (minus ? "-" : "") + out
        }
        if bare.uppercased().contains("E+") || bare.uppercased().contains("E-") || bare.contains("/") { return nil }
        // Чем в маске отделены дроби и тысячи: «#,##0.00» — по-английски, «# ##0,00» — по-русски.
        let dot = bare.contains("."), english = dot || bare.contains("#,#") || bare.contains("0,0") && !russian
        let point: Character = dot || english ? "." : ",", group: Character = english ? "," : " "
        var before: [Character] = [], after: [Character] = [], head = "", tail = "", seenPoint = false, thousands = false
        var percents = 0, scale = 0
        // Знаки до цифр и после них; буквальные знаки посреди цифр не держим — кроме разделителей.
        walk(mask) { c, literal in
            let digit = !literal && (c == "0" || c == "#" || c == "?")
            if digit { if seenPoint { after.append(c) } else { before.append(c) }; tail = ""; scale = 0; return }
            if !literal, c == point, !seenPoint, !(before.isEmpty && !dot) || c == "." { seenPoint = true; return }
            if !literal, c == group, !before.isEmpty, !seenPoint { scale += 1; if c == " " { tail.append(c) }; return }
            if !literal, c == "%" { percents += 1 }
            if before.isEmpty, !seenPoint { head.append(c) } else { tail.append(c) }
        }
        thousands = english ? bare.contains("#,#") || bare.contains("0,0") || bare.contains("#,0") : bare.contains("# #") || bare.contains("0 0") || bare.contains("# 0")
        // Запятая после последней цифры — «в тысячах».
        let inThousands = group == "," ? scale : 0
        let value = FMath.round(n * pow(100, Double(percents)) / pow(1000, Double(inThousands)), Double(after.count), .half)
        guard value.isFinite, after.count <= 30 else { return nil }
        let printed = String(format: "%.\(after.count)f", value).split(separator: ".")
        var whole = String(printed[0]), rest = printed.count > 1 ? Array(printed[1]) : []
        let least = before.filter { $0 == "0" }.count
        if whole == "0", least == 0 { whole = "" }
        while whole.count < least { whole = "0" + whole }
        while let c = rest.last, c == "0", after[rest.count - 1] == "#" { rest.removeLast() }
        if thousands {
            var g = ""
            for (k, c) in whole.reversed().enumerated() { if k > 0, k % 3 == 0 { g.append(group) }; g.append(c) }
            whole = String(g.reversed())
        }
        let body = whole + (seenPoint ? String(point) + String(rest) : "")
        let zero = value == 0
        return (minus && !zero ? "-" : "") + head + body + tail
    }
}

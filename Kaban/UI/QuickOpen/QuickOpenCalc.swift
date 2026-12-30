import Foundation

/// Счёт в строке ⌘K: «1500*1,2», «340+20%», «20% от 340». Своего разбора, без `NSExpression`: тот падает на мусоре.
/// Ничего не грузит и никуда не отправляет. Показывается только настоящее выражение — с действием, числом и без
/// лишних слов: адрес, дата, строка прокси и «shop 2+2» счётом не становятся.
enum QuickOpenCalc {
    /// Выражения длиннее не разбираем; скобки вложенные глубже — тоже.
    static let maxLength = 80
    static let maxDepth = 12

    /// Пункт «= ответ» для запроса; nil — это не счёт.
    @MainActor static func item(for query: String, locale: Locale = .current) -> QuickOpenItem? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard looksLikeMath(q), ProxyPasteAssign.recognize(q) == nil, let value = evaluate(q) else { return nil }
        return QuickOpenItem(id: "answer", group: .answer, symbol: "equal.square", title: "= " + shown(value, locale: locale), subtitle: q,
                             action: .copy(plain(value, locale: locale)))
    }

    /// Есть действие (или «%»), нет букв (кроме «от» и «of» после процента) и это не дата.
    static func looksLikeMath(_ q: String) -> Bool {
        guard !q.isEmpty, q.count <= maxLength, q.contains(where: \.isNumber) else { return false }
        if q.range(of: #"^\d{1,4}[-./]\d{1,2}[-./]\d{2,4}$"#, options: .regularExpression) != nil { return false }   // даты
        return q.contains { "+-*/^%×÷()".contains($0) }
    }

    /// Ответ для показа: пробелы между тысячами, не больше шести знаков после запятой.
    static func shown(_ v: Double, locale: Locale = .current) -> String { format(v, locale: locale, grouping: true) }

    /// Ответ для копирования: без пробелов между тысячами, запятая или точка — как принято в языке.
    static func plain(_ v: Double, locale: Locale = .current) -> String { format(v, locale: locale, grouping: false) }

    private static func format(_ v: Double, locale: Locale, grouping: Bool) -> String {
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = .decimal
        f.usesGroupingSeparator = grouping
        f.maximumFractionDigits = 6
        f.minimumFractionDigits = 0
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    // MARK: Разбор

    /// Значение выражения; nil — не выражение, деление на ноль или не число.
    static func evaluate(_ raw: String) -> Double? {
        guard raw.count <= maxLength else { return nil }
        var s = raw.lowercased()
        s = s.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
        s = s.replacingOccurrences(of: ",", with: ".")
        // «20% от 340» → «20/100*340»
        s = s.replacingOccurrences(of: #"(\d+(?:\.\d+)?)\s*%\s*(?:от|of)\s+"#, with: "$1/100*", options: .regularExpression)
        // «1 500» → «1500»: пробел между тысячами (группа ровно из трёх цифр).
        s = s.replacingOccurrences(of: #"(?<=\d) (?=\d{3}(?!\d))"#, with: "", options: .regularExpression)
        var p = Parser(Array(s.filter { !$0.isWhitespace }))
        guard let v = p.expression(depth: 0), p.atEnd, v.isFinite, abs(v) < 1e15 else { return nil }
        return v
    }

    private struct Parser {
        let chars: [Character]
        var i = 0
        init(_ chars: [Character]) { self.chars = chars }

        var atEnd: Bool { i >= chars.count }
        func peek() -> Character? { i < chars.count ? chars[i] : nil }

        /// сумма: «a + b%» — это a и ещё b процентов от a, как в Google и в калькуляторе Mac.
        mutating func expression(depth: Int) -> Double? {
            guard depth <= QuickOpenCalc.maxDepth, var left = term(depth: depth)?.value else { return nil }
            while let c = peek(), c == "+" || c == "-" {
                i += 1
                guard let right = term(depth: depth) else { return nil }
                let amount = right.percent ? left * right.value : right.value
                left = c == "+" ? left + amount : left - amount
            }
            return left
        }

        mutating func term(depth: Int) -> (value: Double, percent: Bool)? {
            guard var left = power(depth: depth) else { return nil }
            while let c = peek(), c == "*" || c == "/" {
                i += 1
                guard let right = power(depth: depth)?.value else { return nil }
                if c == "*" { left.value *= right } else {
                    guard right != 0 else { return nil }
                    left.value /= right
                }
                left.percent = false
            }
            return left
        }

        /// степень справа налево: 2^3^2 = 2^9.
        mutating func power(depth: Int) -> (value: Double, percent: Bool)? {
            guard let base = unary(depth: depth) else { return nil }
            if peek() == "^" {
                i += 1
                guard let exp = power(depth: depth)?.value else { return nil }
                let r = pow(base.value, exp)
                return r.isFinite ? (r, false) : nil
            }
            return base
        }

        mutating func unary(depth: Int) -> (value: Double, percent: Bool)? {
            // Минус слабее степени («-2^2» = −4) и не отнимает у числа знак процента («100+-5%» = 95).
            if peek() == "-" { i += 1; return power(depth: depth).map { (-$0.value, $0.percent) } }
            if peek() == "+" { i += 1; return unary(depth: depth) }
            return primary(depth: depth)
        }

        mutating func primary(depth: Int) -> (value: Double, percent: Bool)? {
            guard let c = peek() else { return nil }
            var value: Double
            if c == "(" {
                i += 1
                guard let inner = expression(depth: depth + 1), peek() == ")" else { return nil }
                i += 1
                value = inner
            } else if c.isASCII, c.isNumber || c == "." {
                let start = i
                var dots = 0
                while let d = peek(), d.isASCII, d.isNumber || d == "." { if d == "." { dots += 1 }; i += 1 }
                guard dots <= 1, i - start <= 18, let n = Double(String(chars[start..<i])) else { return nil }
                value = n
            } else { return nil }
            if peek() == "%" { i += 1; return (value / 100, true) }
            return (value, false)
        }
    }
}

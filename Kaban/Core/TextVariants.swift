import Foundation

/// Общий разборщик вариантов текста: `{привет|здравствуйте}` — случайный из вариантов, `{профиль}` — подстановка.
/// Нужен быстрым ответам и синхронизатору («свой текст в каждое окно»).
///
/// Правила:
/// - варианты делятся чертой `|`, могут быть пустыми (`{!|}` — знак есть или нет) и вложенными (`{а|б {в|г}}`);
/// - скобки без черты — подстановка из `values`, регистр имени и пробелы по краям не важны; имя незнакомо — текст остаётся как есть;
/// - подставленное значение второй раз не разбирается: профиль с именем «{а|б}» так и подставится;
/// - `\{`, `\}`, `\|` и `\\` — сами знаки; остальные обратные черты не трогаются;
/// - скобка без пары — обычный знак: набранное человеком не теряется никогда.
enum TextVariants {
    /// Глубже этого вложенные скобки считаются обычным текстом (защита от вставленного мусора).
    static let maxDepth = 24

    /// Готовый текст: варианты выбраны случайно, подстановки сделаны.
    static func render(_ text: String, values: [String: String] = [:]) -> String {
        var rng = SystemRandomNumberGenerator()
        return render(text, values: values, using: &rng)
    }

    /// То же со своим источником случайности (тесты, повторяемый выбор).
    static func render<R: RandomNumberGenerator>(_ text: String, values: [String: String] = [:], using rng: inout R) -> String {
        guard text.contains("{") || text.contains("\\") else { return text }
        let known = Dictionary(values.map { (key($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        return pick(parse(text), known, &rng)
    }

    /// Сколько разных текстов может получиться (одинаковые варианты не вычитаются). Больше миллиона — миллион.
    static func count(_ text: String) -> Int { combinations(parse(text)) }

    // MARK: - Разбор

    private indirect enum Node {
        case text(String)
        /// Скобки без черты: имя подстановки и как это было написано.
        case name(String, raw: String)
        case choice([[Node]])
    }

    private static func key(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private static func parse(_ text: String) -> [Node] {
        let s = Array(text)
        return nodes(s, 0, s.count, pairs(s), 0)
    }

    private static func isEscape(_ s: [Character], _ i: Int, _ end: Int) -> Bool {
        s[i] == "\\" && i + 1 < end && "{}|\\".contains(s[i + 1])
    }

    /// Открывающая скобка → её закрывающая. Скобок без пары здесь нет.
    private static func pairs(_ s: [Character]) -> [Int: Int] {
        var open: [Int] = [], out: [Int: Int] = [:], i = 0
        while i < s.count {
            if isEscape(s, i, s.count) { i += 2; continue }
            if s[i] == "{" { open.append(i) } else if s[i] == "}", let o = open.popLast() { out[o] = i }
            i += 1
        }
        return out
    }

    private static func nodes(_ s: [Character], _ from: Int, _ to: Int, _ pairs: [Int: Int], _ depth: Int) -> [Node] {
        var out: [Node] = [], plain = "", i = from
        while i < to {
            if isEscape(s, i, to) { plain.append(s[i + 1]); i += 2; continue }
            guard s[i] == "{", let close = pairs[i], close < to, depth < maxDepth else { plain.append(s[i]); i += 1; continue }
            if !plain.isEmpty { out.append(.text(plain)); plain = "" }
            let bars = topBars(s, i + 1, close, pairs)
            if bars.isEmpty {
                let inner = nodes(s, i + 1, close, pairs, depth + 1)
                if inner.isEmpty {
                    out.append(.text("{}"))
                } else if inner.count == 1, case .text(let name) = inner[0] {
                    out.append(.name(name, raw: "{" + name + "}"))
                } else {   // «{ {а|б} }» — внешние скобки остаются текстом, внутри разбираем
                    out.append(.text("{"))
                    out += inner
                    out.append(.text("}"))
                }
            } else {
                var options: [[Node]] = [], start = i + 1
                for b in bars + [close] { options.append(nodes(s, start, b, pairs, depth + 1)); start = b + 1 }
                out.append(.choice(options))
            }
            i = close + 1
        }
        if !plain.isEmpty { out.append(.text(plain)) }
        return out
    }

    /// Черты этого уровня: внутри вложенных скобок и экранированные не считаются.
    private static func topBars(_ s: [Character], _ from: Int, _ to: Int, _ pairs: [Int: Int]) -> [Int] {
        var out: [Int] = [], i = from
        while i < to {
            if isEscape(s, i, to) { i += 2; continue }
            if s[i] == "{", let c = pairs[i], c < to { i = c + 1; continue }
            if s[i] == "|" { out.append(i) }
            i += 1
        }
        return out
    }

    // MARK: - Сборка

    private static func pick<R: RandomNumberGenerator>(_ nodes: [Node], _ values: [String: String], _ rng: inout R) -> String {
        var out = ""
        for n in nodes {
            switch n {
            case .text(let t): out += t
            case .name(let name, let raw): out += values[key(name)] ?? raw
            case .choice(let options): out += pick(options[Int.random(in: 0..<options.count, using: &rng)], values, &rng)
            }
        }
        return out
    }

    private static func combinations(_ nodes: [Node]) -> Int {
        let top = 1_000_000
        var total = 1
        for case .choice(let options) in nodes {
            let sum = options.reduce(0) { min(top, $0 + combinations($1)) }
            total = min(top, total * sum)
        }
        return total
    }
}

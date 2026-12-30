import Foundation

/// «Свой текст в каждое окно»: разбор того, что ввёл человек, и раздача по окнам. Без интерфейса и страниц.
enum SyncText {
    enum Mode: String, CaseIterable {
        case list, template
        var title: String {
            switch self {
            case .list: String(localized: "Список")
            case .template: String(localized: "Один текст")
            }
        }
    }

    /// Подстановка в тексте. Паролей, кодов входа и прокси здесь нет намеренно.
    enum Field: CaseIterable {
        case name, number
        /// Как пишется в тексте (на языке интерфейса).
        var token: String {
            switch self {
            case .name: String(localized: "{имя}")
            case .number: String(localized: "{номер}")
            }
        }
    }

    /// Строка на окно. Пустая строка в середине — «этому окну ничего», пустые в конце не считаются.
    static func lines(_ text: String) -> [String] {
        var out = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        while out.last?.isEmpty == true { out.removeLast() }
        return out
    }

    /// Что попадёт в каждое окно (в порядке окон); nil — ничего. `seed` меняет выбор вариантов: пока он прежний,
    /// раздача не меняется, и вставлено будет ровно то, что показано.
    static func assign(_ mode: Mode, text: String, names: [String], seed: UInt64) -> [String?] {
        switch mode {
        case .list:
            let l = lines(text)
            return names.indices.map { $0 < l.count && !l[$0].isEmpty ? l[$0] : nil }
        case .template:
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return names.map { _ in nil } }
            var used = Set<String>()
            return names.enumerated().map { i, name in
                var rng = SyncTextRandom(seed: seed &+ UInt64(i) &* 0x9E37_79B9)
                var out = ""
                // Разным окнам — разные тексты, пока вариантов хватает.
                for _ in 0..<24 {
                    // Сравниваем выбор вариантов, а не готовый текст: имя и номер и так у всех разные.
                    var same = rng
                    let choice = render(text, name: "", number: 0, using: &same)
                    out = render(text, name: name, number: i + 1, using: &rng)
                    if used.insert(choice).inserted { break }
                }
                return out.isEmpty ? nil : out
            }
        }
    }

    /// `{а|б}` — случайный вариант (можно вложенно), `{имя}` и `{номер}` — подстановки, прочие скобки остаются как есть.
    static func render<R: RandomNumberGenerator>(_ template: String, name: String, number: Int, using rng: inout R) -> String {
        // Общий разборщик: подставленное имя второй раз не разбирается, незнакомые скобки остаются как набраны.
        var values = QuickReplies.nameValues(name)
        for k in ["номер", "number"] { values[k] = String(number) }
        return TextVariants.render(template, values: values, using: &rng)
    }

    /// Сколько окон получат текст, который уже достался другому окну.
    static func repeats(_ texts: [String?]) -> Int {
        let t = texts.compactMap { $0 }
        return t.count - Set(t).count
    }
}

/// Случайность, которую можно повторить (SplitMix64).
struct SyncTextRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

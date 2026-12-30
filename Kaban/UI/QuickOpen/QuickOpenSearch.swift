import AppKit

// Быстрый поиск ⌘K — чистая часть: пункты, группы, сопоставление с запросом, ранжирование.
// Список быстрых результатов — в памяти. После паузы к нему добавляются совпадения из местных файлов и почты.

/// Группа результатов (порядок групп на экране — порядок здесь).
enum QuickOpenGroup: Int, CaseIterable, Comparable, Sendable {
    case answer, web, tabs, closed, target, profiles, commands, materials, messages, bookmarks, history, help

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var title: String {
        switch self {
        case .answer: String(localized: "Ответ")
        case .web: String(localized: "Интернет")
        case .tabs: String(localized: "Открытые вкладки")
        case .closed: String(localized: "Недавно закрытые")
        case .target: String(localized: "Профиль для ссылки")
        case .profiles: String(localized: "Профили")
        case .commands: String(localized: "Команды")
        case .materials: String(localized: "Документы и заметки")
        case .messages: String(localized: "Письма")
        case .bookmarks: String(localized: "Закладки")
        case .history: String(localized: "История")
        case .help: String(localized: "Справка")
        }
    }

    /// Сколько пунктов группы показывать.
    func limit(emptyQuery: Bool) -> Int {
        switch self {
        case .answer: 1
        case .web: 3
        case .tabs: emptyQuery ? 6 : 8
        case .closed: emptyQuery ? 5 : 6
        case .target: emptyQuery ? 8 : 12
        case .profiles: emptyQuery ? 5 : 8
        case .commands: emptyQuery ? 6 : 8
        // Своя группа (приём из Kaban Desk): документы и заметки не вытесняют команды и не вытесняются ими.
        case .materials: emptyQuery ? 4 : 8
        case .messages: emptyQuery ? 3 : 6
        case .bookmarks: 6
        case .history: 8
        case .help: 4
        }
    }
}

/// Что сделать с пунктом. Ввод — основное действие, ⌘Ввод — второе (`alternate`).
enum QuickOpenAction: Equatable, Sendable {
    /// Перейти к вкладке (в любом окне и профиле).
    case tab(UUID)
    /// Вернуть закрытую вкладку (по знаку записи `ClosedTab.id`) на прежнее место.
    case reopen(UUID)
    /// Набранный адрес: выбрать профиль, в котором его открыть.
    case linkInProfile(URL)
    /// Выбран профиль для ссылки: открыть там (⌘Ввод — ещё и запомнить сайт за профилем).
    case openLink(URL, UUID)
    /// Профиль: открыть окно или показать в пульте.
    case profile(UUID)
    /// Закладка или страница истории: в текущей вкладке, ⌘Ввод — в новой.
    case page(URL)
    /// Команда — по её коду в таблице `QuickOpenCommand.all`.
    case command(String)
    case message(MailMessageKey, QuickOpenFilter, UUID?)
    /// Свой список профилей («Открыть список «Клиент X»»): показать его в пульте.
    case list(UUID)
    /// Раздел справки.
    case help(String)
    /// «Искать в интернете».
    case search(String)
    /// «Открыть адрес».
    case address(URL)
    /// Строка прокси: добавить; с профилем — ещё и назначить ему (после вопроса).
    case proxy(String, assign: UUID?)
    /// Ответ счёта («340+20%» → «408»): Ввод копирует его.
    case copy(String)
}

/// Пункт результатов. Поля поиска нормализованы заранее (`QuickOpenText.fold`).
struct QuickOpenItem: Identifiable {
    let id: String
    let group: QuickOpenGroup
    let symbol: String
    var emoji: String?
    var image: NSImage?
    let title: String
    var subtitle: String = ""
    /// Справа: номер профиля, профиль чужой вкладки, сочетание клавиш команды.
    var badge: String?
    let action: QuickOpenAction
    /// Чем больше — тем выше в своей группе при равном совпадении (посещения, «это окно», недавно открытый профиль).
    var boost: Double = 0
    /// Показывать при пустом запросе.
    var showWhenEmpty = false
    var ownerID: UUID?
    var modified: Date?
    /// Номер профиля («#12»).
    var number: Int?
    /// Нормализованное название — главное поле поиска.
    private(set) var key: String = ""
    /// Нормализованные прочие поля: адрес, группа, теги, синонимы команды; у профиля — ещё аккаунты (сайт и имя
    /// сохранённого входа) и заметка.
    private(set) var extra: String = ""
    /// Первые буквы слов названия («нп» → «Новый профиль»): считаются раз при сборке, а не на каждую букву запроса.
    private let initials: String

    init(id: String, group: QuickOpenGroup, symbol: String, title: String, subtitle: String = "", badge: String? = nil,
         action: QuickOpenAction, keywords: [String] = [], number: Int? = nil, boost: Double = 0, showWhenEmpty: Bool = false,
         searchSubtitle: Bool = true, ownerID: UUID? = nil, modified: Date? = nil) {
        self.ownerID = ownerID
        self.modified = modified
        self.id = id
        self.group = group
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.action = action
        self.number = number
        self.boost = boost
        self.showWhenEmpty = showWhenEmpty
        key = QuickOpenText.fold(title)
        initials = QuickOpenText.initials(key)
        extra = QuickOpenText.fold(((searchSubtitle ? [subtitle] : []) + keywords).filter { !$0.isEmpty }.joined(separator: " "))
    }

    /// Совпадение с запросом: nil — не подходит, иначе очки (больше — лучше). Подходит, если подходит каждое слово.
    func score(_ terms: [QuickOpenText.Term]) -> Double? {
        var total = 0.0
        for t in terms {
            switch t {
            case .number(let n):
                guard number == n else { return nil }
                total += 100
            case .text(let w):
                if let number, Int(w) == number { total += 50; continue }   // «12» без «#»: слово в названии важнее
                if key == w { total += 100 }
                else if key.hasPrefix(w) { total += 80 }
                else if QuickOpenText.hasWordPrefix(key, w) { total += 60 }
                else if key.contains(w) { total += 40 }
                else if QuickOpenText.hasWordPrefix(extra, w) { total += 25 }
                else if extra.contains(w) { total += 15 }
                else if w.count >= 2, initials.hasPrefix(w) { total += 20 }   // «нп» → «Новый профиль» (KK33)
                else { return nil }
            }
        }
        return total + boost
    }
}

/// Группа с пунктами — как на экране.
struct QuickOpenSection: Identifiable {
    let group: QuickOpenGroup
    let items: [QuickOpenItem]
    var id: Int { group.rawValue }
}

enum QuickOpenText {
    enum Term: Equatable {
        case text(String)
        /// «#12», «№12» — только номер профиля.
        case number(Int)
    }

    /// Нижний регистр, без диакритики, «ё» = «е», «й» = «и» (одинаково для запроса и данных).
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func terms(_ query: String) -> [Term] {
        fold(query).split(whereSeparator: \.isWhitespace).compactMap { raw -> Term? in
            let w = String(raw)
            if let first = w.first, first == "#" || first == "№" {
                let digits = w.dropFirst()
                if digits.isEmpty { return nil }
                if let n = Int(digits) { return .number(n) }
                return .text(String(digits))
            }
            // «@shop_brand» — так называют аккаунт, а сохранён он без «@» (в заметке с «@» найдётся тоже).
            if w.hasPrefix("@"), w.count > 1 { return .text(String(w.dropFirst())) }
            return .text(w)
        }
    }

    /// Повторы слов не ищутся заново: вставленная строка из тысяч одинаковых слов — это тот же запрос из одного слова,
    /// а не тысячи проходов по каждому профилю. Порядок слов прежний. Разных слов — не больше `termLimit`.
    static let termLimit = 32
    static func distinct(_ terms: [Term]) -> [Term] {
        var out: [Term] = []
        for t in terms where !out.contains(t) {
            out.append(t)
            if out.count == termLimit { break }
        }
        return out
    }

    /// Слово `w` начинается с начала какого-нибудь слова в `s` (после пробела, точки, дефиса, слэша…).
    static func hasWordPrefix(_ s: String, _ w: String) -> Bool {
        var from = s.startIndex
        while let r = s.range(of: w, range: from..<s.endIndex) {
            if r.lowerBound == s.startIndex { return true }
            let before = s[s.index(before: r.lowerBound)]
            if !before.isLetter && !before.isNumber { return true }
            from = s.index(after: r.lowerBound)
        }
        return false
    }

    /// Первые буквы слов названия: «новый профиль с прокси» → «нпсп». Слова режутся по всему, что не буква и не цифра.
    /// Одно слово даёт одну букву, а запрос короче двух букв не ищется — отдельные слова так не находятся.
    static func initials(_ s: String) -> String {
        var out = ""
        var inWord = false
        for ch in s {
            if ch.isLetter || ch.isNumber {
                if !inWord { out.append(ch); inWord = true }
            } else { inWord = false }
        }
        return out
    }

    // Раскладки: набрали «ghjabkb» вместо «профили» — ищем и так.
    private static let en = Array("`qwertyuiop[]asdfghjkl;'zxcvbnm,./~QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>?")
    private static let ru = Array("ёйцукенгшщзхъфывапролджэячсмитьбю.ЁЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮ,")
    private static let enToRu: [Character: Character] = Dictionary(zip(en, ru), uniquingKeysWith: { a, _ in a })
    private static let ruToEn: [Character: Character] = Dictionary(zip(ru, en), uniquingKeysWith: { a, _ in a })

    /// Тот же набор клавиш в другой раскладке (латиница ↔ кириллица). nil — менять нечего.
    static func otherLayout(_ s: String) -> String? {
        let letters = s.filter(\.isLetter)
        guard !letters.isEmpty else { return nil }
        let latin = letters.allSatisfy { $0.isASCII }
        let map = latin ? enToRu : ruToEn
        if !latin && !letters.allSatisfy({ ruToEn[$0] != nil }) { return nil }
        let out = String(s.map { map[$0] ?? $0 })
        return out == s ? nil : out
    }
}

/// Всё, что можно найти, — собрано один раз при открытии окна.
struct QuickOpenIndex {
    var items: [QuickOpenItem]

    /// Результаты по группам. Пустой запрос — короткие подборки (вкладки, недавние профили, частые команды).
    func search(_ query: String) -> [QuickOpenSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = QuickOpenText.distinct(QuickOpenText.terms(trimmed))
        // (пункт, очки, место в списке): при равных очках — порядок сборки (он уже осмысленный).
        var buckets: [QuickOpenGroup: [(item: QuickOpenItem, score: Double, order: Int)]] = [:]
        for (i, it) in items.enumerated() where it.group != .help || trimmed.count >= HelpSearch.minQuery {
            if terms.isEmpty {
                if it.showWhenEmpty || it.modified != nil {
                    buckets[it.group, default: []].append((it, it.modified?.timeIntervalSince1970 ?? it.boost, i))
                }
            } else if let s = it.score(terms) {
                buckets[it.group, default: []].append((it, s, i))
            }
        }
        return QuickOpenGroup.allCases.compactMap { g in
            guard let list = buckets[g], !list.isEmpty else { return nil }
            let top = list.sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
                .prefix(g.limit(emptyQuery: terms.isEmpty)).map(\.item)
            return QuickOpenSection(group: g, items: Array(top))
        }
    }
}

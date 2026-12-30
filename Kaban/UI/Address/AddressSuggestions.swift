import Foundation

/// Одна строка списка подсказок под адресной строкой.
struct Suggestion: Equatable {
    enum Kind { case url, bookmark, history, search, tab }
    var kind: Kind
    var title: String
    var detail = ""
    /// Что открыть по Вводу: адрес или «kaban-tab:<id>» — переход на открытую вкладку.
    var value: String

    var symbol: String {
        switch kind {
        case .url: "globe"; case .bookmark: "star"; case .history: "clock"; case .search: "magnifyingglass"; case .tab: "square.on.square"
        }
    }
}

/// Сборка списка подсказок: «запрос → список». Без окна и без сети — проверяется тестами и годится для замеров скорости.
@MainActor
enum AddressSuggestions {
    /// Сколько строк каждого вида попадает в список.
    static let bookmarkLimit = 3, historyLimit = 5, tabLimit = 3, remoteLimit = 5
    /// Сколько адресов просматривается для дописывания.
    static let completionHistoryLimit = 20, completionBookmarkLimit = 10

    /// Что нашлось в истории и закладках на одну букву. Спрашиваем базу один раз — ответ нужен дважды: дописать адрес и собрать список.
    struct Matches {
        var history: [HistoryEntry] = []
        var bookmarks: [Bookmark] = []
    }

    static func matches(_ query: String, profileID: UUID?, app: BrowserApp = .shared) -> Matches {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return Matches() }
        return Matches(history: profileID.map { app.history.search($0, q, limit: completionHistoryLimit) } ?? [],
                       bookmarks: Array(app.bookmarks.search(q, in: profileID).prefix(completionBookmarkLimit)))
    }

    /// Местные подсказки по порядку: дописанный адрес, набранный адрес, закладки, история, открытые вкладки, поиск.
    /// - Parameters:
    ///   - completion: адрес, дописанный в строке (он идёт первой строкой, и Ввод откроет его, как в Safari).
    ///   - openTabs: вкладки окна, кроме выбранной.
    ///   - matches: уже найденное на этот запрос (нет — найдём здесь).
    static func local(query: String, completion: String? = nil, profileID: UUID?, openTabs: [BrowserTab], matches found: Matches? = nil, app: BrowserApp = .shared) -> [Suggestion] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var items: [Suggestion] = []
        if let completion, case .url(let u)? = AddressParser.parse(completion) {
            items.append(Suggestion(kind: .history, title: completion, detail: u.absoluteString, value: completion))
        }
        if case .url(let u)? = AddressParser.parse(q) { items.append(Suggestion(kind: .url, title: u.absoluteString, value: u.absoluteString)) }
        let found = found ?? matches(q, profileID: profileID, app: app)
        for b in found.bookmarks.prefix(bookmarkLimit) {
            items.append(Suggestion(kind: .bookmark, title: b.title, detail: b.url, value: b.url))
        }
        for h in found.history.prefix(historyLimit) {
            items.append(Suggestion(kind: .history, title: h.title.isEmpty ? h.url : h.title, detail: h.url, value: h.url))
        }
        items += tabs(matching: q, in: openTabs)
        if AddressParser.refusal(q) != nil { return dedupe(items) }   // «data:…» и строку прокси поисковику не предлагаем
        let engine = app.settings.searchEngine
        items.append(Suggestion(kind: .search, title: String(localized: "\(q) — поиск \(engine.title)"), value: engine.searchURL(q).absoluteString))
        return dedupe(items)
    }

    /// Местные подсказки плюс ответ поисковика (в конец, без повторов).
    static func adding(remote: [String], to local: [Suggestion], engine: SearchEngine) -> [Suggestion] {
        dedupe(local + remote.prefix(remoteLimit).map { Suggestion(kind: .search, title: $0, value: engine.searchURL($0).absoluteString) })
    }

    /// Открытые вкладки, у которых запрос встречается в заголовке или адресе.
    static func tabs(matching q: String, in tabs: [BrowserTab]) -> [Suggestion] {
        let s = q.lowercased()
        return tabs.filter { $0.title.lowercased().contains(s) || ($0.url?.absoluteString.lowercased().contains(s) ?? false) }
            .prefix(tabLimit).map {
                Suggestion(kind: .tab, title: String(localized: "Перейти на вкладку: \($0.displayTitle)"), detail: $0.url?.absoluteString ?? "",
                           value: "kaban-tab:\($0.id.uuidString)")
            }
    }

    /// Одно значение — одна строка (остаётся первая); список не длиннее `SuggestionsStyle.maxRows`.
    static func dedupe(_ items: [Suggestion]) -> [Suggestion] {
        var seen = Set<String>()
        return Array(items.filter { seen.insert($0.value).inserted }.prefix(SuggestionsStyle.maxRows))
    }

    /// Адреса для дописывания: история профиля (частые сначала), затем закладки.
    static func completionCandidates(for q: String, profileID: UUID?, matches found: Matches? = nil, app: BrowserApp = .shared) -> [String] {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains(" ") else { return [] }
        let found = found ?? matches(t, profileID: profileID, app: app)
        return found.history.map(\.url) + found.bookmarks.map(\.url)
    }
}

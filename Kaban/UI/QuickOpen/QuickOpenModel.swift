import AppKit
import Combine

/// Состояние окна быстрого поиска: запрос, результаты, выбранный пункт, клавиши.
@MainActor
final class QuickOpenModel: ObservableObject {
    let scope: QuickOpenScope
    /// Выбор профиля для ссылки (`LinkInProfile`): в списке одни профили, ответа счёта и «Интернета» нет.
    let linkURL: URL?
    private(set) var index: QuickOpenIndex
    @Published var query = "" { didSet { if query != oldValue { recompute() } } }
    @Published private(set) var sections: [QuickOpenSection] = []
    /// Пункты подряд (как их проходят стрелки).
    @Published private(set) var flat: [QuickOpenItem] = []
    @Published var selection = 0
    /// Набрали в другой раскладке — показываем, по какому запросу нашли.
    @Published private(set) var layoutQuery: String?

    /// Выполнить пункт (`alternate` — ⌘Ввод). Подменяется в тестах.
    var perform: @MainActor (QuickOpenItem, Bool) -> Void
    /// Закрыть окно.
    var dismiss: @MainActor () -> Void = {}

    init(scope: QuickOpenScope, index: QuickOpenIndex, linkURL: URL? = nil, perform: @escaping @MainActor (QuickOpenItem, Bool) -> Void) {
        self.scope = scope
        self.linkURL = linkURL
        self.index = index
        self.perform = perform
        recompute()
    }

    var selected: QuickOpenItem? { flat.indices.contains(selection) ? flat[selection] : nil }

    private func recompute() {
        var found = index.search(query)
        layoutQuery = nil
        if found.isEmpty, let other = QuickOpenText.otherLayout(query) {
            let alt = index.search(other)
            if !alt.isEmpty { found = alt; layoutQuery = other }
        }
        if linkURL != nil { sections = found; flat = found.flatMap(\.items); selection = 0; return }
        let web = QuickOpenSources.web(query: query, profile: scope.dataProfileID)
        if !web.items.isEmpty {
            let s = QuickOpenSection(group: .web, items: web.items)
            if web.addressFirst { found.insert(s, at: 0) } else { found.append(s) }
        }
        if let answer = QuickOpenCalc.item(for: query) { found.insert(QuickOpenSection(group: .answer, items: [answer]), at: 0) }
        sections = found
        flat = found.flatMap(\.items)
        selection = 0
    }

    func move(_ delta: Int) {
        guard !flat.isEmpty else { return }
        selection = min(max(selection + delta, 0), flat.count - 1)
    }

    /// Перейти к первому пункту следующей (или предыдущей) группы.
    func jumpGroup(_ delta: Int) {
        guard let cur = selected else { return }
        guard let gi = sections.firstIndex(where: { $0.group == cur.group }) else { return }
        let target = min(max(gi + delta, 0), sections.count - 1)
        let start = sections.prefix(target).reduce(0) { $0 + $1.items.count }
        selection = start
    }

    /// «1»…«9» → 1…9 (для ⌘1…⌘9); остальное — nil.
    static func number(forKey key: String?) -> Int? {
        guard let key, key.count == 1, let n = Int(key), (1...9).contains(n) else { return nil }
        return n
    }

    /// Цифра на строке: только у первых девяти.
    static func numberLabel(at index: Int) -> String? { (0..<9).contains(index) ? "⌘\(index + 1)" : nil }

    /// ⌘N — выбрать и выполнить N-ю строку. false — такой строки нет (ничего не делаем).
    @discardableResult
    func pick(_ n: Int) -> Bool {
        guard flat.indices.contains(n - 1) else { return false }
        selection = n - 1
        activate(alternate: false)
        return true
    }

    func activate(alternate: Bool) {
        guard let item = selected else { AppFocus.beep(); return }
        dismiss()
        perform(item, alternate)
    }

    /// Команды поля ввода. true — обработали сами.
    func handle(_ command: Selector, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): move(-1)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): jumpGroup(1)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): jumpGroup(-1)
        case #selector(NSResponder.insertNewline(_:)): activate(alternate: modifiers.contains(.command))
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): activate(alternate: true)
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    // MARK: Подписи

    /// Что сделает Ввод для пункта.
    func primaryTitle(_ item: QuickOpenItem?) -> String {
        guard let item else { return "" }
        switch item.action {
        case .tab: return String(localized: "Перейти")
        case .reopen: return String(localized: "Вернуть вкладку")
        case .linkInProfile: return String(localized: "Выбрать профиль…")
        case .openLink: return String(localized: "Открыть в профиле")
        case .profile: return String(localized: "Открыть окно")
        case .page, .help: return String(localized: "Открыть")
        case .command: return String(localized: "Выполнить")
        case .list: return String(localized: "Показать список")
        case .search: return String(localized: "Искать")
        case .address: return String(localized: "Открыть")
        case .copy: return String(localized: "Скопировать ответ")
        case .proxy(_, let profile): return profile == nil ? String(localized: "Добавить") : String(localized: "Назначить…")
        }
    }

    /// Что сделает ⌘Ввод (nil — то же, что Ввод).
    func alternateTitle(_ item: QuickOpenItem?) -> String? {
        guard let item else { return nil }
        switch item.action {
        case .profile: return String(localized: "Показать в пульте")
        case .page, .search, .address: return scope.isControlCenter ? nil : String(localized: "В новой вкладке")
        case .openLink(let url, _): return LinkRules.commonSite([url]) == nil ? nil : String(localized: "Открыть и запомнить сайт")
        case .tab, .reopen, .linkInProfile, .command, .list, .proxy, .help, .copy: return nil
        }
    }

    /// Подпись для VoiceOver.
    func accessibilityLabel(_ item: QuickOpenItem) -> String {
        [item.title, item.subtitle, item.badge ?? "", item.group.title].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

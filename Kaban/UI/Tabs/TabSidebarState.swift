import AppKit

/// Три состояния левого меню вкладок: полное, узкая полоса значков, скрыто. Живёт внутри раскладки «Вертикальные вкладки».
enum TabSidebarState: String, CaseIterable, Sendable {
    case full, icons, hidden

    var title: String {
        switch self {
        case .full: String(localized: "Полное")
        case .icons: String(localized: "Значки")
        case .hidden: String(localized: "Скрыто")
        }
    }

    /// Ширина места, которое меню занимает у страницы (у скрытого — ноль).
    @MainActor var width: CGFloat {
        switch self {
        case .full: TabSidebarMetrics.fullWidth
        case .icons: TabSidebarMetrics.railWidth
        case .hidden: 0
        }
    }

    /// Куда прилипает меню, если границу отпустили на такой ширине (потянули к краю — значки, ещё дальше — скрыто).
    @MainActor static func snapped(width w: CGFloat) -> TabSidebarState {
        if w < TabSidebarMetrics.hideBelow { return .hidden }
        return w < TabSidebarMetrics.fullBelow ? .icons : .full
    }
}

/// Размеры и сроки левого меню. Размеры строк полного списка — `VerticalTabsMetrics`.
@MainActor
enum TabSidebarMetrics {
    static let fullWidth: CGFloat = VerticalTabsMetrics.width
    /// Узкая полоса: чуть шире правой (40), потому что слева на значке сидит ещё и метка закрепления.
    static let railWidth: CGFloat = 52
    /// Отпустили уже́ этого — скрыто; уже́ следующего — значки; шире — полное.
    static let hideBelow: CGFloat = 26
    static let fullBelow: CGFloat = 141
    /// Строка полосы значков: той же высоты, что клетка значка справа (`SidePanelStrip.cellHeight`).
    static let railRow: CGFloat = SidePanelStrip.cellHeight
    static let railIcon: CGFloat = 22
    /// Подложка под значком — того же размера и радиуса, что у значков справа (значок 26 + поле 4 с каждой стороны).
    static let railPlate: CGFloat = 34
    static let railRadius: CGFloat = 8
    /// Тонкая зона у левого края окна: при скрытом меню наведение на неё его показывает.
    static let hotEdge: CGFloat = 6
    /// Ручка для границы: её ловит курсор «влево-вправо».
    static let grip: CGFloat = 6
    /// Сколько мышь должна простоять на полосе, чтобы меню всплыло, и сколько меню держится после ухода мыши.
    static let peekDelay: TimeInterval = 0.25
    static let leaveDelay: TimeInterval = 0.3
}

/// Память состояния: на профиль (окна одного профиля ходят вместе), у частных окон — только пока они открыты.
/// Лежит одной записью `tabSidebar` в настройках (словарь «номер профиля → состояние», «*» — для всех); схема базы не меняется.
@MainActor
enum TabSidebarMemory {
    static let key = "tabSidebar"
    private static var privateStates: [ProfileRef: TabSidebarState] = [:]

    private static var table: [String: String] {
        get { BrowserApp.shared.database.json(key) ?? [:] }
        set { BrowserApp.shared.database.setJSON(key, newValue.isEmpty ? nil : newValue) }
    }

    /// Состояние «по умолчанию»: для профиля, у которого своего нет.
    static var usual: TabSidebarState {
        get { table["*"].flatMap(TabSidebarState.init(rawValue:)) ?? .full }
        set { var t = table; t["*"] = newValue == .full ? nil : newValue.rawValue; table = t }
    }

    static func state(for ref: ProfileRef) -> TabSidebarState {
        if let id = ref.profileID { return table[id.uuidString].flatMap(TabSidebarState.init(rawValue:)) ?? usual }
        return privateStates[ref] ?? usual
    }

    static func set(_ s: TabSidebarState, for ref: ProfileRef) {
        guard let id = ref.profileID else { privateStates[ref] = s; return }
        var t = table
        t[id.uuidString] = s == usual ? nil : s.rawValue
        table = t
    }

    /// Строка настроек: одно состояние для всех профилей (своё у профилей забывается).
    static func setForAll(_ s: TabSidebarState) {
        privateStates = [:]
        table = s == .full ? [:] : ["*": s.rawValue]
        // У каждого открытого окна своя копия состояния: без этого настройка доходила бы только до новых окон.
        for wc in BrowserApp.shared.windows.controllers { wc.sidebar.adopt(state(for: wc.ref)) }
    }
}

/// Всплытие полного меню над страницей, пока меню в виде значков (или скрыто): мышь постояла — всплыло, ушла — свернулось.
/// Только события, без часов: сроки ставит тот, кто вызывает; тесты подают события сами.
struct TabSidebarPeek: Equatable {
    enum Step: Equatable { case none, openSoon, closeSoon, open, close }

    private(set) var isOpen = false
    private(set) var inside = false
    /// Перетаскивание вкладки и открытое меню правой кнопки держат всплывшее меню открытым.
    private(set) var holds = 0

    var isHeld: Bool { holds > 0 }

    mutating func entered() -> Step {
        inside = true
        return isOpen ? .none : .openSoon
    }

    /// Срок ожидания вышел: открыть, если мышь всё ещё на полосе.
    mutating func openDue() -> Step {
        guard inside, !isOpen else { return .none }
        isOpen = true
        return .open
    }

    mutating func exited() -> Step {
        inside = false
        return isOpen && holds == 0 ? .closeSoon : .none
    }

    mutating func closeDue() -> Step {
        guard isOpen, !inside, holds == 0 else { return .none }
        isOpen = false
        return .close
    }

    mutating func hold() { holds += 1 }

    /// Действие закончилось (вкладку отпустили, меню закрылось). `mouseInside` — где мышь теперь:
    /// во время действия события входа и выхода не приходят.
    mutating func release(mouseInside: Bool) -> Step {
        holds = max(0, holds - 1)
        inside = mouseInside
        return isOpen && holds == 0 && !inside ? .closeSoon : .none
    }

    /// Закрыть сразу и забыть всё (выбрали вкладку, закрепили меню, сменилось состояние).
    mutating func reset() { self = TabSidebarPeek() }
}

/// Одинаковое ожидание раскрытия и закрытия у вкладок и пульта. Состояние и задачи свои у каждого меню.
@MainActor
class SidebarPeekDriver {
    private(set) var peek = TabSidebarPeek()
    private var openTimer: Task<Void, Never>?
    private var closeTimer: Task<Void, Never>?
    private let visibilityChanged: (Bool) -> Void

    init(visibilityChanged: @escaping (Bool) -> Void) {
        self.visibilityChanged = visibilityChanged
    }

    /// Срок ожидания: подменяется в проверках — тогда события подают вручную, а не часами.
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> Task<Void, Never> = { delay, work in
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if !Task.isCancelled { work() }
        }
    }
    /// Мышь сейчас над меню или над его краем (настоящее положение; в проверках подменяется).
    var pointerProbe: () -> Bool = { false }

    func entered() { react(peek.entered()) }
    func exited() { react(peek.exited()) }
    func resetPeek() { cancelTimers(); peek.reset() }

    /// Вкладку тащат или открыто меню правой кнопки: всплывшее меню не закрывать.
    func hold() { peek.hold() }

    func release() { react(peek.release(mouseInside: pointerProbe())) }

    /// Подать срок ожидания как наступивший (проверки; часы делают то же).
    func openDue() { react(peek.openDue()) }
    func closeDue() {
        if peek.isOpen, pointerProbe() { _ = peek.entered(); return }   // мышь на деле ещё над меню: событие выхода пришло зря
        react(peek.closeDue())
    }

    private func react(_ step: TabSidebarPeek.Step) {
        switch step {
        case .none: break
        case .openSoon:
            closeTimer?.cancel(); closeTimer = nil
            openTimer?.cancel()
            openTimer = after(TabSidebarMetrics.peekDelay) { [weak self] in self?.openDue() }
        case .closeSoon:
            openTimer?.cancel(); openTimer = nil
            closeTimer?.cancel()
            closeTimer = after(TabSidebarMetrics.leaveDelay) { [weak self] in self?.closeDue() }
        case .open, .close:
            visibilityChanged(peek.isOpen)
        }
    }

    func cancelTimers() {
        openTimer?.cancel(); openTimer = nil
        closeTimer?.cancel(); closeTimer = nil
    }
}

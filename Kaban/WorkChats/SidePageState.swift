// Что страница панели сайтов делает сейчас: работает, спит, ещё не открывалась или её путь в сеть закрыт.
// По этому значок, подсказка, меню и шапка колонки говорят человеку, проверяются ли сообщения. Сам сон — `WorkChatsModel.tick`.
import AppKit
import SwiftUI

/// Проверяет ли страница сообщения. Число у страницы, которая их не проверяет, — последнее известное, а не свежее.
enum SidePageState: Equatable {
    /// Загружена и не спит (или Telegram как раз проверяет себя во сне).
    case working
    /// Спит. `since` — когда уснула; `checked` — Telegram: его Kaban сам проверяет раз в 15 минут.
    case sleeping(since: Date?, checked: Bool)
    /// Путь в сеть закрыт: прокси не отвечает, прокси нет, нет интернета.
    case proxyDown, noProxy, offline
    /// Прокси проверяется: решения человека пока не нужно.
    case checking
    /// Давно ничего не нажимали: без человека Kaban страницу не открывает.
    case waiting
    /// С запуска Kaban страницу ещё не открывали.
    case notOpened

    /// Значок приглушён: сообщения сейчас не проверяются.
    var isQuiet: Bool { self != .working && self != .checking }
    /// Число на значке — на время, когда страница уснула, а не свежее.
    var isStale: Bool { if case .sleeping(_, let checked) = self { return !checked }; return false }
    /// Человеку есть что сделать: прокси, сеть или давно не нажимали.
    var needsHuman: Bool { [.proxyDown, .noProxy, .offline, .waiting].contains(self) }
    var isSleeping: Bool { if case .sleeping = self { return true }; return false }

    init(block: ProxyGateBlock) {
        switch block {
        case .noProxy: self = .noProxy
        case .down: self = .proxyDown
        case .offline: self = .offline
        case .checking, .slow: self = .checking
        }
    }
}

@MainActor
enum SidePageStateWords {
    /// Время словами: сегодняшнее — часы и минуты, иначе — с днём.
    static func time(_ d: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(date: .abbreviated, time: .shortened)
    }

    /// Строка состояния: подсказка значка, меню, шапка колонки. `own` — страница профиля (прокси у неё — профиля).
    static func line(_ s: SidePageState, own: Bool = false, now: Date = Date()) -> String {
        switch s {
        case .working: String(localized: "Работает")
        case .sleeping(_, true): String(localized: "Спит — Kaban проверяет раз в 15 минут")
        case .sleeping(let since?, _): String(localized: "Спит с \(time(since, now: now)) — сообщения не проверяются")
        case .sleeping: String(localized: "Спит — сообщения не проверяются")
        case .proxyDown: String(localized: "Прокси не отвечает — сообщения не проверяются")
        case .noProxy: own ? String(localized: "У профиля нет прокси — сообщения не проверяются") : String(localized: "Прокси удалён — сообщения не проверяются")
        case .offline: String(localized: "Нет интернета — сообщения не проверяются")
        case .checking: String(localized: "Проверяем прокси…")
        case .waiting: String(localized: "Ждёт вас — сообщения не проверяются")
        case .notOpened: String(localized: "Ещё не открывалась — сообщения не проверяются")
        }
    }

    /// То же, когда в шапке колонки тесно.
    static func short(_ s: SidePageState, now: Date = Date()) -> String {
        if case .sleeping(let since?, false) = s { return String(localized: "Спит с \(time(since, now: now))") }
        return s.isSleeping ? String(localized: "Спит") : line(s, now: now)
    }

    /// Вторая строка подсказки значка: состояние и что сделать.
    static func tip(_ s: SidePageState, unread: Int, own: Bool = false, now: Date = Date()) -> String {
        var t = line(s, own: own, now: now)
        if s.isStale, unread > 0 { t += ". " + staleCount }
        if s.isSleeping || s == .notOpened { t += ". " + String(localized: "Нажмите значок, чтобы открыть") }
        return t
    }

    static var staleCount: String { String(localized: "Число на значке — на то время, когда страница уснула") }
    static var wake: String { String(localized: "Разбудить") }
    static var wakeTip: String { String(localized: "Страница проснётся с тем же входом и тем же путём в сеть и снова начнёт проверять сообщения. Через полчаса без внимания она уснёт опять.") }

    /// Предел «Всегда на связи» — рядом с переключателем.
    static func alwaysOnLimit(used: Int) -> String {
        String(localized: "Занято \(used) из \(WorkChat.alwaysOnLimit). Остальные страницы через полчаса без внимания засыпают.")
    }
}

extension WorkChatsModel {
    /// Состояние общей страницы. Ничего не меняет и не запускает.
    func state(of c: WorkChat) -> SidePageState {
        if let b = block(c) { return SidePageState(block: b) }
        if isPaused(c) { return .waiting }
        guard let t = tab(c.id) else { return .notOpened }
        if !t.isHibernated || t.sleepCheck != nil { return online ? .working : .offline }
        return .sleeping(since: c.isTelegram ? nil : fellAsleep(t), checked: c.isTelegram)
    }

    /// Когда страница уснула: через `sleepAfter` после последнего внимания (звонок и недописанное сон откладывают —
    /// тогда настоящее время позже; ошибка — в сторону «число старше», а не «свежее»).
    func fellAsleep(_ t: BrowserTab) -> Date { min(t.lastActive.addingTimeInterval(Self.sleepAfter), clock()) }

    /// «Разбудить»: спящая страница просыпается на своём месте — та же страница, то же хранилище, тот же путь.
    /// Путь закрыт — не будим. Не перед человеком — дорисовывается за сценой, как «Всегда на связи».
    func wakeUp(_ id: UUID) {
        guard let c = store.chat(id), block(c) == nil, let t = tab(id), t.isHibernated else { return }
        prepare(id)
        if !isOnScreen(id), !t.isHibernated { Backstage.shared.host(t) }
    }

    /// Сколько страниц уже «Всегда на связи».
    var alwaysOnCount: Int { store.chats.count(where: \.alwaysOn) }
}

extension ProfileSidePages {
    /// Состояние страницы профиля: её путь — ворота профиля. Загруженную страницу закрытые ворота не трогают.
    func state(of p: MessengerPanel) -> SidePageState {
        if isSuspended(p.profileID) { return .checking }
        guard let t = tab(p.id) else { return block(p.profileID).map(SidePageState.init(block:)) ?? .notOpened }
        if !t.isHibernated { return WorkChatsModel.shared.online ? .working : .offline }
        return .sleeping(since: min(t.lastActive.addingTimeInterval(WorkChatsModel.sleepAfter), clock()), checked: false)
    }

    /// «Разбудить» страницу профиля: те же куки и прокси профиля (`prepare` сверяет ворота).
    func wakeUp(_ id: UUID) {
        guard let t = tab(id), t.isHibernated else { return }
        prepare(id)
        if !isOnScreen(id), tab(id) === t, !t.isHibernated { Backstage.shared.host(t) }
    }
}

/// Строка в шапке колонки, когда страница спит: что сообщения не проверяются, с какого времени, и «Разбудить».
struct SidePageStateLine: View {
    let state: SidePageState
    var own = false
    let wake: () -> Void

    private var timeless: SidePageState {
        if case .sleeping(_, let checked) = state { return .sleeping(since: nil, checked: checked) }
        return state
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "moon.zzz.fill").foregroundStyle(.indigo).accessibilityHidden(true)
            // Узко: сначала уходит время (оно есть в подсказке и на значке), главное — «сообщения не проверяются» — остаётся.
            ViewThatFits(in: .horizontal) {
                Text(verbatim: SidePageStateWords.line(state, own: own)).lineLimit(1).fixedSize()
                Text(verbatim: SidePageStateWords.line(timeless, own: own)).lineLimit(1).fixedSize()
                Text(verbatim: SidePageStateWords.short(state)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(SidePageStateWords.wake, action: wake).buttonStyle(.hitLink).fixedSize().help(SidePageStateWords.wakeTip)
        }
        .font(.callout).padding(.horizontal, 12).frame(height: 26)
        .background(Color.indigo.opacity(0.12))
        .help(SidePageStateWords.line(state, own: own) + ". " + SidePageStateWords.staleCount)
    }
}

/// Тело колонки, пока страница спит: спокойная заглушка «Страница спит» с кнопкой «Разбудить» — без индикатора
/// загрузки, чтобы не спорить со строкой «Спит с … — сообщения не проверяются» над ней. Страницу, которая стоит перед
/// человеком, колонка будит сама (`shown`: при показе и когда к окну вернулись) — тогда на месте заглушки сразу
/// страница, и строки о сне нет. Заглушка остаётся, пока будить нельзя: Kaban заперт, окно свёрнуто или скрыто.
struct SidePageAsleep: View {
    let wake: () -> Void
    let shown: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Страница спит", systemImage: "moon.zzz")
        } actions: {
            Button(SidePageStateWords.wake, action: wake).buttonStyle(.borderedProminent).help(SidePageStateWords.wakeTip)
        }
        .onAppear(perform: shown)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in shown() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { _ in shown() }
    }
}

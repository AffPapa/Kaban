import AppKit

/// Куда замок убирает окна Kaban и откуда возвращает.
///
/// Убранное окно: снято с экрана (`orderOut` — его нет ни на рабочем столе, ни в Mission Control, ни в ⌘`,
/// ни в Dock), прозрачно (если какой-то код всё же вынесет его вперёд, человек его не увидит до следующей уборки),
/// исключено из меню «Окно», а его заголовок заменён на «Kaban» — и остаётся таким, что бы в него ни писали
/// (страница сменила название, пришло сообщение): настоящий заголовок запоминается и возвращается при отпирании.
/// Сами окна, вкладки и страницы живут: загрузки идут, уведомления приходят.
@MainActor
final class WindowVault {
    /// Что видно вместо заголовка окна, пока Kaban заперт: ни профиля, ни страницы.
    static let maskTitle = "Kaban"

    private struct Parked {
        weak var window: NSWindow?
        /// Настоящий заголовок (последний, который окну хотели поставить).
        var title: String
        var alpha: CGFloat
        var excludedFromMenu: Bool
        /// Показать при возврате.
        var show: Bool
        /// Место в стопке окон: 0 — самое верхнее. Нового окна в стопке не было — оно встанет поверх.
        var rank: Int
        var titleWatch: NSKeyValueObservation?
    }

    private var parked: [ObjectIdentifier: Parked] = [:]
    private weak var keyBefore: NSWindow?
    /// Окно-заставка замка: его уборка не касается.
    weak var lockWindow: NSWindow?
    /// Вопрос, который задал уже запертый Kaban (`KabanLock.ask`): имён в нём нет, и ответить на него надо сейчас.
    weak var questionWindow: NSWindow?

    var isEmpty: Bool { parked.isEmpty }

    func holds(_ w: NSWindow?) -> Bool { w.map { parked[ObjectIdentifier($0)]?.window === $0 } ?? false }

    /// Настоящий заголовок убранного окна (для проверок и возврата).
    func realTitle(_ w: NSWindow) -> String? { parked[ObjectIdentifier(w)]?.title }

    // MARK: Какие окна убирать

    enum Kind { case leave, hide, park }

    /// Что делать с окном при запирании.
    /// - `leave`: не трогать — заставка замка, служебные окна системы, скрытое окно прогрева, окна-спутники
    ///   видимого окна (листы, плашки, подсказки адресной строки уходят вместе со своим окном);
    /// - `park`: убрать и вернуть при отпирании — все обычные окна Kaban;
    /// - `hide`: убрать и не возвращать — безымянные окна без рамки (всплывающие подсказки и подобное).
    func kind(of w: NSWindow) -> Kind {
        if w === lockWindow || w === questionWindow { return .leave }
        // Спутник (лист, плашка, подсказки адресной строки) уходит с экрана вместе со своим окном. Но если его окно
        // уже убрано, а он на экране (лист, показанный убранному окну, AppKit выводит отдельным окном) — убираем его самого.
        if let owner = w.parent ?? w.sheetParent, owner.isVisible { return .leave }
        if w is WarmWindow { return .leave }   // прогрев идёт дальше; показанное человеком окно прогрева — `tuckAway`
        if LockPolicy.isSystemWindow(className: NSStringFromClass(type(of: w))) { return .leave }
        if w.styleMask.contains(.titled) || w is VideoPanel || w.windowController != nil { return .park }
        return .hide
    }

    // MARK: Убрать

    /// Убрать все окна Kaban, которые сейчас на экране или свёрнуты в Dock.
    func parkAll() {
        let order = Self.stackOrder()
        if keyBefore == nil, let key = NSApp.keyWindow, kind(of: key) == .park { keyBefore = key }
        for w in NSApp.windows where w.isVisible || w.isMiniaturized {
            sweepOne(w, rank: order[w.windowNumber])
        }
    }

    /// Уборка «на всякий случай», пока Kaban заперт: любое окно, которое что-то вынесло на экран, уходит обратно.
    /// Возвращает число убранных окон.
    @discardableResult
    func sweep() -> Int {
        var n = 0
        for w in NSApp.windows where w.isVisible || w.isMiniaturized {
            if sweepOne(w, rank: nil) { n += 1 }
        }
        return n
    }

    @discardableResult
    private func sweepOne(_ w: NSWindow, rank: Int?) -> Bool {
        if let warm = w as? WarmWindow { return tuckAway(warm) }
        switch kind(of: w) {
        case .leave: return false
        case .hide: w.orderOut(nil); return true
        case .park: park(w, show: true, rank: rank); return true
        }
    }

    /// Убрать одно окно. `show` — вернуть ли его на экран при отпирании (окно, которое хотели показать, пока Kaban
    /// заперт, появится после подтверждения).
    func park(_ w: NSWindow, show: Bool, rank: Int? = nil) {
        guard kind(of: w) == .park else { return }
        let id = ObjectIdentifier(w)
        if parked[id]?.window === w {
            if show { parked[id]?.show = true }
        } else {
            var record = Parked(window: w, title: w.title, alpha: w.alphaValue, excludedFromMenu: w.isExcludedFromWindowsMenu,
                                show: show, rank: rank ?? -1)
            record.titleWatch = w.observe(\.title, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.titleChanged(id) }
            }
            parked[id] = record
        }
        w.alphaValue = 0
        w.isExcludedFromWindowsMenu = true
        if w.title != Self.maskTitle { w.title = Self.maskTitle }
        (w.windowController as? BrowserWindowController)?.userActivity?.resignCurrent()   // страница не уходит на другие устройства
        if w.isVisible || w.isMiniaturized { w.orderOut(nil) }
    }

    /// Окну поставили новый заголовок, пока оно убрано: запомнить настоящий, наружу оставить «Kaban».
    private func titleChanged(_ id: ObjectIdentifier) {
        guard let w = parked[id]?.window, w.title != Self.maskTitle else { return }
        parked[id]?.title = w.title
        w.title = Self.maskTitle
    }

    /// Окно прогрева, которое человек вывел на экран («Показать окно»): снова за экран, без названия с именем профиля.
    /// Сам прогрев не останавливается. После отпирания окно можно показать той же кнопкой.
    private func tuckAway(_ warm: WarmWindow) -> Bool {
        guard warm.isRevealed else { return false }   // и так стоит за экраном
        warm.conceal()
        return true
    }

    // MARK: Вернуть

    /// Вернуть всё как было: заголовки, место в стопке, окно с клавиатурой.
    func restoreAll() {
        let items = parked.values.sorted { $0.rank > $1.rank }   // сначала нижние; новые (−1) — поверх всех
        let key = keyBefore
        parked = [:]
        keyBefore = nil
        for p in items {
            p.titleWatch?.invalidate()
            guard let w = p.window else { continue }
            if w.title == Self.maskTitle { w.title = p.title }
            w.alphaValue = p.alpha > 0 ? p.alpha : 1
            w.isExcludedFromWindowsMenu = p.excludedFromMenu
            guard p.show else { continue }
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.orderFront(nil)
        }
        if let key, key.isVisible { key.makeKeyAndOrderFront(nil) }
    }

    /// Номера окон программы сверху вниз (на всех рабочих столах) → место в стопке.
    private static func stackOrder() -> [Int: Int] {
        var out: [Int: Int] = [:]
        for (i, n) in (NSWindow.windowNumbers(options: [.allSpaces]) ?? []).enumerated() { out[n.intValue] = i }
        return out
    }
}

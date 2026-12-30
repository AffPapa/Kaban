import AppKit

/// Отмена вместо «Вы уверены?»: действие выполняется сразу, внизу — «Удалено: 3 · Вернуть», и то же возвращение
/// работает по ⌘Z (Правка → Отменить …) и после того, как плашка ушла.
///
/// После возврата плашка говорит, что вышло на самом деле (`UndoOutcome`): «Возвращено» — только когда вернулось всё;
/// иначе — сколько вернулось, сколько нет и почему.
///
/// Все возвраты пульта — в одном `UndoManager` (окна пульта), поэтому ⌘Z работает в любом его разделе.
/// Если возврат держит секреты (пароли, значения куки), они живут в памяти не дольше `secretLifetime`:
/// потом возврат забывается — и в плашке, и в ⌘Z.
@MainActor
enum UndoCenter {
    /// Сколько живёт возврат с секретами (пароль прокси, пароль сайта, куки входа).
    static var secretLifetime: TimeInterval = 120
    /// Больше стольких возвратов без секретов не держим — старые забываются.
    static let maxLive = 50
    /// Подмена в тестах: в каком `UndoManager` регистрировать возвраты.
    static var undoManagerOverride: UndoManager?

    private static var live: [UndoTicket] = []

    /// Общий `UndoManager` пульта; пульта нет — переднего окна.
    static var sharedUndoManager: UndoManager? {
        undoManagerOverride ?? ControlCenter.window?.undoManager ?? NSApp.keyWindow?.undoManager
    }

    /// Сделано, можно вернуть: плашка с «Вернуть» + пункт «Отменить <actionName>» по ⌘Z.
    /// - Parameters:
    ///   - message: текст плашки («Удалено прокси: 3»).
    ///   - actionName: что отменится — для меню «Правка» («удаление прокси»).
    ///   - holdsSecret: возврат держит пароли или куки — забыть через `secretLifetime`.
    ///   - restoredMessage: что показать после возврата.
    ///   - profiles: чьи данные вернёт возврат (пароли, куки профиля). Профиль удалили навсегда — возврат забывается
    ///     (`forget(profile:)`), иначе ⌘Z воскресил бы его пароли и куки без владельца.
    ///   - toast: показывать ли плашку. Без неё возврат остаётся только в ⌘Z — для мелкой правки одной строки,
    ///     которую и так видно (плашка на каждую такую правку мешала бы).
    ///   - lifetime: через сколько секунд возврат забывается (и в плашке, и в ⌘Z), даже если секретов в нём нет.
    ///     Для возврата, который сам что-то стирает навсегда: случайное ⌘Z через час его уже не найдёт.
    ///   - confirm: вопрос перед возвратом по ⌘Z (кнопка на плашке срабатывает без вопроса: её нажимают, глядя
    ///     на текст плашки). Ответ «нет» — ничего не меняется, возврат забывается.
    @discardableResult
    static func offer(_ message: String, actionName: String, in window: NSWindow? = nil, holdsSecret: Bool = false,
                      restoredMessage: String? = nil, profiles: Set<UUID> = [], toast: Bool = true,
                      lifetime: TimeInterval? = nil, confirm: (@MainActor () -> Bool)? = nil,
                      undo: @escaping @MainActor () -> Void) -> UndoTicket {
        offerReporting(message, actionName: actionName, in: window, holdsSecret: holdsSecret, restoredMessage: restoredMessage,
                       profiles: profiles, toast: toast, lifetime: lifetime, confirm: confirm) { undo(); return .restored }
    }

    /// То же, но возврат сам говорит, что у него вышло: вернулось всё, часть или ничего (`UndoOutcome`).
    /// Так «Возвращено» не пишется, когда профили или ключ кодов входа остались как были.
    @discardableResult
    static func offerReporting(_ message: String, actionName: String, in window: NSWindow? = nil, holdsSecret: Bool = false,
                               restoredMessage: String? = nil, profiles: Set<UUID> = [], toast: Bool = true,
                               lifetime: TimeInterval? = nil, confirm: (@MainActor () -> Bool)? = nil,
                               undo: @escaping @MainActor () -> UndoOutcome) -> UndoTicket {
        let um = sharedUndoManager
        let ticket = UndoTicket(restore: undo, undoManager: um, restoredMessage: restoredMessage ?? String(localized: "Возвращено"))
        ticket.profiles = profiles
        ticket.confirm = confirm
        ticket.window = window ?? Toast.controlCenterWindow
        if let um, um.isUndoing || um.isRedoing {
            // Возврат предложен изнутри другого возврата («не всё вернулось — вернуть остальное»), ⌘Z ещё идёт:
            // запись сейчас ушла бы в «Повторить», а не в «Отменить». Записываем, когда ⌘Z закончится.
            DispatchQueue.main.async { [weak ticket] in MainActor.assumeIsolated { ticket?.register(actionName: actionName) } }
        } else {
            ticket.register(actionName: actionName)
        }
        live.append(ticket)
        let expiry = [holdsSecret ? secretLifetime : nil, lifetime].compactMap { $0 }.min()
        if let expiry {
            // Срок — датой, а не «через столько-то секунд работы»: обычные часы отсчёта стоят, пока Mac спит, и возврат
            // с паролями пережил бы обещанные минуты на всё время сна. Таймер — по часам
            // на стене (сработает сразу после пробуждения), а сам возврат ещё раз сверяет дату при нажатии.
            ticket.deadline = now().addingTimeInterval(expiry)
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + expiry) { [weak ticket] in
                MainActor.assumeIsolated { ticket?.expire() }
            }
        }
        while live.count > maxLive { live.first?.expire() }
        guard toast else { return ticket }
        // Плашку с «Вернуть» следующая плашка (предупреждение, ошибка) не гасит, пока возврат ещё можно сделать.
        Toast.show(verbatim: message, in: ticket.window, action: Toast.Action(String(localized: "Вернуть")) { [weak ticket] in ticket?.fire(fromUndoManager: false) },
                   keepWhile: { [weak ticket] in ticket?.isAlive ?? false })
        ticket.toast = Toast.current
        return ticket
    }

    fileprivate static func forget(_ t: UndoTicket) { live.removeAll { $0 === t } }

    /// Который час (тесты подставляют своё время, чтобы «проспать» срок возврата).
    static var now: @MainActor () -> Date = { Date() }

    /// Возвраты, которые ещё можно сделать (тестам).
    static var liveCount: Int { live.count }

    /// Профиль удаляется навсегда: забыть возвраты его данных (плашка «Вернуть» и ⌘Z их больше не предлагают).
    static func forget(profile id: UUID) {
        for t in live where t.profiles.contains(id) { t.expire() }   // плашка уходит тоже: её «Вернуть» больше ничего не вернёт
    }

    /// Забыть все возвраты (тесты, выход).
    static func forgetAll() { live.forEach { $0.expire() } }
}

/// Что вышло из «Вернуть» — это и показывает плашка после возврата.
enum UndoOutcome: Equatable, Sendable {
    /// Вернулось всё: «Возвращено» (или свой текст возврата, `restoredMessage`).
    case restored
    /// Вернулось не всё: текст с числами и причиной («Возвращено: 3 из 5. Не возвращено: 2 — изменены после правки»).
    case partial(String)
    /// Не вернулось ничего: текст с причиной.
    case failed(String)
    /// Возврат сам показал свою плашку (например, снова предложил «Вернуть» после отказа Связки ключей).
    case handled
}

/// Один возврат. Срабатывает один раз: кнопкой в плашке или по ⌘Z.
@MainActor
final class UndoTicket {
    private var restore: (@MainActor () -> UndoOutcome)?
    private weak var undoManager: UndoManager?
    private let restoredMessage: String
    weak var window: NSWindow?
    /// Профили, чьи данные вернёт этот возврат.
    var profiles: Set<UUID> = []
    /// Плашка этого возврата (пока на экране).
    weak var toast: ToastView?
    /// Вопрос перед возвратом по ⌘Z; nil — без вопроса.
    var confirm: (@MainActor () -> Bool)?

    init(restore: @escaping @MainActor () -> UndoOutcome, undoManager: UndoManager?, restoredMessage: String) {
        self.restore = restore
        self.undoManager = undoManager
        self.restoredMessage = restoredMessage
    }

    /// До какого времени возврат ещё можно сделать; nil — без срока.
    var deadline: Date?
    /// Срок вышел (в том числе пока Mac спал, а таймер ещё не успел сработать).
    var isOverdue: Bool { deadline.map { UndoCenter.now() >= $0 } ?? false }

    var isAlive: Bool { restore != nil }

    /// Записать возврат в ⌘Z (пункт «Отменить <actionName>»).
    fileprivate func register(actionName: String) {
        guard isAlive, let um = undoManager else { return }
        // Без автогруппировки по событиям (тесты, фоновые задачи) — своя группа, иначе запись упадёт.
        let ownGroup = !um.groupsByEvent && um.groupingLevel == 0
        if ownGroup { um.beginUndoGrouping() }
        um.registerUndo(withTarget: self) { t in MainActor.assumeIsolated { t.fire(fromUndoManager: true) } }
        um.setActionName(actionName)
        if ownGroup { um.endUndoGrouping() }
    }

    func fire(fromUndoManager: Bool) {
        guard let r = restore else { return }
        // Срок вышел, а таймер ещё не сработал (Mac только что проснулся): возврата уже нет, секреты — из памяти.
        if isOverdue {
            let host = window ?? Toast.controlCenterWindow
            expire()
            Toast.show(verbatim: String(localized: "Вернуть уже нельзя: время вышло"), in: host, isError: true)
            return
        }
        // По ⌘Z возврат, который стирает данные, сначала спрашивает. «Нет» — возврат забыт, ничего не тронуто.
        // (Запись из ⌘Z в этот момент уже снята самим `UndoManager` — убирать её отсюда второй раз не нужно.)
        if fromUndoManager, let confirm, !confirm() {
            restore = nil
            self.confirm = nil
            UndoCenter.forget(self)
            toast?.dismiss(animated: true)   // плашка этого возврата, если ещё висит: её «Вернуть» уже ничего не вернёт
            return
        }
        restore = nil
        confirm = nil
        // Из плашки — убрать пункт из ⌘Z, чтобы второй раз не вернуть то же самое.
        if !fromUndoManager { undoManager?.removeAllActions(withTarget: self) }
        UndoCenter.forget(self)
        toast?.dismiss(animated: false)   // по ⌘Z плашка с «Вернуть» могла ещё висеть — её кнопка уже ничего не вернёт
        let host = window ?? Toast.controlCenterWindow
        switch r() {
        case .restored: Toast.show(verbatim: restoredMessage, in: host)
        case .partial(let text), .failed(let text): Toast.show(verbatim: text, in: host, isError: true)
        case .handled: break
        }
    }

    /// Время вышло: секреты из памяти — вон, ⌘Z этот возврат больше не предлагает.
    func expire() {
        restore = nil
        confirm = nil
        undoManager?.removeAllActions(withTarget: self)
        UndoCenter.forget(self)
        toast?.dismiss(animated: true)
    }
}

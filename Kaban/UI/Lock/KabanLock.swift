// Замок Kaban: запереть, отпереть, показ окон только через него (`present`).
import AppKit

extension Notification.Name {
    /// Kaban заперли, отперли, скрыли или вернули.
    static let kabanLockChanged = Notification.Name("kaban.lock.changed")
}

/// Замок Kaban и «Скрыть все окна» (пункт 27 таблицы рекомендаций).
///
/// Запертый Kaban не показывает ничего своего: все окна убраны с экрана (`WindowVault`), в строке меню — три пункта,
/// на экране — одна заставка «Kaban заперт». Вернуть окна можно только через подтверждение владельца Mac
/// (`LockAuthenticator`: Touch ID или пароль Mac). Фоновые дела (прогрев, проверки прокси, уведомления сайтов,
/// загрузка страниц) идут как шли: окна и вкладки живы, просто сняты с экрана.
///
/// Обходов нет, потому что закрыто в трёх местах сразу:
/// 1. входы — то, что открывает окна по воле человека (ссылка из другой программы, нажатие на уведомление, значок
///    в Dock, ⌘K, пульт, рабочие наборы, файл профиля), — у запертого Kaban откладываются до отпирания (`gate`);
/// 2. показ окна профиля идёт через `present`: у запертого Kaban окно создаётся, но на экран не выходит;
/// 3. уборка (`sweep`): любое окно, которое что-то всё же вынесло на экран, тут же уходит обратно —
///    по событиям окон и на каждом витке главного потока; таймер — только редкая страховка,
///    так что сам по себе запертый Kaban процессор не будит.
@MainActor
final class KabanLock {
    static let shared = KabanLock()

    enum State: Equatable {
        /// Обычная работа.
        case open
        /// «Скрыть все окна» при выключенном замке: окна убраны, возврат без подтверждения.
        case hidden
        /// Заперт: возврат только через подтверждение.
        case locked
    }

    /// Почему заперли.
    enum Reason: String, CaseIterable, Sendable {
        case launch, command, idle, screenLock, sleep, userSwitch, hideAll
    }

    private(set) var state: State = .open {
        didSet {
            guard state != oldValue else { return }
            triggers.isLocked = state == .locked   // запертому Kaban бездействие считать незачем
            NotificationCenter.default.post(name: .kabanLockChanged, object: nil)
        }
    }
    private(set) var lastReason: Reason?

    /// Кто подтверждает владельца. Под проверками настоящего запроса Touch ID нет.
    var authenticator: LockAuthenticator = KabanLock.defaultAuthenticator()

    /// Настоящий запрос — только в работе с человеком; под автотестами и в проверочном запуске — молчаливая заглушка.
    static func defaultAuthenticator() -> LockAuthenticator {
        isUnderChecks ? SilentLockAuthenticator() : SystemLockAuthenticator()
    }
    let vault = WindowVault()
    let screen = LockScreen()
    private(set) lazy var triggers = LockTriggers.system { [weak self] reason in self?.lock(reason) }

    /// Вопрос «Замок выключен. Включить?» по команде «Запереть Kaban». Под проверками вопроса нет (ответ «нет»).
    var confirmEnable: @MainActor () -> Bool = { KabanLock.isUnderChecks ? false : KabanLock.askToEnable() }

    private var deferred: [(key: String?, run: @MainActor () -> Void)] = []
    private(set) var isAsking = false
    /// Номер запроса подтверждения: ответ засчитывается только последнему.
    private var unlockAttempt = 0
    private var muted: [WeakTab] = []
    private var sweepTimer: Timer?
    private var sweepWatch: [NSObjectProtocol] = []
    private var sleepWatch: CFRunLoopObserver?
    private var busySweeps = 0
    private var fallbackTimer: Timer?
    private var activeWatch: [NSObjectProtocol] = []
    /// Сколько раз программу просили скрыться целиком (под проверками она не скрывается — только счёт).
    private(set) var appHideRequests = 0

    private struct WeakTab { weak var tab: BrowserTab? }

    /// Идут проверки (автотесты, тихий проверочный запуск). Только в отладочной сборке: в сборке для людей — всегда
    /// false, чтобы Kaban, запущенный с переменной окружения тестов, не вёл себя иначе (замок, который нельзя отпереть;
    /// сон и бездействие, которые не запирают).
    static var isUnderChecks: Bool {
        #if DEBUG
        return AppFocus.isTestRun || AppFocus.isQuiet || NSClassFromString("XCTestCase") != nil
        #else
        return false
        #endif
    }

    /// Меню, открытые сейчас на экране (контекстное меню, выпадающий список, меню значка): у каждого своё отслеживание,
    /// главное меню о них не знает. Запоминаем по уведомлениям AppKit, чтобы закрыть при запирании.
    private var openMenus: [ObjectIdentifier: NSMenu] = [:]
    private var menuWatch: [NSObjectProtocol] = []

    private init() { watchMenus() }

    private func watchMenus() {
        // Уведомления меню AppKit шлёт на главном потоке; `queue: .main` — чтобы это было видно и компилятору.
        let center = NotificationCenter.default
        menuWatch.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] note in
            nonisolated(unsafe) let menu = note.object as? NSMenu   // главный поток: очередь .main
            MainActor.assumeIsolated { if let menu { self?.openMenus[ObjectIdentifier(menu)] = menu } }
        })
        menuWatch.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] note in
            nonisolated(unsafe) let menu = note.object as? NSMenu   // главный поток: очередь .main
            MainActor.assumeIsolated { if let menu { self?.openMenus[ObjectIdentifier(menu)] = nil } }
        })
    }

    /// Сколько меню сейчас открыто (для проверок).
    var openMenuCount: Int { openMenus.count }

    var isOpen: Bool { state == .open }
    var isLocked: Bool { state == .locked }
    /// Сколько действий ждёт отпирания.
    var deferredCount: Int { deferred.count }

    // MARK: - Запуск

    /// Первой строкой запуска, до любых окон: замок включён — Kaban заперт ещё до восстановления окон.
    func startAtLaunch() {
        triggers.start()
        if activeWatch.isEmpty {
            activeWatch = NotificationCenter.watch([NSApplication.didBecomeActiveNotification, NSApplication.didUnhideNotification]) { [weak self] in self?.appCameBack() }
        }
        lock(.launch)
    }

    /// Запуск закончен: запертому Kaban сразу показать запрос (человек только что сам открыл программу).
    func launchFinished() {
        if state == .locked { requestUnlock() }
    }

    // MARK: - Запереть

    /// Запереть. false — замок выключен или Kaban уже заперт. `force` — запереть этот сеанс и при выключенном замке
    /// (человек подтвердил себя и просил запереть, а настройка не записалась).
    @discardableResult
    func lock(_ reason: Reason, force: Bool = false) -> Bool {
        // Порядок важен: сначала чтение настройки, потом вопрос «прочиталась ли таблица».
        guard force || LockSettings.isEnabled || LockSettings.settingsUnreadable() else { return false }
        // Уже заперт, а Mac заблокировали или усыпили снова: запрос подтверждения, начатый до этого, больше не считается.
        guard state != .locked else { dropUnlockAttempt(); return false }
        lastReason = reason
        closeTransient()
        state = .locked
        PieceTableShelf.forget()                      // таблицы «Куки» и «Пароли» из запаса: значения в памяти не остаются
        SiteNotifications.shared.hideShownIfLocked()  // уведомления сайтов с именем профиля и текстом — из Центра уведомлений
        vault.lockWindow = screen.prepare()
        vault.parkAll()
        screen.installMenu()
        screen.show(activate: false)
        startSweeping()
        return true
    }

    /// Команда «Запереть Kaban» (меню, ⌃⌘L). Замок выключен — предложить включить.
    func lockByCommand() {
        if LockSettings.isEnabled { lock(.command); return }
        guard confirmEnable() else { return }
        setEnabled(true) { [weak self] result in
            guard let self else { return }
            if result == .done { self.lock(.command) }
            // Настройка не записалась, но человек подтвердил себя и просил запереть: этот сеанс запирается всё равно.
            if result == .notSaved, self.lock(.command, force: true) { self.screen.setMessage(Self.notSavedNote) }
        }
    }

    static var notSavedNote: String { String(localized: "Kaban заперт, но включить замок на будущее не удалось: настройка не записалась. Проверьте свободное место на диске.") }

    /// Запрос подтверждения, который ещё ждёт ответа, отменяется: поздний ответ «подтверждено» Kaban не откроет.
    private func dropUnlockAttempt() {
        guard isAsking else { return }
        unlockAttempt += 1
        authenticator.cancel()
        isAsking = false
        screen.setBusy(false)
    }

    /// «Скрыть все окна» (меню, ⌃⌘H): окна исчезают сразу, звук вкладок выключается, программа уходит с экрана.
    /// При включённом замке Kaban заодно запирается — возврат только через подтверждение.
    func hideAll() {
        guard state == .open else { hideApp(); return }
        muteTabs()
        if !lock(.hideAll) {
            closeTransient()
            state = .hidden
            vault.parkAll()
        }
        hideApp()
    }

    private func hideApp() {
        appHideRequests += 1
        guard !Self.isUnderChecks else { return }
        NSApp.hide(nil)
    }

    /// Меню на экране и быстрый поиск закрываются: в них имена профилей и страниц. Не только главное меню: контекстное
    /// меню и выпадающие списки — отдельные меню со своим отслеживанием (их окна к тому же в списке «не трогать»),
    /// а запирание по бездействию приходит по таймеру и при открытом меню.
    private func closeTransient() {
        NSApp.mainMenu?.cancelTrackingWithoutAnimation()
        let menus = Array(openMenus.values)
        openMenus = [:]
        menus.forEach { $0.cancelTrackingWithoutAnimation() }
        QuickOpen.close()
    }

    // MARK: - Вернуться

    /// Человек хочет вернуться (кнопка «Отпереть», значок в Dock, ссылка извне, уведомление, запуск).
    /// Скрытый Kaban возвращается сразу; запертый — только после подтверждения.
    func requestUnlock() {
        switch state {
        case .open: return
        case .hidden: reveal()
        case .locked:
            screen.show(activate: true)
            guard !isAsking else { return }
            // У Mac нет пароля входа: подтверждать нечем, и сам Mac ничем не закрыт — замок никого не удержит.
            if authenticator.availability == .noPassword { reveal(); return }
            isAsking = true
            screen.setBusy(true)
            screen.setMessage(nil)
            unlockAttempt += 1
            let mine = unlockAttempt
            authenticator.confirm(reason: String(localized: "отпереть окна и профили")) { [weak self] result in
                // Ответ запроса, который уже отменён новой блокировкой Mac, ничего не открывает.
                guard let self, mine == self.unlockAttempt else { return }
                self.isAsking = false
                self.screen.setBusy(false)
                guard self.state == .locked else { return }
                switch result {
                case .confirmed: self.reveal()
                case .cancelled: self.screen.setMessage(nil)
                case .refused: self.screen.setMessage(String(localized: "Не удалось подтвердить. Попробуйте ещё раз."))
                }
            }
        }
    }

    /// Значок в Dock: true — Kaban скрыт или заперт, обычное «открыть окно» делать нельзя.
    func handleReopen() -> Bool {
        guard state != .open else { return false }
        requestUnlock()
        return true
    }

    /// Программа снова впереди. Скрытый (не запертый) Kaban возвращает окна; запертый — ждёт кнопки «Отпереть».
    private func appCameBack() {
        if state == .hidden { reveal() }
    }

    /// Вернуть окна, меню и звук; выполнить отложенное.
    private func reveal() {
        guard state != .open else { return }
        stopSweeping()
        authenticator.cancel()
        isAsking = false
        state = .open
        screen.restoreMenu()
        screen.hide()
        vault.restoreAll()
        unmuteTabs()
        let run = deferred
        deferred = []
        run.forEach { $0.run() }
    }

    // MARK: - Входы

    /// Вход, открывающий окна по воле человека. true — Kaban открыт, делать сейчас. false — скрыт или заперт:
    /// действие отложено до возврата (`later`), а при `ask` человеку показан запрос подтверждения.
    /// Одинаковый `key` — одно отложенное действие (последнее); без ключа — копятся (не больше 30).
    func gate(_ key: String?, ask: Bool = true, later: @escaping @MainActor () -> Void) -> Bool {
        guard state != .open else { return true }
        if let key { deferred.removeAll { $0.key == key } }
        deferred.append((key, later))
        if deferred.count > 30 { deferred.removeFirst(deferred.count - 30) }
        if ask { requestUnlock() }
        return false
    }

    /// Показать окно профиля. Kaban скрыт или заперт — окно не выходит на экран, а появится после возврата.
    func present(_ wc: NSWindowController, key: Bool = false) {
        guard state != .open else {
            wc.showWindow(nil)
            if key { wc.window?.makeKeyAndOrderFront(nil) }
            return
        }
        if let w = wc.window { vault.park(w, show: true) }
    }

    /// То же для одного окна: вперёд (и с клавиатурой, если `key`).
    func front(_ w: NSWindow?, key: Bool = false) {
        guard let w else { return }
        guard state != .open else {
            if key { w.makeKeyAndOrderFront(nil) } else { w.orderFront(nil) }
            return
        }
        vault.park(w, show: true)
    }

    /// Окно убрано замком (для пульта: «открыт ли он» — да, просто скрыт).
    func holds(_ w: NSWindow?) -> Bool { vault.holds(w) }

    /// Вопрос при выходе. Kaban уже заперт — вопрос остаётся на экране (без него «Завершить» молча не срабатывало бы);
    /// имён профилей и страниц в таком вопросе быть не должно. Заданный до запирания прячется, как все окна.
    func ask(_ alert: NSAlert) -> NSApplication.ModalResponse {
        vault.questionWindow = isLocked ? alert.window : nil
        defer { vault.questionWindow = nil }
        return alert.runModal()
    }

    // MARK: - Уборка, пока заперт

    /// Убрать с экрана всё, что на него вышло, пока Kaban заперт. Возвращает число убранных окон.
    @discardableResult
    func sweep() -> Int {
        guard state == .locked else { return 0 }
        return vault.sweep()
    }

    /// Уборка идёт от событий, а не от частого таймера:
    /// — события окон и программы (окно стало главным или получило клавиатуру, сменилась видимость, программа
    ///   обработала событие человека);
    /// — сверка на каждом витке главного потока (в его начале и перед сном): окна показывает только главный поток,
    ///   и к следующему витку всё, что вышло на экран, уже убрано. Сама сверка никого не будит: спит поток — спит и она;
    /// — страховочный таймер раз в `LockPolicy.sweepEvery` секунд с допуском.
    private func startSweeping() {
        guard sweepWatch.isEmpty else { return }
        let names = [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSApplication.didUpdateNotification]
        sweepWatch = NotificationCenter.watch(names) { [weak self] in _ = self?.sweep() }
        // Порядок 0 — раньше, чем система отдаёт нарисованное на экран (у неё порядок в миллионах).
        // «Перед сном» мало: виток, в котором отработал источник событий, не спит и такого сигнала не даёт.
        let turns: CFRunLoopActivity = [.beforeTimers, .beforeWaiting]
        let watch = CFRunLoopObserverCreateWithHandler(nil, turns.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.sweepOnTurn() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
        sleepWatch = watch
        sweepTimer = .common(LockPolicy.sweepEvery, slack: LockPolicy.sweepSlack) { [weak self] in _ = self?.sweep() }
    }

    private func stopSweeping() {
        sweepWatch.forEach { NotificationCenter.default.removeObserver($0) }
        sweepWatch = []
        if let sleepWatch { CFRunLoopObserverInvalidate(sleepWatch) }
        sleepWatch = nil
        busySweeps = 0
        sweepTimer?.invalidate()
        sweepTimer = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    /// Сверка на витке главного потока. Уборка сама будит поток (окно уходит с экрана — приходят события), поэтому
    /// окно, которое убрать не удаётся, заставило бы его крутиться без сна. Если `LockPolicy.sweepBurst` сверок подряд
    /// каждая что-то убирала, сверка на витке уступает место таймеру раз в полсекунды (как было до перевода на
    /// события) — пока убирать не станет нечего.
    private func sweepOnTurn() {
        guard fallbackTimer == nil else { return }
        guard sweep() > 0 else { busySweeps = 0; return }
        busySweeps += 1
        guard busySweeps >= LockPolicy.sweepBurst else { return }
        busySweeps = 0
        fallbackTimer = .common(LockPolicy.sweepFallbackEvery, slack: 0.1) { [weak self] in
            guard let self, self.sweep() == 0 else { return }
            self.fallbackTimer?.invalidate()
            self.fallbackTimer = nil
        }
    }

    /// Раз во сколько секунд идёт страховочная уборка по таймеру; nil — Kaban не заперт (для проверок).
    var sweepTimerPace: TimeInterval? { sweepTimer?.timeInterval }
    /// Сверка на витке уступила место частому таймеру: какое-то окно не удаётся убрать (для проверок).
    var isSweepingByTimer: Bool { fallbackTimer != nil }

    // MARK: - Звук

    /// Выключить звук всех вкладок, у которых он был включён; они же получат его обратно при возврате.
    private func muteTabs() {
        for tab in SiteSound.allTabs() where !tab.isMuted && !tab.isClosed {
            tab.setMuted(true)
            muted.append(WeakTab(tab: tab))
        }
    }

    private func unmuteTabs() {
        let list = muted
        muted = []
        for item in list {
            if let tab = item.tab, !tab.isClosed, tab.isMuted { tab.setMuted(false) }
        }
    }

    // MARK: - Включить и выключить

    /// `notSaved` — владелец подтверждён, но настройка не записалась (диск полон, база занята): замок остался как был.
    enum SwitchResult: Equatable { case done, noPassword, notConfirmed, notSaved }

    /// Включить или выключить замок — только с подтверждением владельца Mac: включить нельзя, если подтвердить
    /// себя на этом Mac нечем (иначе Kaban было бы не отпереть), выключить не может посторонний.
    func setEnabled(_ on: Bool, done: @escaping @MainActor (SwitchResult) -> Void) {
        guard on != LockSettings.isEnabled else { done(.done); return }
        if on, authenticator.availability == .noPassword { done(.noPassword); return }
        let reason = on ? String(localized: "включить замок Kaban") : String(localized: "выключить замок Kaban")
        authenticator.confirm(reason: reason) { [weak self] result in
            guard result == .confirmed else { done(.notConfirmed); return }
            LockSettings.isEnabled = on
            // Запись молча не проходит, когда база не принимает изменений: сверяем, что настройка действительно сменилась.
            guard LockSettings.isEnabled == on else { done(.notSaved); return }
            self?.triggers.refresh()
            done(.done)
        }
    }

    static func askToEnable() -> Bool {
        NSAlert.ask(String(localized: "Замок Kaban выключен. Включить?"),
                    String(localized: "Kaban будет запираться при запуске, по команде «Запереть Kaban», при блокировке экрана, сне Mac и после бездействия. Отпереть — Touch ID или пароль этого Mac. Выключить замок и выбрать срок можно в настройках, «Защита»."),
                    yes: String(localized: "Включить и запереть"))
    }

    // MARK: - Для проверок

    #if DEBUG
    /// Вернуть всё в исходное состояние без подтверждения. Только в отладочной сборке: в сборке для людей
    /// способа отпереть Kaban в обход подтверждения нет.
    func resetForTests() {
        deferred = []
        reveal()
        muted = []
        lastReason = nil
        appHideRequests = 0
    }
    #endif
}

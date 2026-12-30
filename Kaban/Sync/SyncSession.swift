// Синхронизатор: главное окно и повторяющие, передача действий, пауза и «Стоп».
import AppKit
import WebKit

enum SyncRole { case none, leader, follower }

/// Действие главного окна, которое повторяют остальные.
enum SyncAction: Equatable, Sendable {
    case navigate(URL)
    case scroll(x: Double, y: Double)                 // доля от прокручиваемой области 0…1
    /// Элемент — по приметам (`PageFinder`), как у сценариев; у окон-близнецов в приметах есть ещё и путь.
    case input(target: ScenarioTarget, value: String)
    case check(target: ScenarioTarget, checked: Bool)
    /// `ex`, `ey` — точка внутри элемента (доля его размера). Без примет (чистое место страницы) — `rx`, `ry`, доля окна страницы.
    case click(target: ScenarioTarget?, ex: Double, ey: Double, rx: Double, ry: Double)
    case key(target: ScenarioTarget?, key: String)    // Enter/Escape/Tab; без примет — тому, где курсор
    /// Напечатать свой текст в поле (родным вводом); у каждого окна он свой.
    case type(target: ScenarioTarget, text: String)
    /// Вкладки: номер — вкладки главного окна, у повторяющих ей соответствует своя (`SyncTabLinks`).
    /// `popup` — вкладку могла открыть сама страница после нажатия: у повторяющего окна она откроется тоже сама.
    case openTab(UUID, URL?, select: Bool, popup: Bool)
    case selectTab(UUID, URL?)
    case closeTab(UUID)
    case closeExtraTabs

    /// Действие внутри страницы (щелчок, ввод, клавиша, прокрутка) — в отличие от перехода по адресу.
    var touchesPage: Bool {
        switch self {
        case .scroll, .input, .check, .click, .key, .type: true
        case .navigate, .openTab, .selectTab, .closeTab, .closeExtraTabs: false
        }
    }

    /// После действия страница может грузиться — следующее действие в этом окне ждёт её.
    var mayLoadPage: Bool {
        switch self {
        case .navigate, .openTab, .selectTab: true
        default: false
        }
    }
}

/// Синхронизатор: главное окно и повторяющие. Захват — скриптом страницы в отдельном мире,
/// повтор навигации/прокрутки/ввода — напрямую, кликов — родными событиями мыши или через страницу.
@MainActor
final class SyncSession: ObservableObject {
    static let shared = SyncSession()

    /// Как повторять нажатия: «само» — как мышью, если окно видно на экране, иначе внутри страницы.
    enum ClickMode: String, CaseIterable { case auto, native, page
        var title: String {
            switch self {
            case .auto: String(localized: "Само (рекомендуется)")
            case .native: String(localized: "Как мышью")
            case .page: String(localized: "Внутри страницы")
            }
        }
    }

    @Published private(set) var leader: BrowserWindowController?
    @Published private(set) var followers: [BrowserWindowController] = []
    @Published private(set) var isRunning = false
    /// «Сразу» — все окна вместе, «По очереди» — окно за окном со случайной паузой.
    /// Смена способа на ходу бросает то, что ждало в прежней очереди (как «Прервать»): у «Сразу» и «По очереди» очереди
    /// разные, и старый текст, дождавшись своей задержки, лёг бы поверх нового.
    @Published var order: SyncOrder = SyncOrder.saved {
        didSet {
            guard order != oldValue else { return }
            SyncOrder.saved = order
            if isRunning, hasPending { cancelPending() }
        }
    }
    /// Есть действия, которые ждут своей очереди или задержки.
    var hasPending: Bool { !rounds.isEmpty || queues.values.contains { !$0.isEmpty } }
    /// Пауза между окнами в режиме «По очереди» (секунды).
    static let turnPause = 0.3...1.5
    var turnPause = SyncSession.turnPause
    /// Ход работы по окнам: «Окно 3 из 10»; nil — ничего не идёт.
    @Published var progress: SyncProgress?
    /// Чем кончилась вставка своего текста в каждом окне.
    @Published var typed: [ObjectIdentifier: SyncTypeOutcome] = [:]
    /// Меняется при «Прервать», «Стоп» и смене главного окна: начатое раньше дальше не идёт.
    private(set) var epoch = 0
    /// Какая вкладка повторяющего окна соответствует вкладке главного.
    let links = SyncTabLinks()
    /// Пока Kaban печатает в главном окне свой текст, захват действий выключен.
    var holdsCapture = false
    /// Окна, в которых вставка своего текста ещё не закончилась.
    var typingWaits: Set<ObjectIdentifier> = []
    @Published private(set) var pausedReason: String?
    /// Пауза перед повтором по умолчанию (секунды): человек её не настраивает — подобрана сама.
    static let defaultMinDelay = 0.15
    static let defaultMaxDelay = 0.9
    /// Наибольшая пауза перед повтором. Поле ввода границ не знает: без неё число вроде 20000000000 роняло программу
    /// при переводе в наносекунды, а минутная пауза и так больше любой разумной.
    static let delayLimit = 60.0
    static func delay(_ v: Double) -> Double { v.isNaN ? 0 : min(max(0, v), delayLimit) }
    @Published var minDelay = SyncSession.defaultMinDelay { didSet { let v = Self.delay(minDelay); if v != minDelay { minDelay = v } } }   // секунды
    @Published var maxDelay = SyncSession.defaultMaxDelay { didSet { let v = Self.delay(maxDelay); if v != maxDelay { maxDelay = v } } }
    /// Пауза перед повтором — всегда конечная и не длиннее `delayLimit`, что бы ни ввели.
    var delayRange: ClosedRange<Double> { let lo = Self.delay(minDelay); return lo...max(lo, Self.delay(maxDelay)) }
    /// Повторять только сделанное человеком (нажатия и ввод, которые страница произвела сама, не повторяются).
    /// Проверки нажимают скриптом и работают без этого.
    var trustedOnly = NSClassFromString("XCTestCase") == nil
    @Published var clickMode: ClickMode = .auto
    @Published private(set) var replayed = 0
    /// Действия, которые в повторяющем окне не попали: элемент не нашёлся или страница была занята вопросом.
    @Published private(set) var missed = 0
    /// Нажатия по месту в окне: у нажатого в главном окне места примет не было.
    @Published private(set) var blind = 0
    /// Окна, которые разошлись с главным: в них что-то не попало после последнего перехода по адресу.
    @Published private(set) var strayed: Set<ObjectIdentifier> = []
    /// Почему не попало в последний раз, словами: «Профиль 3 — подпись другая: «Отписаться» вместо «Подписаться»».
    /// При «Скрывать имя профиля» — без подписей («Профиль #3 — подпись другая»): панель висит поверх всех окон и попадает
    /// на созвон и снимок экрана, а в подписи бывают имя собеседника и сумма. У запертого Kaban причины нет вовсе.
    @Published private(set) var missNote: String?
    /// Из чего собрана причина: строка пересобирается, когда меняется «Скрывать имя профиля» или Kaban запирают.
    private var lastMiss: (ref: ProfileRef, reply: Any?, target: ScenarioTarget?)?
    private var noteWatch: [NSObjectProtocol] = []
    /// Человек работает во встроенной странице главного окна: её действия не видны и не повторяются.
    @Published private(set) var inFrame = false
    /// Сколько действий пропущено, потому что у страницы ведомого был открыт вопрос.
    private(set) var skippedWhileAsking = 0
    /// Для тестов: вызывается после каждого повтора.
    var onReplay: ((SyncAction, BrowserWindowController) -> Void)?

    var isPaused: Bool { pausedReason != nil }

    /// Окно занято сценарием: в нём идёт запись или повтор. Его действия разошлись бы по остальным профилям.
    static func scenarioBusy(_ wcs: [BrowserWindowController]) -> Bool {
        let rec = ScenarioRecorder.shared, run = ScenarioRunner.shared
        let playing = Set(run.isRunning ? run.runs.filter { $0.state == .running || $0.state == .human }.map(\.profileID) : [])
        return wcs.contains { wc in (rec.isRecording && rec.window === wc) || wc.ref.profileID.map(playing.contains) == true }
    }

    func start(leader l: BrowserWindowController, followers f: [BrowserWindowController]) {
        // Пока в одном из окон записывается или идёт сценарий, синхронизация не начинается — откуда бы её ни запускали.
        if Self.scenarioBusy([l] + f) {
            Toast.show("Сначала остановите сценарий: он записывается или идёт в одном из этих окон", in: l.window ?? ControlCenter.window, isError: true)
            return
        }
        stop()
        leader = l
        followers = f.filter { $0 !== l }
        isRunning = true
        pausedReason = nil
        (replayed, missed, blind, strayed, inFrame, missNote, lastMiss) = (0, 0, 0, [], false, nil, nil)
        if noteWatch.isEmpty { noteWatch = NotificationCenter.watch([.kabanLockChanged, .kabanProfilesChanged]) { [weak self] in self?.lockOrNamesChanged() } }
        links.begin(leader: l, followers: followers)
        l.syncRole = .leader
        followers.forEach { $0.syncRole = .follower }
        setCapture(true)
        updateFrames()
        // Настройка ушла назад, впереди — ведущее окно и маленькая панель со статусом.
        if ControlCenter.isVisible { ControlCenter.window?.orderBack(nil) }
        l.window?.orderFront(nil)
        SyncHUD.show()
    }

    /// Сменить главное окно на ходу (меню «Главное: … ▾» на плавающей панели): прежнее главное становится повторяющим.
    func changeLeader(to wc: BrowserWindowController) {
        guard isRunning, let old = leader, old !== wc, followers.contains(where: { $0 === wc }) else { return }
        setCapture(false)
        cancelPending()
        links.changeLeader(from: old, to: wc)
        followers = [old] + followers.filter { $0 !== wc }
        strayed.remove(ObjectIdentifier(wc))
        leader = wc
        old.syncRole = .follower
        wc.syncRole = .leader
        setCapture(true)
        updateFrames()
        SyncSetup.shared.makeLeader(wc)
        wc.window?.makeKeyAndOrderFront(nil)
    }

    func stop() {
        setCapture(false)
        cancelPending()
        links.reset()
        typed = [:]
        leader?.syncRole = .none
        followers.forEach { $0.syncRole = .none }
        leader = nil
        followers = []
        isRunning = false
        pausedReason = nil
        updateFrames()
        SyncHUD.hide()
    }

    /// Kaban заперли: всё начатое и ждущее бросается сразу. Иначе нажатие, которое ждало ответа страницы или своей
    /// задержки, прошло бы после отпирания — человек вернулся, а окна нажимают старое.
    private func lockOrNamesChanged() {
        if isRunning, !KabanLock.shared.isOpen { cancelPending() }
        renote()
    }

    /// «Прервать»: всё, что ждёт повтора или печатается, дальше не идёт; синхронизация остаётся включённой.
    func cancelPending() {
        epoch += 1
        queues = [:]
        rounds = []
        holdsCapture = false
        progress = nil
        typingWaits = []
    }

    func pause(_ reason: String) {
        guard isRunning, pausedReason == nil else { return }
        pausedReason = reason
        cancelPending()   // недоделанное на паузе не копится и не допечатывается
        Toast.show("Синхронизация на паузе: \(reason)", in: leader?.window)
        updateFrames()
    }

    func resume() {
        pausedReason = nil
        updateFrames()
        leaderResumed()
    }

    func windowClosed(_ wc: BrowserWindowController) {
        if wc === leader { stop(); return }
        followers.removeAll { $0 === wc }
        queues[ObjectIdentifier(wc)] = nil
        strayed.remove(ObjectIdentifier(wc))
        links.forget(wc)
        typingFinished(wc, .stopped)
        if followers.isEmpty, isRunning { stop() } else { updateFrames() }
    }

    func windowLayoutChanged() { updateFrames() }

    // MARK: Захват

    /// Включает/выключает отправку событий скриптом ведущей вкладки.
    func setCapture(_ on: Bool) {
        guard let tab = leader?.selectedTab, !(on && holdsCapture) else { return }
        tab.webViewIfLoaded?.evaluateJavaScript("window.__kabanSync && window.__kabanSync(\(on),\(!trustedOnly));0", in: nil, in: .defaultClient) { _ in }
    }

    /// Вкладка сменилась или перезагрузилась — снова включить захват.
    func leaderTabChanged() { if isRunning { setCapture(true); leaderTabsChanged() } }

    /// Сообщение от скрипта страницы (только для ведущего окна).
    func handle(_ m: [String: Any], from tab: BrowserTab) {
        guard isRunning, let l = leader, l.selectedTab === tab else { return }
        let t = ScenarioTarget(m["t"], twin: true)
        func num(_ k: String) -> Double { m[k] as? Double ?? 0 }
        if ["click", "key"].contains(m["ev"] as? String) { links.lastPress = Date() }
        inFrame = m["ev"] as? String == "frame" || (inFrame && m["ev"] as? String == "scroll")   // вернулся в главную страницу — строка уходит
        switch m["ev"] as? String {
        case "ready":
            setCapture(true)
        case "sensitive":
            pause((m["kind"] as? String) == "pay" ? String(localized: "поле оплаты") : String(localized: "поле пароля"))
        case "scroll":
            broadcast(.scroll(x: num("x"), y: num("y")))
        case "input":
            if let t { broadcast(.input(target: t, value: m["value"] as? String ?? "")) }
        case "check":
            if let t { broadcast(.check(target: t, checked: m["checked"] as? Bool ?? false)) }
        case "click":
            broadcast(.click(target: t, ex: num("ex"), ey: num("ey"), rx: num("rx"), ry: num("ry")))
        case "key":
            broadcast(.key(target: t, key: m["key"] as? String ?? ""))
        default: break
        }
    }

    /// Ведущая вкладка перешла на новый адрес.
    func leaderCommitted(_ tab: BrowserTab) {
        guard isRunning, leader?.selectedTab === tab, let u = tab.webViewIfLoaded?.url else { return }
        setCapture(true)
        // Одноразовая ссылка входа (token=, OAuth, magic, otp…) или страница оплаты — в другие профили не повторяем.
        switch SensitiveURL.reason(u) {
        case .login?: pause(String(localized: "одноразовая ссылка входа")); return
        case .payment?: pause(String(localized: "страница оплаты")); return
        case nil: break
        }
        broadcast(.navigate(u))
    }

    // MARK: Повтор

    /// Очередь на каждого ведомого: действия идут строго по порядку, у каждого ведомого своя случайная задержка
    /// перед началом серии; быстрый набор в одно поле сливается в последнее значение.
    private var queues: [ObjectIdentifier: [(action: SyncAction, tab: UUID?)]] = [:]
    private var workers: Set<ObjectIdentifier> = []
    /// «По очереди»: одно действие проходит все окна, потом начинается следующее.
    private var rounds: [SyncRound] = []
    private var turnBusy = false

    /// Действие запоминает вкладку главного окна, в которой сделано: пока оно ждёт своей очереди, в повторяющем окне
    /// могли открыть другую вкладку — туда оно не пойдёт.
    func broadcast(_ a: SyncAction) { broadcast(SyncRound(same: a, tab: a.boundToTab ? leader?.selectedTab?.id : nil)) }

    func broadcast(_ round: SyncRound) {
        guard isRunning, !isPaused else { return }
        guard order == .together else { enqueueTurn(round); return }
        for f in followers {
            let id = ObjectIdentifier(f)
            guard let a = round.action(for: id) else { continue }
            var q = queues[id] ?? []
            if let last = q.last, last.tab == round.tab, last.action.isReplaced(by: a) { q.removeLast() }
            q.append((a, round.tab))
            queues[id] = q
            guard !workers.contains(id) else { continue }
            workers.insert(id)
            Task { @MainActor [weak self, weak f] in
                defer { self?.workers.remove(id) }
                guard let self else { return }
                // «Стоп», «Прервать», пауза и запирание обрывают и саму задержку. Если после них уже ждёт новое действие,
                // задержка начинается заново — для него.
                var mine = self.epoch
                while !(await self.nap(self.delayRange, epoch: mine)) {
                    guard self.isRunning, self.queues[id]?.isEmpty == false else { return }
                    mine = self.epoch
                }
                while let f, self.isRunning, !self.isPaused, var q = self.queues[id], !q.isEmpty {
                    let (next, from) = q.removeFirst()
                    self.queues[id] = q
                    await self.replay(next, in: f, from: from)
                    if next.mayLoadPage { await self.waitLoaded(f) }
                    if case .click = next { try? await Task.sleep(nanoseconds: 120_000_000) }
                }
                if !self.isRunning || self.isPaused { self.queues[id] = [] }
            }
        }
    }

    private func enqueueTurn(_ round: SyncRound) {
        if let last = rounds.last?.same, let a = round.same, rounds.last?.tab == round.tab, last.isReplaced(by: a) { rounds.removeLast() }
        rounds.append(round)
        guard !turnBusy else { return }
        turnBusy = true
        Task { @MainActor [weak self] in
            defer { self?.turnBusy = false }
            while let self, self.isRunning, !self.isPaused, !self.rounds.isEmpty {
                await self.runTurn(self.rounds.removeFirst())
            }
            // На паузе недоделанное не копится — как и в режиме «Сразу».
            if let self, !self.isRunning || self.isPaused { self.rounds = []; self.progress = nil }
        }
    }

    private func runTurn(_ round: SyncRound) async {
        let mine = epoch
        let queue = followers.filter { round.action(for: ObjectIdentifier($0)) != nil }
        // Вставку текста считает она сама: в ней участвует и главное окно.
        if typingWaits.isEmpty { progress = SyncProgress(done: 0, total: queue.count) }
        for f in queue {
            // Окно закрыли ещё до его очереди: паузу на него не тратим (49 закрытых окон — это до минуты пустого ожидания).
            if !followers.contains(where: { $0 === f }) {
                if round.isTyping { typingFinished(f, .stopped) }
                continue
            }
            guard await nap(turnPause, epoch: mine), !isPaused else { return }
            // Окно могли закрыть, пока шла пауза.
            guard followers.contains(where: { $0 === f }), let a = round.action(for: ObjectIdentifier(f)) else {
                if round.isTyping { typingFinished(f, .stopped) }
                continue
            }
            if a.touchesPage, f.selectedTab?.webViewIfLoaded?.isLoading == true { await waitLoaded(f) }
            guard epoch == mine else { return }
            await replay(a, in: f, from: round.tab)
            guard epoch == mine else { return }
            if !round.isTyping, typingWaits.isEmpty { progress?.done += 1 }
        }
        if typingWaits.isEmpty { progress = nil }
    }

    /// Проверка после любого ожидания (ответ страницы, пауза): работа та же — не было «Стоп», «Прервать», паузы и смены
    /// главного окна — и Kaban не заперт. Иначе начатое бросается без запасного действия.
    func alive(_ mine: Int) -> Bool { epoch == mine && isRunning && !isPaused && KabanLock.shared.isOpen }

    /// То же и вкладка та же: окно всё ещё в синхронизации и показывает именно её.
    func holds(_ mine: Int, _ tab: BrowserTab) -> Bool {
        alive(mine) && !tab.isClosed && allWindows.contains { $0.selectedTab === tab }
    }

    /// Случайная пауза, которую обрывают «Прервать» и «Стоп». false — работу прервали.
    func nap(_ range: ClosedRange<Double>, epoch mine: Int) async -> Bool {
        await PageCall.nap(range) { self.epoch == mine }
    }

    private func waitLoaded(_ wc: BrowserWindowController) async {
        let mine = epoch
        for _ in 0..<150 where epoch == mine {   // «Стоп» и «Прервать» — не ждать страницу дальше
            try? await Task.sleep(nanoseconds: 100_000_000)
            if let t = wc.selectedTab, t.webViewIfLoaded?.isLoading != true { return }
        }
    }

    /// `from` — вкладка главного окна, в которой сделано действие. Тогда оно идёт только в её пару: нажатие, ввод и
    /// клавиша — если пара сейчас открыта в окне, иначе пропуск с пометкой; переход по адресу — в саму пару.
    func replay(_ a: SyncAction, in wc: BrowserWindowController, from: UUID? = nil) async {
        guard let shown = wc.selectedTab else { return }
        // Запертый Kaban ничего в профилях не делает.
        guard KabanLock.shared.isOpen else {
            if case .type = a { typingFinished(wc, .stopped) }
            return
        }
        let twin = from.flatMap { links.twin(of: $0, in: wc) }
        if from != nil, a.touchesPage, twin !== shown {
            if case .type = a { typingFinished(wc, .noField) } else { miss(wc, ["why": "tab"]) }
            return
        }
        let tab = twin ?? shown
        // У страницы открыт вопрос (вход, доступ, alert): в неё не щёлкаем и не печатаем — нажатие могло бы
        // попасть по кнопке вопроса или по странице под ним. Действие пропускается, а не копится.
        if a.touchesPage, tab.pendingQuestion != nil {
            skippedWhileAsking += 1
            if case .type = a { typingFinished(wc, .asking) } else { miss(wc) }
            return
        }
        let wv = tab.webView, mine = epoch
        var hit = true, reply: Any?, target: ScenarioTarget?
        switch a {
        case .type(let t, let text):
            let outcome = await type(text, into: t, tab: tab, epoch: mine)
            guard epoch == mine else { return }
            typingFinished(wc, outcome)
            // В счёт «повторено» идёт только текст, который поле приняло; прервали — ни туда, ни сюда.
            if outcome == .stopped { onReplay?(a, wc); return }
            hit = outcome == .done
        case .openTab(let id, let url, let select, let popup):
            await links.open(id, url: url, select: select, popup: popup, in: wc) { self.alive(mine) }
        case .selectTab(let id, let url):
            await links.open(id, url: url, select: true, popup: false, in: wc) { true }
        case .closeTab(let id): links.close(id, in: wc)
        case .closeExtraTabs: Self.closeExtraTabs(in: wc)
        case .navigate(let u):
            // Пару этой вкладки в окне закрыли: адрес открывается в новой, а не в той, что человек открыл себе сам.
            if let from, twin == nil { await links.open(from, url: u, select: true, popup: false, in: wc) { true } }
            else if wv.url?.absoluteString != u.absoluteString { tab.load(u) }
            if strayed.remove(ObjectIdentifier(wc)) != nil { updateFrames() }   // новая страница — окно снова вместе с главным
        case .scroll(let x, let y):
            await apply(["op": "scroll", "x": x, "y": y], tab)
        case .input(let t, let value):
            (reply, target) = (await apply(["op": "input", "t": t.js, "value": value], tab), t)
            hit = reply as? Bool == true
        case .check(let t, let on):
            (reply, target) = (await apply(["op": "check", "t": t.js, "checked": on], tab), t)
            hit = reply as? Bool == true
        case .key(let t, let key):
            links.willClick(in: wc)
            (reply, target) = (await apply(["op": "key", "t": t?.js ?? NSNull(), "key": key], tab), t)
            hit = reply as? Bool == true
        case .click(let t, let ex, let ey, let rx, let ry):
            links.willClick(in: wc)
            (reply, target) = (await click(t, at: (ex, ey), or: (rx, ry), in: wc, tab), t)
            hit = reply as? Bool == true
            if hit, t == nil { blind += 1 }
        }
        // Остановили или прервали, пока страница отвечала: итог в счёт новой работы не идёт.
        guard epoch == mine else { return }
        if hit { replayed += 1 } else { miss(wc, reply, target) }
        onReplay?(a, wc)
    }

    private func miss(_ wc: BrowserWindowController, _ reply: Any? = nil, _ target: ScenarioTarget? = nil) {
        missed += 1
        if Self.reason(reply, target) != nil { lastMiss = (wc.ref, reply, target); renote() }
        if strayed.insert(ObjectIdentifier(wc)).inserted { updateFrames() }
    }

    /// Собрать строку причины заново — по нынешним настройкам и замку.
    private func renote() {
        if !KabanLock.shared.isOpen { lastMiss = nil }
        let note = lastMiss.flatMap { m in
            Self.reason(m.reply, m.target, bare: ProfileNameMask.isOn).map { String(localized: "\(ProfileNameMask.name(m.ref)) — \($0)") }
        }
        if note != missNote { missNote = note }
    }

    /// Почему элемент не взят, словами для человека. Подписи приходят со страницы уже без почты и длинных чисел.
    /// `bare` — без самих подписей: в них бывают имя, логин и сумма из другого профиля.
    static func reason(_ reply: Any?, _ t: ScenarioTarget?, bare: Bool = false) -> String? {
        guard let m = reply as? [String: Any], let why = m["why"] as? String else { return nil }
        if bare {
            switch why {
            case "label": return String(localized: "подпись другая")
            case "num": return String(localized: "число в подписи другое")
            case "state": return String(localized: "состояние другое: там уже нажато или раскрыто")
            case "covered": return String(localized: "элемент закрыт окном сайта")
            case "tab": return String(localized: "там открыта другая вкладка")
            default: return nil
            }
        }
        // «Наша» подпись — видимый текст, если он отличается от названия: причина говорит о том, что человек видит.
        let seen = String((m["seen"] as? String ?? "").prefix(80)), ours = [t?.text, t?.label].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        switch why {
        case "label": return seen.isEmpty ? String(localized: "подпись другая, чем «\(ours)»") : String(localized: "подпись другая: «\(seen)» вместо «\(ours)»")
        case "num": return seen.isEmpty || seen == ours ? String(localized: "число в подписи другое: «\(ours)»") : String(localized: "число в подписи другое: «\(seen)» вместо «\(ours)»")
        case "state": return String(localized: "состояние другое: «\(ours)» там уже нажато или раскрыто")
        case "covered": return String(localized: "«\(ours)» закрыто окном сайта")
        case "tab": return String(localized: "там открыта другая вкладка")
        default: return nil
        }
    }

    /// «Повторено: 12 · не попало: 3» — одна строка для плавающей панели и раздела пульта.
    var tally: String {
        let line = String(localized: "Повторено: \(replayed) · не попало: \(missed)")
        return blind > 0 ? line + " · " + String(localized: "по месту, без примет: \(blind)") : line
    }

    /// В каких окнах не попало: «Разошлись с главным: Профиль 3, Профиль 7 и ещё 2».
    var strayedNote: String? {
        let names = followers.filter { strayed.contains(ObjectIdentifier($0)) }.map { ProfileNameMask.name($0.ref) }
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? String(localized: "Разошлись с главным: \(shown) и ещё \(names.count - 3)") : String(localized: "Разошлись с главным: \(shown)")
    }

    /// Нажатие в повторяющем окне — по элементу, найденному по приметам; «как мышью» — в ту же точку этого элемента.
    /// Без примет (чистое место страницы) — по месту в окне. Ответ `true` — нажато; иначе нажатия не было
    /// (в ответе может быть причина, см. `reason`).
    private func click(_ t: ScenarioTarget?, at e: (Double, Double), or r: (Double, Double), in wc: BrowserWindowController, _ tab: BrowserTab) async -> Any? {
        let native = useNativeClick(wc), mine = epoch
        guard let t else {
            if native, nativeClick(tab.webView, rx: r.0, ry: r.1) { return true }
            return await apply(["op": "click", "rx": r.0, "ry": r.1], tab)
        }
        var a: [String: Any] = ["op": "spot", "t": t.js, "ex": e.0, "ey": e.1]
        if native {
            let spot = await apply(a, tab)
            // Пока страница отвечала, нажали «Стоп», «Прервать» или паузу, заперли Kaban или сменили вкладку:
            // нажатия нет — ни мышью, ни запасного внутри страницы.
            guard holds(mine, tab) else { return nil }
            if let p = spot as? [String: Double], let x = p["x"], let y = p["y"], nativeClick(tab.webView, rx: x, ry: y) { return true }
        }
        a["op"] = "click"
        return await apply(a, tab)
    }

    /// Команда скрипту повторяющей страницы. Зависшая страница не держит остальные окна дольше предела `PageCall`.
    @discardableResult
    func apply(_ a: [String: Any], _ tab: BrowserTab) async -> Any? {
        let answer = await PageCall.ask(tab.webView, "return window.__kabanSyncApply?__kabanSyncApply(a):null", ["a": a],
                                        asking: { [weak tab] in tab?.pendingQuestion != nil }).value
        await answerDelay?(a["op"] as? String ?? "")
        return answer
    }

    /// Для тестов: придержать ответ страницы (будто она отвечает долго).
    var answerDelay: (@MainActor (String) async -> Void)?
    /// Для тестов: нажатие «как мышью» без настоящих событий мыши — окна тестов на экран не выходят.
    var nativeClickProbe: ((Double, Double) -> Bool)?

    /// «Само»: как мышью, только если окно на экране и его не закрывают другие окна.
    private func useNativeClick(_ wc: BrowserWindowController) -> Bool {
        if nativeClickProbe != nil { return true }
        guard let w = wc.window, w.isVisible else { return false }
        switch clickMode {
        case .native: return true
        case .page: return false
        case .auto: return w.occlusionState.contains(.visible) && !w.isMiniaturized
        }
    }

    /// Клик родными событиями мыши в представление страницы (как у пользователя: события «доверенные»).
    private func nativeClick(_ wv: WKWebView, rx: Double, ry: Double) -> Bool {
        if let nativeClickProbe { return nativeClickProbe(rx, ry) }
        guard let win = wv.window else { return false }
        let local = NSPoint(x: wv.bounds.width * rx, y: wv.isFlipped ? wv.bounds.height * ry : wv.bounds.height * (1 - ry))
        let p = wv.convert(local, to: nil)
        let t = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: t, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: t + 0.05, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        else { return false }
        wv.mouseDown(with: down)
        wv.mouseUp(with: up)
        return true
    }

    // MARK: Рамки и сетка

    private var frames: [ObjectIdentifier: NSView] = [:]

    private func updateFrames() {
        for (_, v) in frames { v.removeFromSuperview() }
        frames = [:]
        guard isRunning else { return }
        let all: [(BrowserWindowController, NSColor)] = [(leader, isPaused ? NSColor.systemOrange : NSColor.systemRed)].compactMap { w, c in w.map { ($0, c) } }
            + followers.map { ($0, isPaused ? NSColor.systemOrange : strayed.contains(ObjectIdentifier($0)) ? NSColor.systemYellow : NSColor.systemBlue) }
        for (wc, color) in all {
            guard let content = wc.window?.contentView else { continue }
            let v = SyncFrameView(frame: content.bounds)
            v.color = color
            v.autoresizingMask = [.width, .height]
            content.addSubview(v, positioned: .above, relativeTo: nil)
            frames[ObjectIdentifier(wc)] = v
        }
    }

    /// Разложить окна сеткой на главном экране: ведущее — первым.
    func arrangeGrid(_ wcs: [BrowserWindowController]? = nil) {
        let list = wcs ?? ([leader].compactMap { $0 } + followers)
        guard !list.isEmpty, let screen = NSScreen.main?.visibleFrame else { return }
        let cols = Int(ceil(sqrt(Double(list.count))))
        let rows = Int(ceil(Double(list.count) / Double(cols)))
        let w = screen.width / CGFloat(cols), h = screen.height / CGFloat(rows)
        for (i, wc) in list.enumerated() {
            let c = i % cols, r = i / cols
            let f = NSRect(x: screen.minX + CGFloat(c) * w, y: screen.maxY - CGFloat(r + 1) * h, width: w, height: h)
            wc.window?.setFrame(f.insetBy(dx: 2, dy: 2), display: true, animate: false)
            WindowFrameMemory.markPlaced(wc.window)   // клетка сетки за профилем не запоминается
            wc.window?.orderFront(nil)
        }
    }
}

/// Цветная рамка поверх окна; клики проходят насквозь.
final class SyncFrameView: NSView {
    var color: NSColor = .systemBlue { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        color.setStroke()
        let p = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
        p.lineWidth = 4
        p.stroke()
    }
}

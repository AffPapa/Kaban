// Повтор сценария в профилях: по одному шагу, ожидания, ошибки, остановка.
import AppKit
import WebKit

/// Как идёт повтор в одном профиле.
struct ScenarioRun: Identifiable, Equatable {
    /// `left` — не запущен вовсе: профиль в архиве, удалён или отсеян командой.
    enum State: Equatable { case waiting, running, human, done, failed, stopped, left }
    let id = UUID()
    let profileID: UUID
    let name: String
    var state: State = .waiting
    /// Номер шага, на котором сейчас (или на котором остановились), с единицы.
    var step = 0
    var note = ""
    /// Сколько необязательных шагов пропущено.
    var skipped = 0

    var title: String {
        switch state {
        case .waiting: String(localized: "ждёт")
        case .running: note.isEmpty ? String(localized: "шаг \(step)") : note
        case .human: note.isEmpty ? String(localized: "шаг \(step): ждёт вас") : String(localized: "шаг \(step): \(note)")
        case .done: skipped > 0 ? String(localized: "готово, пропущено шагов: \(skipped)") : String(localized: "готово")
        case .failed, .stopped: step > 0 ? String(localized: "шаг \(step): \(note)") : note
        case .left: String(localized: "не запущен: \(note)")
        }
    }

    static func left(_ id: UUID, _ name: String, _ why: String) -> ScenarioRun {
        ScenarioRun(profileID: id, name: name, state: .left, note: why)
    }

    var outcome: ScenarioOutcome {
        let kind: ScenarioOutcome.Kind = switch state { case .done: .done; case .failed: .failed; case .left: .left; default: .stopped }
        return ScenarioOutcome(profileID: profileID, name: name, kind: kind, step: step, note: note, skipped: skipped)
    }
}

extension ScenarioRun {
    /// Строка сохранённого итога. Имя — нынешнее имя профиля: в итогах лежит только его номер.
    @MainActor init(_ o: ScenarioOutcome) {
        let state: State = switch o.kind { case .done: .done; case .failed: .failed; case .stopped: .stopped; case .left: .left }
        self.init(profileID: o.profileID, name: ScenarioHistory.shownName(o.profileID), state: state, step: o.step, note: o.note, skipped: o.skipped)
    }
}

/// Повтор сценария: профиль за профилем, в обычном окне профиля — его куки, прокси и устройство.
/// Одновременно работает один профиль. Мёртвый прокси, пропавшая кнопка или закрытое окно останавливают
/// только свой профиль; «Стоп» останавливает всё сразу.
@MainActor
final class ScenarioRunner: ObservableObject {
    static let shared = ScenarioRunner()

    @Published private(set) var runs: [ScenarioRun] = []
    @Published private(set) var scenario: Scenario?
    @Published private(set) var isRunning = false
    @Published private(set) var lockWait = false
    /// Показан сохранённый итог прошлого прохода (в том числе после перезапуска), а не идущий сейчас.
    @Published private(set) var shownPass: ScenarioPass?
    private var index = 0
    /// Сколько профилей идёт в работу: строки «не запущен» стоят в `runs` после них.
    private(set) var total = 0
    private var startedAt = Date()
    /// Удалено навсегда, пока шёл проход: строки таких профилей (и весь итог удалённого сценария) в историю не пишутся.
    private var goneProfiles: Set<UUID> = []
    private var scenarioGone = false

    func forget(profiles ids: Set<UUID>) { if isRunning { goneProfiles.formUnion(ids) } }
    func forget(scenario id: UUID) { if isRunning, scenario?.id == id { scenarioGone = true } }

    /// Паузы, секунды. Проверки их сокращают.
    struct Tempo {
        var step = 0.6...2.2
        var profile = 2.0...6.0
        var letter = 0.02...0.09
        /// Сколько ждать элемент, загрузку страницы и текст шага «подождать».
        var element = 10.0, load = 40.0, wait = 60.0
        /// Доля от «Паузы» сценария.
        var pause = 1.0

        /// «Ждать дольше» — втрое; необязательный шаг ищет своё вдвое меньше: чаще всего его просто нет.
        static let slow = 3.0, optional = 0.5

        /// Ожидания для этого шага.
        func scaled(for step: ScenarioStep) -> Tempo {
            var t = self
            let k = step.patient && step.allowsPatience ? Self.slow : 1
            let find = k * (step.canSkip && step.allowsSkip ? Self.optional : 1)
            t.load *= k; t.element *= find; t.wait *= find
            return t
        }
    }
    var tempo = Tempo()
    /// Ожидания идущего шага.
    private var pace = Tempo()
    /// Проверка прокси перед профилем: nil — работает, иначе — почему нет. Подменяется в проверках.
    var checkProxy: @MainActor (Profile) async -> String? = ScenarioRunner.proxyProblem

    private var epoch = 0
    /// Проход начат командой macOS: профиль без прокси в нём не идёт, даже если прокси сняли уже после старта.
    private var needsProxy = false
    private var humanDone = false
    /// Сайты, на которых шаги этого профиля можно делать помимо записанного: другой адрес того же сайта или разрешённый человеком.
    /// Разрешение — по записанному сайту: шагу, записанному на другом сайте, оно не достаётся.
    private var sites: [String: Set<String>] = [:]
    /// Профили, которые пошли в работу с прокси: сняли прокси, пока шла очередь, — с адреса этого Mac сценарий сам не пойдёт.
    private var proxied: Set<UUID> = []
    /// `missing` — не нашлось то, что шаг искал: необязательный шаг на этом пропускается, обычный — встаёт.
    /// `refused` — отказ до начала работы в профиле (окно не открывалось): пауза «между профилями» после него не нужна.
    private enum Halt: Error { case fail(String), refused(String), missing(String), stop, closed }

    var current: ScenarioRun? { runs.indices.contains(index) && isRunning ? runs[index] : nil }
    var position: Int { index + 1 }
    /// Сценарий сейчас работает в этом профиле: прогрев его подождёт (`RobotQueue.pump`).
    func worksIn(_ profile: UUID) -> Bool { current?.profileID == profile }

    /// Начать. Возвращает причину отказа или nil. `keepsOpen` — оставить окно после работы (повтор в одном профиле).
    /// Профили, которые в работу не идут (архив, удалён и `left` — отсеянные вызывающим), остаются в итогах строкой «не запущен: …».
    @discardableResult
    func start(_ s: Scenario, profiles: [UUID], keepsOpen: Bool = false, left: [(id: UUID, why: String)] = [], needsProxy: Bool = false) -> String? {
        guard KabanLock.shared.isOpen else { return String(localized: "Kaban заперт") }
        guard !isRunning else { return String(localized: "Сейчас идёт повтор сценария") }
        guard !ScenarioRecorder.shared.isRecording else { return String(localized: "Сначала закончите запись") }
        if let p = s.problem { return p }
        let app = BrowserApp.shared
        var seen = Set<UUID>(), list: [Profile] = [], out: [ScenarioRun] = []
        func name(_ id: UUID) -> String { app.profiles.profile(id)?.name ?? String(localized: "Профиль") }
        for id in profiles where seen.insert(id).inserted {
            guard let p = app.usableProfile(id) else { out.append(.left(id, name(id), String(localized: "профиль удалён"))); continue }
            if p.state == .active { list.append(p) } else { out.append(.left(id, p.name, String(localized: "в архиве"))) }
        }
        for l in left where seen.insert(l.id).inserted { out.append(.left(l.id, name(l.id), l.why)) }
        guard !list.isEmpty else {
            return out.isEmpty ? String(localized: "Отметьте профили") : String(localized: "Запускать не в чем: выбранные профили в архиве, удалены или без прокси")
        }
        scenario = s
        self.needsProxy = needsProxy
        shownPass = nil
        runs = list.map { ScenarioRun(profileID: $0.id, name: $0.name) } + out
        total = list.count
        proxied = Set(list.filter { $0.proxyID != nil }.map(\.id))
        startedAt = Date()
        goneProfiles = []
        scenarioGone = false
        index = 0
        isRunning = true
        epoch += 1
        let mine = epoch
        ScenarioHUD.show()
        Task { @MainActor in await self.work(s, keepsOpen: keepsOpen, epoch: mine) }
        return nil
    }

    /// «Стоп»: дальше не делается ничего; окно, в котором шла работа, остаётся открытым.
    func stop() {
        guard isRunning else { return }
        epoch += 1
        for i in runs.indices where [.waiting, .running, .human].contains(runs[i].state) {
            runs[i].state = .stopped
            runs[i].note = String(localized: "остановлено")
        }
        end(byHand: true)
    }

    /// Человек сделал своё (вошёл, ввёл код) — дальше по шагам.
    func resume() {
        guard isRunning, KabanLock.shared.isOpen, current?.state == .human else { return }
        humanDone = true
    }

    func clear() { if !isRunning { runs = []; scenario = nil; shownPass = nil } }

    /// Показать сохранённый итог: те же строки, что сразу после прохода.
    func show(_ pass: ScenarioPass) {
        guard !isRunning else { return }
        scenario = ScenarioStore.shared.scenario(pass.scenarioID)
        runs = pass.lines.map { ScenarioRun($0) }
        shownPass = pass
    }

    /// Конец прохода: итог — в базу (переживает перезапуск), человеку — уведомление. «Стоп» нажал сам человек — без уведомления.
    private func end(byHand: Bool = false) {
        isRunning = false
        lockWait = false
        let lines = runs.map(\.outcome).filter { !goneProfiles.contains($0.profileID) }
        if let s = scenario, !scenarioGone, !lines.isEmpty {
            let pass = ScenarioPass(scenarioID: s.id, scenarioName: s.name, startedAt: startedAt, finishedAt: Date(), lines: lines)
            ScenarioHistory.shared.add(pass)
            if !byHand { ScenarioNotice.passEnded(pass) }
        }
        ScenarioHUD.refresh()
        if !BrowserApp.shared.isTerminating { RobotQueue.shared.pump() }   // Kaban выходит — следующий автомат не начинаем
    }

    // MARK: Профиль за профилем

    private func work(_ s: Scenario, keepsOpen: Bool, epoch mine: Int) async {
        for i in 0..<total {
            guard epoch == mine else { return }   // «Стоп» сразу после старта: строку «остановлено» не затираем
            index = i
            runs[i].state = .running
            RobotQueue.shared.pump()   // прошлый профиль свободен
            var idle = false
            do {
                try await play(s, i, keepsOpen: keepsOpen, epoch: mine)
                runs[i].state = .done
                runs[i].note = ""
            } catch {
                // «Стоп» уже всё записал; поздний отказ страницы не должен попасть в чужой (новый) список.
                guard epoch == mine else { return }
                if case Halt.fail(let why) = error { runs[i].state = .failed; runs[i].note = why }
                else if case Halt.refused(let why) = error { runs[i].state = .failed; runs[i].note = why; idle = true }
                else { runs[i].state = .stopped; runs[i].note = String(localized: "окно закрыли") }
            }
            guard i + 1 < total else { continue }
            // Отказ до начала работы (профиль в архиве, занят, запас хранилищ выбран): пауза «между профилями» после него
            // не нужна — на тысячах отказов это часы ожидания. Главному циклу — передышка.
            if idle { await Task.yield(); guard epoch == mine else { return } } else if await !nap(tempo.profile, mine) { return }
        }
        end()
    }

    static func proxyProblem(_ p: Profile) async -> String? {
        let app = BrowserApp.shared
        guard let id = p.proxyID else { return p.proxyOnly ? String(localized: "у профиля нет прокси") : nil }
        if let r = app.proxies.proxy(id), ProxyGate.shared.isFresh(r) { return nil }
        let r = await app.proxies.check(id)
        return r?.lastStatus == "ok" ? nil : String(localized: "прокси не отвечает")
    }

    private func play(_ s: Scenario, _ i: Int, keepsOpen: Bool, epoch mine: Int) async throws {
        try await unlocked(mine)
        let app = BrowserApp.shared, id = runs[i].profileID, ref = ProfileRef.persistent(id)
        guard let p = app.usableProfile(id), p.state == .active else { throw Halt.refused(String(localized: "профиль удалён или в архиве")) }
        if needsProxy, p.proxyID == nil { throw Halt.refused(String(localized: "без прокси — команда так не запускает")) }
        if proxied.contains(id), p.proxyID == nil { throw Halt.refused(String(localized: "у профиля сняли прокси — запустите сценарий в нём заново")) }
        guard app.registry.canOpen(p.storeUUID) else { throw Halt.refused(String(localized: "с запуска открыто слишком много профилей — перезапустите Kaban")) }
        if RobotQueue.shared.isBusy(id) { throw Halt.refused(String(localized: "профиль сейчас прогревается")) }
        runs[i].note = p.proxyID == nil ? "" : String(localized: "проверка прокси")
        let slept = MacSleep.shared.count
        var problem = await checkProxy(p)
        if problem != nil, slept != MacSleep.shared.count { try await unlocked(mine); problem = await checkProxy(p) }
        guard epoch == mine else { throw Halt.stop }
        if let problem { throw Halt.fail(problem) }
        runs[i].note = ""
        sites = [:]
        pace = tempo
        try await unlocked(mine)
        // Пока шла проверка, прокси могли сменить: непроверенным не идём.
        guard let now = app.usableProfile(id), now.state == .active else { throw Halt.fail(String(localized: "профиль удалён или в архиве")) }
        guard now.proxyID == p.proxyID else { throw Halt.fail(String(localized: "прокси профиля сменился")) }
        // Пока шла проверка прокси, последнее место в запасе хранилищ могли занять прогрев или окно человека.
        guard app.registry.canOpen(now.storeUUID) else { throw Halt.fail(String(localized: "с запуска открыто слишком много профилей — перезапустите Kaban")) }

        let open = app.windows.controllers.last { $0.ref == ref }
        guard (open?.syncRole ?? SyncRole.none) == SyncRole.none else { throw Halt.fail(String(localized: "окно занято синхронизатором")) }
        let first = Scenario.address(s.steps[0].text)
        let wc: BrowserWindowController
        if let open { wc = open; open.newTab(url: first, select: true); if !Self.hidesWindows { KabanLock.shared.present(open) } }
        else { wc = app.windows.openWindow(profile: ref, urls: first.map { [$0] } ?? [], show: !Self.hidesWindows, clean: true) }
        guard let start = wc.selectedTab else { throw Halt.closed }
        var stage = Stage(wc: wc, tab: start, proxyID: p.proxyID, number: i + 1, name: p.name)
        stage.known = Set(wc.tabs.map(\.id))
        stage.own = [start]

        for (n, step) in s.steps.enumerated() {
            runs[i].step = n + 1
            if n > 0 { guard await nap(tempo.step, mine) else { throw Halt.stop } }
            pace = tempo.scaled(for: step)
            try await ready(&stage, i, mine)
            do { try await perform(step, isFirst: n == 0, &stage, i, mine) } catch Halt.missing(let why) {
                guard epoch == mine else { throw Halt.stop }
                guard step.canSkip, step.allowsSkip else { throw Halt.fail(why) }
                runs[i].skipped += 1
                runs[i].note = ""
            }
            // «Стоп» и «Закрыть итоги», пока страница отвечала (прокрутка, клавиша, ввод): строк этого прохода уже нет
            // или они чужие — дальше ни шага и ни записи в `runs`.
            guard epoch == mine else { throw Halt.stop }
        }
        pace = tempo
        // Последнее нажатие могло отправить форму — даём странице договорить. Страница не открылась — шаг не вышел:
        // «готово» без результата не пишем.
        guard await nap(tempo.step, mine) else { throw Halt.stop }
        try await loaded(stage, mine)
        guard epoch == mine else { throw Halt.stop }
        if !keepsOpen {
            if stage.pressed, let new = wc.selectedTab, !stage.known.contains(new.id) { stage.own.append(new) }
            let ours = stage.own
            if open != nil { if !stage.tab.isClosed, wc.tabs.count > 1 { wc.close(stage.tab) } }
            else if wc.tabs.allSatisfy({ t in ours.contains { $0 === t } }) { wc.closeWithoutSaving() }
            // Окно открыл сценарий, но человек завёл в нём свои вкладки (может быть, с набранным текстом): окно остаётся,
            // закрываются только вкладки сценария.
            else { for t in ours where !t.isClosed && wc.tabs.count > 1 { wc.close(t) } }
        }
    }

    /// Проверки не показывают окна на экране.
    static var hidesWindows = false

    private struct Stage {
        let wc: BrowserWindowController
        var tab: BrowserTab
        let proxyID: UUID?
        let number: Int
        let name: String
        var known: Set<UUID> = []
        /// Вкладки, в которых сценарий уже работал: закрылась последняя — возвращаемся только в свою прежнюю.
        var own: [BrowserTab] = []
        /// Прошлый шаг мог открыть новую вкладку (нажатие, Ввод); вкладку, которую открыл человек, не занимаем.
        var pressed = false
    }

    // MARK: Шаг

    private func nap(_ range: ClosedRange<Double>, _ mine: Int) async -> Bool {
        await PageCall.nap(range) { self.epoch == mine }
    }

    /// Запертый Kaban ничего в профилях не делает: ждём отпирания. Мак спал — ждём и сеть.
    private func unlocked(_ mine: Int) async throws {
        while MacSleep.shared.holds { guard await nap(0.25...0.25, mine) else { throw Halt.stop } }
        while !KabanLock.shared.isOpen {
            if !lockWait { lockWait = true }
            guard await nap(0.25...0.25, mine) else { throw Halt.stop }
        }
        if lockWait { lockWait = false }
        guard epoch == mine else { throw Halt.stop }
    }

    /// Перед каждым шагом: Kaban открыт, окно на месте, прокси тот же, страница догрузилась и ничего не спрашивает.
    private func ready(_ st: inout Stage, _ i: Int, _ mine: Int) async throws {
        try await unlocked(mine)
        guard BrowserApp.shared.windows.controllers.contains(where: { $0 === st.wc }) else { throw Halt.closed }
        // Нажатие открыло новую вкладку — дальше работаем в ней; она закрылась сама — возвращаемся в прежнюю свою.
        // Своих больше нет — останавливаемся: в чужой вкладке, которую открыл человек, сценарий не нажимает и не печатает.
        if st.pressed, let new = st.wc.selectedTab, !st.known.contains(new.id) { st.tab = new; st.own.append(new) }
        else if st.tab.isClosed {
            let present = st.wc.tabs
            st.own.removeAll { t in t.isClosed || !present.contains { $0 === t } }
            guard let back = st.own.last else { throw Halt.closed }
            st.tab = back
            if st.wc.selectedTab !== back { st.wc.select(back) }
        }
        st.known.formUnion(st.wc.tabs.map(\.id))
        st.pressed = false
        guard !st.tab.isClosed else { throw Halt.closed }
        guard BrowserApp.shared.usableProfile(runs[i].profileID)?.proxyID == st.proxyID else { throw Halt.fail(String(localized: "прокси профиля сменился")) }
        guard st.wc.syncRole == .none else { throw Halt.fail(String(localized: "окно занято синхронизатором")) }
        if st.tab.isHibernated || st.tab.needsReloadAfterCrash {   // вкладка уснула за долгую паузу или страница упала
            st.tab.wake()
            guard await nap(0.15...0.15, mine) else { throw Halt.stop }
        }
        try await loaded(st, mine)
        if st.tab.pendingQuestion != nil { try await human(st, i, mine) }
        // Пока страница грузилась или ждали человека, Kaban могли запереть: шаг начинается только при открытом.
        try await unlocked(mine)
    }

    private func loaded(_ st: Stage, _ mine: Int) async throws {
        let slept = MacSleep.shared.count
        try await settled(st, mine)
        if slept != MacSleep.shared.count {   // загрузку сорвал сон Mac, а не сайт
            try await unlocked(mine)
            if st.tab.errorPage.failingURL != nil { st.tab.reload() }
            guard await nap(0.15...0.15, mine) else { throw Halt.stop }
            try await settled(st, mine)
        }
        if st.tab.errorPage.failingURL != nil { throw Halt.fail(String(localized: "страница не открылась")) }
    }

    private func settled(_ st: Stage, _ mine: Int) async throws {
        let end = Date().addingTimeInterval(pace.load)
        while st.tab.webViewIfLoaded?.isLoading == true, end.timeIntervalSinceNow > 0 {
            guard await nap(0.1...0.1, mine) else { throw Halt.stop }
            if st.tab.isClosed { return }
        }
        // Долгая страница: если документ уже есть, работаем с тем, что показано.
        guard epoch == mine else { throw Halt.stop }
    }

    /// Шаг человека: окно вперёд и ждём «Дальше».
    private func human(_ st: Stage, _ i: Int, _ mine: Int, note: String = "") async throws {
        humanDone = false
        runs[i].note = note
        runs[i].state = .human
        // Человека зовут к вкладке сценария, а не к той, что открыта в окне сейчас.
        if st.wc.selectedTab !== st.tab { st.wc.select(st.tab) }
        if !Self.hidesWindows { KabanLock.shared.front(st.wc.window, key: true) }
        ScenarioHUD.refresh()
        while !humanDone {
            guard await nap(0.25...0.25, mine) else { throw Halt.stop }
            guard BrowserApp.shared.windows.controllers.contains(where: { $0 === st.wc }) else { throw Halt.closed }
            // Закрыли одну вкладку сценария, окно осталось: ждать «Дальше» больше не у чего — очередь профилей идёт дальше.
            if st.tab.isClosed { throw Halt.fail(String(localized: "вкладку сценария закрыли")) }
        }
        runs[i].state = .running
        runs[i].note = ""
    }

    private func perform(_ step: ScenarioStep, isFirst: Bool, _ st: inout Stage, _ i: Int, _ mine: Int) async throws {
        switch step.kind {
        case .open:
            guard let u = Scenario.address(step.text) else { throw Halt.fail(String(localized: "неверный адрес")) }
            if !isFirst { st.tab.load(u) }
            guard await nap(0.15...0.15, mine) else { throw Halt.stop }
            try await loaded(st, mine)
            guard let host = st.tab.url?.scheme, host.hasPrefix("http") else { throw Halt.fail(String(localized: "страница не открылась")) }
        case .pause:
            let s = Double(max(0, min(step.seconds, 3600))) * tempo.pause
            guard await nap(s * 0.85...s * 1.15, mine) else { throw Halt.stop }
        case .human:
            try await human(st, i, mine)
        case .scroll:
            try answered(await ask(["op": "scroll", "y": step.y], st), mine)
        case .wait:
            try await until(pace.wait, String(localized: "не появилось «\(step.text)»"), st, i, mine) { ["op": "text", "text": step.text] }
        case .click:
            try await act("click", step, st, i, mine)
            st.pressed = true
        case .check: try await act("check", step, st, i, mine)
        case .choose: try await act("choose", step, st, i, mine)
        case .key:
            if step.target == nil { try answered(await ask(["op": "key", "key": step.text], st), mine) } else { try await act("key", step, st, i, mine) }
            st.pressed = true
        case .input:
            if try await act("aim", step, st, i, mine) { try await type(step.text, site: step.site, st, i, mine) }
        }
    }

    /// Шаг без цели (прокрутка, клавиша): сделан, только если страница ответила. Зависла или её уже нет — «не вышло»,
    /// а не молчаливое «готово».
    private func answered(_ answer: String?, _ mine: Int) throws {
        guard epoch == mine else { throw Halt.stop }
        if answer == "hung" { throw Halt.fail(String(localized: "страница зависла")) }
        if answer == nil { throw Halt.fail(String(localized: "страница не ответила")) }
    }

    private func ask(_ a: [String: Any], _ st: Stage) async -> String? {
        guard !st.tab.isClosed, let wv = st.tab.webViewIfLoaded else { return nil }
        let tab = st.tab
        let r = await PageCall.ask(wv, ScenarioScript.source + ";return __kabanScn(a);", ["a": a], asking: { [weak tab] in tab?.pendingQuestion != nil })
        return r.hung ? "hung" : r.value as? String
    }

    /// false — на этом месте оказалось поле пароля или оплаты: шаг сделал человек.
    @discardableResult
    private func act(_ op: String, _ step: ScenarioStep, _ st: Stage, _ i: Int, _ mine: Int) async throws -> Bool {
        guard let t = step.target else { throw Halt.fail(String(localized: "шаг испорчен — запишите его заново")) }
        let seal = ScenarioSeal.open(t.seal, in: BrowserApp.shared.secrets)
        return try await until(pace.element, String(localized: "не нашлось: \(t.title)"), st, i, mine, site: step.site) {
            ["op": op, "t": t.js(seal: seal), "text": step.text, "value": step.value, "on": step.on, "key": step.text,
             "site": step.site, "sites": Array(self.sites[step.site] ?? [])]
        }
    }

    /// Повторять вопрос странице, пока не выйдет или не кончится время. Поле пароля — всегда человеку (тогда false).
    @discardableResult
    private func until(_ limit: Double, _ missing: String, _ st: Stage, _ i: Int, _ mine: Int, site: String = "",
                       _ request: () -> [String: Any]) async throws -> Bool {
        var end = Date().addingTimeInterval(limit), slept = MacSleep.shared.count
        while true {
            try await unlocked(mine)
            if st.tab.isClosed { throw Halt.closed }
            if st.tab.pendingQuestion != nil {
                try await human(st, i, mine)
                try await unlocked(mine)   // пока ждали человека, Kaban могли запереть
                if st.tab.isClosed { throw Halt.closed }
            }
            let answer = await ask(request(), st)
            guard epoch == mine else { throw Halt.stop }
            if answer == "ok" { return true }
            if answer == "hung" { throw Halt.fail(String(localized: "страница зависла")) }
            if slept != MacSleep.shared.count { slept = MacSleep.shared.count; end = Date().addingTimeInterval(limit) }   // время сна не считается
            if answer == "secret" { try await human(st, i, mine); return false }
            if let host = answer.flatMap({ $0.hasPrefix("site ") ? String($0.dropFirst(5)) : nil }) {
                if SiteMatch.of(page: host, login: site) != nil { sites[site, default: []].insert(host); continue }
                // Мог быть промежуточный адрес входа: ждём, пока страница вернётся. Не вернулась — решает человек.
                if end.timeIntervalSinceNow <= 0 {
                    try await human(st, i, mine, note: String(localized: "открылся другой сайт — \(host)"))
                    sites[site, default: []].insert(host)
                    end = Date().addingTimeInterval(limit)
                    continue
                }
            }
            if end.timeIntervalSinceNow <= 0 {
                if answer == "disabled" { throw Halt.fail(String(localized: "кнопка не нажимается")) }
                // Похожий элемент есть, но число в его подписи другое или его нечем сверить (шаг записан раньше или на другом Mac).
                throw Halt.missing(answer == "num" ? String(localized: "\(missing) — число в подписи другое или его не сверить; запишите шаг заново") : missing)
            }
            guard await nap(0.3...0.3, mine) else { throw Halt.stop }
        }
    }

    /// Родной ввод: страница получает те же события, что от клавиатуры.
    private func type(_ template: String, site: String, _ st: Stage, _ i: Int, _ mine: Int) async throws {
        var rng = SystemRandomNumberGenerator()
        let text = SyncText.render(template, name: st.name, number: st.number, using: &rng)
        guard let input = st.tab.webViewIfLoaded as? NSTextInputClient else { throw Halt.fail(String(localized: "сайт не принял текст")) }
        for piece in text.isEmpty ? [""] : SyncSession.pieces(text) {
            // Kaban заперли, пока страница отвечала, — ждём отпирания и спрашиваем её заново: печатать можно только
            // сразу после ответа «курсор в том же поле».
            repeat {
                try await unlocked(mine)
                switch await ask(["op": "still", "site": site, "sites": Array(sites[site] ?? [])], st) {
                case "ok": break
                case "secret": throw Halt.fail(String(localized: "здесь поле пароля или оплаты"))
                default: throw Halt.fail(String(localized: "курсор ушёл из поля"))
                }
                guard epoch == mine, !st.tab.isClosed else { throw Halt.stop }
            } while !KabanLock.shared.isOpen
            input.insertText(piece, replacementRange: NSRange(location: NSNotFound, length: 0))
            guard await nap(tempo.letter, mine) else { throw Halt.stop }
        }
        let landed = await ask(["op": "landed", "text": text], st)
        guard epoch == mine else { throw Halt.stop }
        if landed == "part" { throw Halt.fail(String(localized: "сайт принял текст не полностью")) }
        guard landed == "ok" else { throw Halt.fail(String(localized: "сайт не принял текст")) }
    }
}

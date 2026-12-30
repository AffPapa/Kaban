import AppKit
import SwiftUI

/// Менеджер прокси: список, вставка списком, проверка (IP, страна, город, часовой пояс, задержка), смена адреса по ссылке.
@MainActor
enum ProxiesWindow {
    static let model = ProxiesModel()
    /// Раздел «Прокси» в пульте.
    static func show() { ControlCenter.show(.proxies) }

    /// Открыть раздел на нужном прокси (ссылки со страницы ошибки): action — "check", "edit" или "show".
    static func reveal(_ id: UUID, action: String) {
        show()
        let m = model
        m.query = ""; m.project = nil; m.state = .all
        guard let r = BrowserApp.shared.proxies.proxy(id) else { return }
        m.selection = [id]
        switch action {
        case "edit": m.editing = r
        case "check": m.check([id])
        default: break
        }
    }
}

/// Отбор по состоянию в разделе «Прокси»: все, работают, не отвечают, ещё не проверены.
enum ProxyStateFilter: String, CaseIterable, Identifiable {
    case all, ok, fail, unchecked
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "Все прокси")
        case .ok: String(localized: "Работают")
        case .fail: String(localized: "Не отвечают")
        case .unchecked: String(localized: "Не проверены")
        }
    }

    /// Что сказать, когда под отбор не попал ни один прокси.
    var emptyTitle: String {
        switch self {
        case .all: String(localized: "Прокси нет")
        case .ok: String(localized: "Работающих прокси нет")
        case .fail: String(localized: "Неотвечающих прокси нет")
        case .unchecked: String(localized: "Непроверенных прокси нет")
        }
    }

    func matches(_ r: ProxyRecord) -> Bool {
        switch self {
        case .all: true
        case .ok: r.lastStatus == "ok"
        case .fail: r.lastStatus == "fail"
        case .unchecked: r.lastStatus != "ok" && r.lastStatus != "fail"
        }
    }
}

@MainActor
final class ProxiesModel: ObservableObject {
    @Published var selection = Set<UUID>()
    @Published var query = ""
    @Published var project: String?
    /// Отбор по состоянию. Временный: между запусками не запоминается.
    @Published var state = ProxyStateFilter.all
    /// Сортировка таблицы. Запоминается между запусками (`ProxySort`), как у таблицы профилей.
    @Published var sortOrder: [KeyPathComparator<ProxyRecord>] = [] {
        didSet { if remembersSort, sortOrder != oldValue { ProxySort.table.remember(sortOrder) } }
    }
    var remembersSort = TableSortMemory.atStart
    @Published var adding = false
    @Published var editing: ProxyRecord?
    @Published var checking = Set<UUID>()
    /// Прокси, которые ждут своей порции проверки (большой список проверяется порциями по `ProxyBulkAdd.checkPortion`).
    private(set) var queued = Set<UUID>()
    @Published var progress: (done: Int, total: Int)?
    @Published var notice = ""
    /// Итог массовой проверки, в котором есть неотвечающие: пока он на экране, рядом кнопка «Показать».
    private(set) var failedNotice = ""
    /// У строки итога есть что показать: неотвечающие ещё не отобраны.
    var offersFailed: Bool { !notice.isEmpty && notice == failedNotice && state != .fail }

    /// «Показать» у итога проверки: в таблице остаются неотвечающие (любого проекта — поиск и проект сбрасываются).
    func showFailed() {
        query = ""; project = nil
        state = .fail
    }
    @Published var tick = 0
    private var observer: Any?
    private var deleted: Any?

    init() {
        if remembersSort { sortOrder = ProxySort.table.recalled() }
        deleted = NotificationCenter.default.addObserver(forName: .kabanProxyDeleted, object: nil, queue: nil) { [weak self] note in
            guard let id = note.object as? UUID else { return }
            MainActor.assumeIsolated { self?.dropFromChecks(id) }
        }
        observer = NotificationCenter.default.addObserver(forName: .kabanProxiesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Рассылка не об итоге проверки (добавили, поправили, срок оплаты): после неё таблица рисуется целиком.
                if ProxyStore.postingResult == nil { self?.otherChanges &+= 1 }
                self?.proxiesChanged()
            }
        }
    }

    // MARK: Что перерисовать в таблице

    /// С чем нарисована таблица: по двум таким отметкам видно, какие строки изменились (`touched`).
    struct Drawn: Hashable {
        var proxiesStore: ObjectIdentifier, proxies: Int
        var profilesStore: ObjectIdentifier, profiles: Int
        var other: Int
        var checking: Set<UUID>
        /// Начало дня: срок оплаты в строке считается от «сегодня».
        var day: Date
    }
    private var otherChanges = 0

    var drawn: Drawn {
        let app = BrowserApp.shared
        return Drawn(proxiesStore: ObjectIdentifier(app.proxies), proxies: app.proxies.version,
                     profilesStore: ObjectIdentifier(app.profiles), profiles: app.profiles.version,
                     other: otherChanges, checking: checking, day: Calendar.current.startOfDay(for: Date()))
    }

    /// Строки, изменившиеся с отметки `was`: прокси с новым итогом проверки и те, у кого проверка началась или
    /// кончилась. nil — менялось и другое (профили, сами прокси, срок оплаты, день): таблицу заполнять целиком.
    func touched(since was: Drawn) -> Set<UUID>? {
        let now = drawn
        guard now.proxiesStore == was.proxiesStore, now.profilesStore == was.profilesStore, now.profiles == was.profiles,
              now.other == was.other, now.day == was.day,
              let checked = BrowserApp.shared.proxies.checkedOnly(since: was.proxies) else { return nil }
        return checked.union(now.checking.symmetricDifference(was.checking))
    }

    private var spendMemo: (key: [Int], value: ProxySpend)?

    /// Итог по всем прокси для строки внизу окна. Считается один раз на изменение прокси, профилей, заметок и дня.
    var spend: ProxySpend {
        let app = BrowserApp.shared
        let day = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        let key = [ObjectIdentifier(app.proxies).hashValue, app.proxies.version, ObjectIdentifier(app.profiles).hashValue, app.profiles.version, otherChanges, day]
        if let m = spendMemo, m.key == key { return m.value }
        let users = self.users
        let value = ProxySpend.make(app.proxies.proxies.map(\.id), price: ProxyNotes.price, due: ProxyNotes.due,
                                    users: { users[$0]?.count ?? 0 }, today: ProxyDay(Date()))
        spendMemo = (key, value)
        return value
    }

    private var usersMemo: (store: ObjectIdentifier, version: Int, users: [UUID: [Profile]])?
    /// Сколько раз профили раскладывались по прокси заново (для проверок).
    private(set) var userCounts = 0

    /// Профили по прокси. Считается один раз на изменение профилей, а не на каждую перерисовку раздела
    /// (на 5000 профилей это перебор всех профилей на каждый итог проверки).
    var users: [UUID: [Profile]] {
        let store = BrowserApp.shared.profiles
        if let m = usersMemo, m.store == ObjectIdentifier(store), m.version == store.version { return m.users }
        userCounts += 1
        let users = ProxyUsage.profilesByProxy()
        usersMemo = (ObjectIdentifier(store), store.version, users)
        return users
    }

    // MARK: Приём итогов проверки

    /// Что накопилось для экрана внутри большой пачки (массовая проверка, добавление списка).
    private var held = (dirty: false, progress: (done: Int, total: Int)?.none)
    /// Сколько проверок идёт сейчас: вторая, запущенная поверх первой, не должна, закончившись, убрать строку хода.
    private var running = 0
    /// Внутри пачки итоги идут один за другим — таблица и строка хода обновляются вместе с таблицей профилей
    /// (`BulkFollower`), не чаще раза в `BulkRefresh.every`; в конце пачки — итог.
    private(set) lazy var bulkFollower = BulkFollower { [weak self] in self?.showHeld() }

    /// Пульт скрыт, а прокси за это время менялись: таблицу перерисовать, когда его покажут (`pultShown`).
    private(set) var stale = false

    /// Рассылка «прокси изменились». Вне пачки таблица перерисовывается сразу. Скрытый пульт не перерисовывается
    /// вовсе: итог каждой проверки будил бы таблицу, которой никто не видит, — ставится только отметка «устарело».
    /// Итоги проверки подряд вне пачки: первый рисуется сразу, следующие — одной перерисовкой (`CheckResultBatch`).
    func proxiesChanged() {
        if ProfilesModel.pultHidden() { stale = true; return }
        if CheckResultBatch.shared.holds(.proxies) { return }
        guard ProfilesWindow.model.bulk.depth > 0 else { tick += 1; return }
        held.dirty = true
        bulkFollower.changed()
    }

    /// Ход массовой проверки: «проверено N из M».
    private func checkProgress(_ done: Int, _ total: Int) {
        if ProfilesModel.pultHidden() { held.progress = (done, total); stale = true; return }
        guard ProfilesWindow.model.bulk.depth > 0 else { progress = (done, total); return }
        held.progress = (done, total)
        bulkFollower.changed()
    }

    /// Окно пульта показали (`ControlCenterModel.refreshIfStale`): накопившееся, пока оно было скрыто, — на экран
    /// одним разом. Раздел «Прокси» и строка о прокси над таблицей профилей.
    static func pultShown() {
        guard !ProfilesModel.pultHidden() else { return }
        ProxyGateSummaryModel.shared.refreshIfStale()
        let m = ProxiesWindow.model
        guard m.stale else { return }
        m.stale = false
        m.held.dirty = true
        m.showHeld()
    }

    private func showHeld() {
        if let p = held.progress { held.progress = nil; if running > 0 { progress = p } }
        if held.dirty { held.dirty = false; tick += 1 }
    }

    /// Подпись кнопки отбора: что отобрано сейчас.
    var filterTitle: String {
        let parts = [state == .all ? nil : state.title, project].compactMap { $0 }
        return parts.isEmpty ? ProxyStateFilter.all.title : parts.joined(separator: " · ")
    }

    var projects: [String] { Array(Set(BrowserApp.shared.proxies.proxies.map(\.project).filter { !$0.isEmpty })).sorted() }

    var rows: [ProxyRecord] {
        // Как в поиске профилей: запрос делится на слова, найтись должно каждое (в любом порядке); «ё» = «е».
        let words = ProfileSearch.words(query)
        var all = BrowserApp.shared.proxies.proxies
        if let project { all = all.filter { $0.project == project } }
        if state != .all { all = all.filter(state.matches) }
        if !words.isEmpty {
            all = all.filter { r in
                let text = ProfileSearch.fold("\(r.label) \(r.project) \(r.host) \(r.lastIP) \(r.lastCountry) \(r.countryName) \(r.lastCity)")
                return words.allSatisfy { text.contains($0) }
            }
        }
        return ProxySort.sorted(all, by: sortOrder)
    }

    /// Итог массовой проверки — только по ответам этого запуска (13-Н20): запись, чья проверка не состоялась (нет
    /// интернета, отмена, прокси удалили), хранит прежний статус и «работающей» не считается.
    static func checkSummary(_ records: [ProxyRecord], asked: Int, since: Date) -> (text: String, failed: Int, skipped: Int) {
        let fresh = records.filter { ($0.lastCheckedAt ?? .distantPast) >= since }
        let failed = fresh.filter { $0.lastStatus == "fail" }.count
        let skipped = asked - fresh.count
        if skipped > 0 {
            let done = fresh.count
            if done == 0 { return (String(localized: "Проверка не состоялась: \(skipped). Похоже, нет интернета"), 0, skipped) }
            return (String(localized: "Проверено: \(done), не отвечают: \(failed), не удалось проверить: \(skipped)"), failed, skipped)
        }
        let text = failed == 0 ? String(localized: "Проверено: \(asked), все работают") : String(localized: "Проверено: \(asked), не отвечают: \(failed)")
        return (text, failed, 0)
    }

    /// Что не удалось при добавлении списка (пароли, которые не приняла Связка ключей): строка состояния тут же
    /// занята ходом проверки, а её итог затёр бы предупреждение — оно дописывается к итогу проверки.
    var addWarning = ""
    /// Кого просили проверить, пока его порция ещё шла: сам он мог уже ответить, а подключение ему поправили —
    /// новая редакция проверяется, когда порция закончится.
    private var again = Set<UUID>()

    /// Одна просьба «проверить»: кто ещё не проверен, сколько всего и сколько готово. Удалённый прокси из неё
    /// выбывает (`dropFromChecks`): «всего» уменьшается, и ход доходит до конца.
    @MainActor
    final class CheckRun {
        let ids: [UUID]
        var waiting: Set<UUID>
        var total: Int
        var done = 0
        var stopped = false
        var task: Task<Void, Never>?
        init(_ ids: [UUID]) { self.ids = ids; waiting = Set(ids); total = ids.count }
    }
    private(set) var runs: [CheckRun] = []
    /// Когда прокси встал на проверку: по этому времени видно, что его итог уже пришёл (`spins`).
    private var checkBegan: [UUID: Date] = [:]

    /// Крутится ли значок ожидания у строки. Прокси «проверяется», пока идёт его порция (до 100 прокси), но значок
    /// гаснет сразу, как пришёл его собственный итог: иначе рядом с уже показанной ошибкой он крутился бы до конца порции.
    func spins(_ p: ProxyRecord) -> Bool {
        guard checking.contains(p.id) else { return false }
        guard let began = checkBegan[p.id] else { return true }   // смена адреса: до конца
        return (p.lastCheckedAt ?? .distantPast) < began
    }

    /// Ход всех идущих проверок одной строкой.
    private func showRuns() {
        guard !runs.isEmpty else { return }
        checkProgress(runs.reduce(0) { $0 + $1.done }, runs.reduce(0) { $0 + $1.total })
    }

    /// «Остановить»: ждущие в очереди не начинаются, идущие запросы обрываются; у непроверенных состояние прежнее.
    /// Проверки, которые начал не этот раздел (открытие профиля, смена адреса), не трогаются.
    func stopChecks() {
        for run in runs where !run.stopped {
            run.stopped = true
            run.task?.cancel()
        }
        again.removeAll()   // отложенные просьбы «проверить ещё раз» тоже сняты
    }

    /// Прокси удалили: из идущих проверок он выбывает (саму его проверку обрывает `ProxyStore.delete`).
    func dropFromChecks(_ id: UUID) {
        for run in runs where run.waiting.remove(id) != nil { run.total -= 1 }
        queued.remove(id)
        checkBegan[id] = nil
        if checking.contains(id) { checking.remove(id) }
        showRuns()
    }

    func check(_ ids: [UUID]) {
        again.formUnion(ids.filter { checking.contains($0) })
        let ids = ids.filter { !checking.contains($0) && !queued.contains($0) }
        guard !ids.isEmpty else { return }
        // Большой список проверяется порциями: «проверяется» горит только у текущей порции, остальные ждут очереди.
        let portions = ProxyBulkAdd.portions(ids, by: ProxyBulkAdd.checkPortion)
        let began = Date()
        checking.formUnion(portions[0])   // первая порция — сразу, как и раньше
        for id in portions[0] { checkBegan[id] = began }
        queued.formUnion(portions.dropFirst().joined())
        ProxyAutoType.asked.formUnion(ids.filter(ProxyAutoType.isAuto))   // человек попросил — тип подбирается заново
        let run = CheckRun(ids)
        runs.append(run)
        progress = (runs.reduce(0) { $0 + $1.done }, runs.reduce(0) { $0 + $1.total })
        running += 1
        let typedBefore = ProxyAutoType.found
        run.task = Task { @MainActor in
            for portion in portions {
                queued.subtract(portion)
                let live = portion.filter(run.waiting.contains)   // без удалённых за время ожидания
                guard !run.stopped, !live.isEmpty else { continue }
                let now = Date()
                checking.formUnion(live)
                for id in live where checkBegan[id] == nil || portion != portions[0] { checkBegan[id] = now }
                await BrowserApp.shared.proxies.checkAll(live, finished: { id in
                    if !run.stopped, run.waiting.remove(id) != nil { run.done += 1 }
                    self.showRuns()
                })
                checking.subtract(live)
                for id in live { checkBegan[id] = nil }
            }
            running -= 1
            runs.removeAll { $0 === run }
            if running == 0 {
                held.progress = nil
                progress = nil
            } else { showRuns() }
            let px = BrowserApp.shared.proxies
            if run.stopped {
                notice = String(localized: "Проверка остановлена. Проверено: \(run.done) из \(run.total)")
                failedNotice = ""
            } else if run.total > 1 {
                let sum = Self.checkSummary(ids.compactMap(px.proxy), asked: run.total, since: began)
                notice = sum.text
                let typed = ids.filter { ProxyAutoType.found[$0] != nil && typedBefore[$0] != ProxyAutoType.found[$0] && px.proxy($0) != nil }.count
                if typed > 0 { notice += ". " + String(localized: "Тип определён сам: \(typed)") }
                if !addWarning.isEmpty { notice += ". " + addWarning }
                failedNotice = sum.failed == 0 ? "" : notice
            }
            addWarning = ""
            // Отложенные просьбы: проверяется только тот, кто так и остался непроверенным и сейчас не проверяется.
            let redo = run.stopped ? [] : again.filter { px.checking[$0] == nil && px.proxy($0)?.lastStatus == "unchecked" }
            again.removeAll()
            if !redo.isEmpty { check(px.proxies.map(\.id).filter(redo.contains)) }
        }
    }

    func changeIP(_ id: UUID) {
        checking.insert(id)
        notice = String(localized: "Смена адреса…")
        Task { @MainActor in
            let r = await BrowserApp.shared.proxies.changeIPReport(id)
            notice = r.text
            checking.remove(id)
        }
    }

    /// Вопрос остаётся только в одном случае: прокси стоит у профиля, который сейчас в сети (`isLive`), — его страницы
    /// сразу перестанут открываться (напрямую профиль не идёт), и работа в окне прервётся. Подменяется в тестах.
    static var confirmOpenProfilesLoseProxy: @MainActor (_ proxies: Int, _ openProfiles: [String]) -> Bool = { n, names in
        let a = NSAlert()
        a.messageText = n == 1 ? String(localized: "Удалить прокси открытого профиля?") : String(localized: "Удалить прокси: \(n)?")
        a.informativeText = String(localized: "Сейчас открыты: \(names.joined(separator: ", ")). Их страницы перестанут открываться, пока вы не назначите другой прокси. Напрямую профили не пойдут.")
        a.alertStyle = .critical
        a.addButton(withTitle: String(localized: "Удалить")).hasDestructiveAction = true
        a.addButton(withTitle: String(localized: "Отмена"))
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Профиль сейчас ходит в сеть через свой прокси: открыто окно браузера, «Мессенджеры» (после удаления
    /// прокси их страницы закрываются) или идёт прогрев.
    static func isLive(_ profileID: UUID) -> Bool {
        BrowserApp.shared.windows.controllers.contains { $0.ref.profileID == profileID }
            || MessengersWindow.isOpen(profileID: profileID)
            || RobotQueue.shared.runs.contains { $0.profileID == profileID && ($0.state == .running || $0.state == .paused || $0.state == .queued) }
    }

    /// Удалить сразу, без вопроса: внизу «Удалено прокси: N · Вернуть», и ⌘Z. Возврат кладёт пароль обратно
    /// в Связку ключей и снова назначает прокси тем профилям, где он стоял.
    func delete(_ ids: [UUID]) {
        let app = BrowserApp.shared
        let records = ids.compactMap { app.proxies.proxy($0) }
        guard !records.isEmpty else { return }
        let gone = Set(records.map(\.id))
        // Кому вернуть: профиль → его прокси (архивные тоже — у них в базе proxy_id обнулится так же).
        let assigned: [(profile: UUID, proxy: UUID)] = app.profiles.profiles.compactMap { p in
            guard let px = p.proxyID, gone.contains(px), p.state != .pendingDeletion else { return nil }
            return (p.id, px)
        }
        let openNames = assigned.compactMap { a in Self.isLive(a.profile) ? app.profiles.profile(a.profile)?.name : nil }
            + WorkChatStore.shared.chats.filter { c in c.path.proxyID.map(gone.contains) ?? false }.map(\.title)   // рабочий чат закроется сразу
        // Рабочие профили останутся без прокси — вопрос с тремя путями: раздать свободные, выбрать позже, отмена
        // (`ProxyOrphans`). Напрямую они не пойдут в любом случае. Профилей нет (только рабочие чаты) — прежний вопрос.
        let orphans = assigned.map(\.profile).filter { app.profiles.profile($0)?.state == .active }
        let names = Array(Set(openNames)).sorted()
        var deal: ProxyReplacement.Plan?
        if !orphans.isEmpty {
            let plan = ProxyOrphans.plan(for: orphans, losing: gone)
            switch ProxyOrphans.ask(.init(proxies: records.count, profiles: orphans.count, free: plan.pairs.count, openNames: names)) {
            case .cancel: return
            case .deal: deal = plan
            case .later: break
            }
        } else if !names.isEmpty, !Self.confirmOpenProfilesLoseProxy(records.count, names) { return }
        // Пароли — только в памяти и только пока можно вернуть (UndoCenter.secretLifetime).
        let saved: [(record: ProxyRecord, password: String?)] = records.map { r in
            if case .ok(let pw) = app.proxies.passwordState(r) { return (r, pw) }
            return (r, nil)
        }
        let notes = ProxyNotes.texts(records.map(\.id))   // срок оплаты уходит вместе с прокси и возвращается вместе с ним
        guard app.proxies.delete(records.map(\.id)) else { notice = String(localized: "Прокси не удалены: изменения не записались. Проверьте свободное место на диске и повторите."); return }
        assigned.forEach { app.reapplyProfile($0.profile) }
        selection.subtract(gone)
        var text = records.count == 1 ? String(localized: "Прокси «\(records[0].display)» удалён") : String(localized: "Удалено прокси: \(records.count)")
        if !assigned.isEmpty { text += " · " + String(localized: "профилей без прокси: \(assigned.count)") }
        UndoCenter.offerReporting(text, actionName: String(localized: "удаление прокси"), holdsSecret: true) { [weak self] in
            let back = Self.restore(saved, assigned: assigned)
            ProxyNotes.restore(notes.filter { key, _ in back.contains { key.hasSuffix($0.uuidString) } })
            self?.selection = back
            guard back.count < saved.count else { return .restored }
            let failed = String(localized: "Прокси не вернулись: изменения не записались. Проверьте свободное место на диске и повторите.")
            return back.isEmpty ? .failed(failed) : .partial(failed)
        }
        if let deal {
            let given = ProxyOrphans.deal(deal)   // своя запись для ⌘Z: сначала вернётся раздача, потом удаление
            notice = ProxyOrphans.dealtText(given: given, left: orphans.count - given)
        }
    }

    /// Вернуть удалённые прокси: запись, пароль в Связку, назначения профилям (если профиль с тех пор не получил другой).
    /// Возвращает прокси, которые база приняла: назначения возвращаются только им — профиль не должен указывать на
    /// прокси, которого нет. Пароль, который при удалении не прочитался, не объявляется «не заданным»: запись остаётся
    /// «пароль был, Связка ключей его не отдала», и проверка скажет «введите пароль», а не покажет прежнее «работает».
    @discardableResult
    static func restore(_ saved: [(record: ProxyRecord, password: String?)], assigned: [(profile: UUID, proxy: UUID)]) -> Set<UUID> {
        let app = BrowserApp.shared
        app.proxies.save(saved.map { s in
            var r = s.record
            if s.password == nil, r.hasPassword { r.lastStatus = "unchecked"; r.lastError = "" }
            return (r, s.password)
        })
        let alive = Set(saved.map(\.record.id).filter { app.proxies.proxy($0) != nil })
        let back = assigned.filter { a in alive.contains(a.proxy) && (app.profiles.profile(a.profile).map { $0.proxyID == nil } ?? false) }
        guard !back.isEmpty else { return alive }
        let map = Dictionary(back.map { ($0.profile, $0.proxy) }, uniquingKeysWith: { a, _ in a })
        app.profiles.update(ids: back.map(\.profile)) { p in p.proxyID = map[p.id] }
        back.forEach { app.reapplyProfile($0.profile) }
        return alive
    }
}

extension ProxyRecord {
    /// Метка столбца «Профили» для сортировки. Само число профилей на прокси в записи прокси не хранится —
    /// его подставляет `ProxySort.sorted` (считает один раз на сортировку); здесь только «какой это столбец».
    var usersSortKey: Int { 0 }
}

/// Порядок строк таблицы прокси и память о нём. Только показ: сами прокси, их проверка и применение не затронуты.
@MainActor
enum ProxySort {
    static let table = TableSort<ProxyRecord>(settingKey: "proxies.view.sort", columns: [
        .value("status", \.statusRank),
        .text("name", \.display),
        // Не проверяли — IP, места, пояса и задержки нет: такие прокси в конце при любом направлении.
        .text("ip", \.lastIP, emptyLast: true),
        .text("place", \.countryName, emptyLast: true),
        .text("timezone", \.lastTimezone, emptyLast: true),
        .value("latency", \.latencySortKey, isEmpty: { $0.lastLatencyMs == nil }),
        .value("users", \.usersSortKey),
    ])

    /// Строки по ключам сортировки. Число профилей на прокси считается один раз на сортировку.
    static func sorted(_ all: [ProxyRecord], by order: TableSort<ProxyRecord>.Order) -> [ProxyRecord] {
        guard order.contains(where: { $0.keyPath == \ProxyRecord.usersSortKey }) else { return table.sorted(all, by: order) }
        let users = ProxyUsage.profilesByProxy().mapValues(\.count)
        return table.sorted(all, by: order) { c, a, b in
            guard c.keyPath == \ProxyRecord.usersSortKey else { return nil }
            let x = users[a.id] ?? 0, y = users[b.id] ?? 0
            if x == y { return .orderedSame }
            return (x < y) == (c.order == .forward) ? .orderedAscending : .orderedDescending
        }
    }
}

struct ProxiesView: View {
    @ObservedObject var model: ProxiesModel
    /// Высота строки — на две строчки текста (название и адрес). Ошибка проверки стоит в строчке адреса, а не третьей.
    static let rowHeight: CGFloat = 38
    /// Ширина прошлого показа: с неё начинает новый вход, иначе таблица строится дважды (узкая, потом широкая).
    @MainActor static var lastWords = false
    @State private var words = ProxiesView.lastWords

    var body: some View {
        let _ = model.tick
        let app = BrowserApp.shared
        let rows = model.rows
        PaneBody(.proxies) { VStack(spacing: 0) {
            if rows.isEmpty { emptyState.frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                let users = model.users
                PieceTable(rows: rows, columns: ProxyColumns.all(users: users, checking: model.checking, spins: model.spins, narrow: !words), rowHeight: Self.rowHeight,
                           label: String(localized: "Прокси"), sort: ProxySort.table, order: $model.sortOrder, selection: $model.selection,
                           primary: { model.editing = app.proxies.proxy($0) }, delete: model.delete, keep: words ? "proxies" : "proxies.narrow",
                           stamp: model.drawn, touched: { was in (was.base as? ProxiesModel.Drawn).flatMap { model.touched(since: $0) } }) { ids in
                    ProxyRowMenu(model: model, ids: ids, profiles: users)
                }
                .id(words)   // набор столбцов таблица получает один раз: узкий раздел и широкий — две разные таблицы
            }
            if let pr = model.progress {
                HStack(alignment: .bottom, spacing: 10) {
                    ProgressView(value: Double(min(pr.done, pr.total)), total: Double(max(pr.total, 1))) { Text("Проверено \(pr.done) из \(pr.total)").font(.caption) }
                    Button("Остановить") { model.stopChecks() }.controlSize(.small).fixedSize()
                        .help("Остановить проверку: непроверенные прокси останутся как были")
                }
                .padding(.horizontal).padding(.vertical, 6)
            } else if !model.notice.isEmpty {
                HStack {
                    Text(model.notice).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if model.offersFailed {
                        Button("Показать") { model.showFailed() }.controlSize(.small).fixedSize()
                            .help("Оставить в таблице только неотвечающие прокси")
                    }
                    Spacer()
                    Button { model.notice = "" } label: { Image(systemName: "xmark") }.buttonStyle(.hitBorderless).controlSize(.small).help("Скрыть").accessibilityLabel("Скрыть")
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            if !app.proxies.proxies.isEmpty {
                Divider()
                Text(verbatim: model.spend.line(total: app.proxies.proxies.count)).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 5)
                    .help("Цена за месяц берётся из «Цена и поставщик…». Простаивают — прокси без профилей. Кончается оплата — срок вышел или выйдет за 3 дня.")
            }
        } }
        .toolbarWords($words, from: 900)
        .onChange(of: words) { _, now in Self.lastWords = now }
        .paneTop(.proxies, Self.top(model, words: words, hasRows: !rows.isEmpty))   // верх — в строке окна: `ProxiesTop.swift`
        .sheet(isPresented: $model.adding) { ProxyPasteSheet { model.adding = false } }
        .sheet(item: $model.editing) { r in ProxyEditSheet(record: r) { model.editing = nil } }
    }

    /// Пустой список — значок, одна фраза и одна кнопка (без пустой таблицы).
    @ViewBuilder private var emptyState: some View {
        if !model.query.isEmpty {
            ContentUnavailableView.search(text: model.query)
        } else if model.state != .all {
            ContentUnavailableView {
                Label(model.state.emptyTitle, systemImage: "line.3.horizontal.decrease.circle")
            } actions: { Button("Показать все") { model.state = .all } }
        } else if model.project != nil {
            ContentUnavailableView("В этом проекте прокси нет", systemImage: "line.3.horizontal.decrease.circle")
        } else {
            ContentUnavailableView {
                Label("Прокси нет", systemImage: "network")
            } description: {
                Text("Вставьте список строк — формат Kaban поймёт сам.")
            } actions: { Button("Добавить прокси…") { model.adding = true }.buttonStyle(.borderedProminent) }
        }
    }
}

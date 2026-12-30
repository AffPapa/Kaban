// Ворота прокси: пока прокси профиля не отвечает, страницы не грузятся, чтобы не выдать настоящий адрес.
import AppKit

/// Почему ворота прокси закрыты для профиля. Пока причина есть, вкладки профиля в сеть не ходят.
enum ProxyGateBlock: Equatable, Sendable {
    /// Идёт проверка прокси перед запуском.
    case checking
    /// Проверка идёт дольше `ProxyGate.launchWait`.
    case slow
    /// Профиль ходит только через прокси, а прокси у него нет (удалили).
    case noProxy
    /// Последняя проверка прокси неудачна; в скобках — её текст (без адреса и пароля прокси).
    case down(String)
    /// Нет интернета: прокси не проверить, «не отвечает» ему не ставим.
    case offline

    /// Идёт проверка — решения человека пока не нужно.
    var isWaiting: Bool { self == .checking || self == .slow }
}

extension Notification.Name {
    /// Состояние ворот прокси изменилось (для строк пульта и карточки).
    static let kabanProxyGateChanged = Notification.Name("kaban.proxy.gate.changed")
}

extension ProxyEndpoint {
    /// Заглушка вместо удалённого прокси: закрытый порт этого же Mac, запасного прямого пути нет.
    /// Ставится хранилищу профиля «только через прокси», у которого прокси удалили: что бы ни попыталось
    /// загрузиться через это хранилище, в интернет с адреса Mac оно не выйдет.
    static let blackhole = ProxyEndpoint(proto: .http, host: "127.0.0.1", port: 1)
    var isBlackhole: Bool { host == "127.0.0.1" && port == 1 && proxyID == nil }
}

/// Автомат «Прокси сами» (Р6, раздел 3): ворота перед открытием профиля.
///
/// Правило: профиль «только через прокси» (`Profile.proxyOnly`) открывает страницы, только когда его прокси
/// есть и проверен. Прокси проверяется перед каждым запуском; успешная проверка не старше `freshFor` годится без повтора.
/// Пока проверка идёт или неудачна, окно профиля открыто, но его вкладки получают контекст «за воротами»
/// (`TabContext.gate`): в сеть не ходят и показывают «Проверяем прокси…» / «Прокси не отвечает».
///
/// Состояние ворот считается из данных (`windowBlock`), а не хранится: прокси нет → закрыто; последняя проверка
/// неудачна → закрыто; свежей успешной проверки нет и профиль ещё не пропущен в этом запуске → проверка.
@MainActor
final class ProxyGate {
    static let shared = ProxyGate()

    /// Успешная проверка считается свежей столько секунд (Р6 п. 3.3).
    static var freshFor: TimeInterval = 600
    /// Через столько секунд ожидания текст меняется на «Прокси отвечает медленно, ждём…».
    static var launchWait: TimeInterval = 5
    static let barKey = "proxy.gate"

    /// Проверка перед запуском включена. Под XCTest и в проверочном запуске выключена, пока тест не включит:
    /// иначе старые тесты с выдуманными прокси пошли бы проверять их в сеть. Запрет «прокси нет» действует всегда.
    var enabled: Bool {
        get { forced ?? (NSClassFromString("XCTestCase") == nil && !SmokeTest.isActive) }
        set { forced = newValue }
    }
    private var forced: Bool?
    /// Сама ставит новые прокси на проверку (Р6 п. 3.2). Под XCTest выключено, пока тест не включит.
    var autoCheckAdded: Bool {
        get { forcedAutoCheck ?? (NSClassFromString("XCTestCase") == nil && !SmokeTest.isActive) }
        set { forcedAutoCheck = newValue }
    }
    private var forcedAutoCheck: Bool?
    /// Часы — для тестов.
    var clock: () -> Date = Date.init

    /// Профили, пропущенные воротами в этом запуске, и ключ прокси, с которым пропущены: новая вкладка
    /// в уже открытом профиле не ждёт проверки заново. Сменили или поправили прокси — ключ другой, проверка снова.
    private var admitted: [UUID: String] = [:]
    /// Профили, у которых ворота сейчас ждут проверку.
    private var running: Set<UUID> = []
    private var slow: Set<UUID> = []
    /// Профили, которым прямо сейчас ищут свободный прокси: второе нажатие не заменяет только что поставленный.
    var replacing: Set<UUID> = []
    /// Прокси, последняя проверка которых упёрлась в «нет интернета».
    private var offline: Set<UUID> = []

    // MARK: Решение

    /// Свежая успешная проверка.
    func isFresh(_ r: ProxyRecord) -> Bool {
        guard r.lastStatus == "ok", let at = r.lastCheckedAt else { return false }
        let age = clock().timeIntervalSince(at)
        return age <= Self.freshFor && age > -60
    }

    /// Запрет, который не зависит от проверок: профиль «только через прокси» без прокси. Действует на всё,
    /// что работает от имени профиля (вкладки, прогрев, мессенджеры, значки, подсказки), и не отключается.
    func hardBlock(_ p: Profile) -> ProxyGateBlock? {
        guard p.proxyOnly else { return nil }
        return BrowserApp.shared.proxies.proxy(p.proxyID) == nil ? .noProxy : nil
    }

    /// Закрыты ли ворота для окон профиля и почему. nil — открыты. Ничего не меняет и не запускает.
    func windowBlock(_ p: Profile) -> ProxyGateBlock? {
        guard p.proxyOnly else { return nil }
        guard let r = BrowserApp.shared.proxies.proxy(p.proxyID) else { return .noProxy }
        guard enabled else { return nil }
        if r.lastStatus == "fail" { return .down(r.lastError) }
        if let key = admitted[p.id], key == Self.key(r) { return nil }
        if isFresh(r) { return nil }
        if offline.contains(r.id) { return .offline }
        return slow.contains(p.id) ? .slow : .checking
    }

    func windowBlock(_ id: UUID) -> ProxyGateBlock? {
        BrowserApp.shared.usableProfile(id).flatMap(windowBlock)
    }

    private static func key(_ r: ProxyRecord) -> String { BrowserApp.shared.proxies.endpoint(r.id)?.cacheKey ?? r.id.uuidString }

    /// Вкладке профиля нужен контекст: решить, открыты ли ворота. Закрыты из-за непроверенного прокси — проверка
    /// запускается сама. Зовёт `BrowserApp.makeContext`.
    func blockForNewTab(_ p: Profile) -> ProxyGateBlock? {
        guard let block = windowBlock(p) else {
            if p.proxyOnly, enabled, let r = BrowserApp.shared.proxies.proxy(p.proxyID) { admitted[p.id] = Self.key(r) }
            return nil
        }
        if block.isWaiting { ensureCheck(p) }
        return block
    }

    // MARK: Проверка

    /// Проверить прокси профиля для ворот (одна проверка на профиль за раз).
    func ensureCheck(_ p: Profile) {
        guard let proxyID = p.proxyID else { return }
        ensureCheck(owner: p.id, proxyID: proxyID)
    }

    /// То же для любого хозяина ворот: профиля или частного окна (`owner` — номер профиля или сеанса частного окна).
    private func ensureCheck(owner profileID: UUID, proxyID: UUID) {
        guard !running.contains(profileID) else { return }
        running.insert(profileID)
        let checkedBefore = BrowserApp.shared.proxies.proxy(proxyID)?.lastCheckedAt
        Task { @MainActor in
            let waiter = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(Self.launchWait * 1_000_000_000))
                guard !Task.isCancelled, self.running.contains(profileID) else { return }
                self.slow.insert(profileID)
                self.refreshOwner(profileID)
            }
            await self.acquireSlot()
            _ = await BrowserApp.shared.proxies.check(proxyID)   // итог придёт в `proxyChecked`
            self.releaseSlot()
            waiter.cancel()
            self.running.remove(profileID)
            self.slow.remove(profileID)
            let after = BrowserApp.shared.proxies.proxy(proxyID)
            // «Прошла» — только если эта проверка действительно записала новый успешный итог: прежнее «рабочий»
            // от давней проверки (например, проверка не состоялась из-за обрыва сети) пропуском не считается.
            if let r = after, r.lastStatus == "ok", r.lastCheckedAt != checkedBefore || self.isFresh(r) {
                // Профиль пропущен (не зависит от того, сколько проверка длилась).
                if self.proxyID(ofOwner: profileID) == proxyID { self.admitted[profileID] = Self.key(r) }
            } else if let r = after, r.lastStatus != "fail" {
                // Проверку сняли («Остановить» в разделе «Прокси»): интернет тут ни при чём. Окну профиля ответ всё равно
                // нужен — ворота проверяют сами ещё раз, а не пишут «Нет интернета» до ручной проверки.
                if BrowserApp.shared.proxies.stoppedChecks.contains(proxyID), self.proxyID(ofOwner: profileID) == proxyID,
                   self.restarts[profileID, default: 0] < Self.restartLimit {
                    self.restarts[profileID, default: 0] += 1
                    self.ensureCheck(owner: profileID, proxyID: proxyID)
                    self.refreshOwner(profileID)
                    return
                }
                self.offline.insert(proxyID)   // проверка ничего не решила — не крутим её без конца, ждём «Проверить ещё раз»
            }
            self.restarts[profileID] = nil
            self.refreshOwner(profileID)
        }
    }

    /// Сколько раз подряд ворота сами повторяют снятую проверку (дальше — ждать «Проверить ещё раз»).
    static let restartLimit = 3
    private var restarts: [UUID: Int] = [:]

    /// Прокси хозяина ворот: профиля или частного окна.
    private func proxyID(ofOwner id: UUID) -> UUID? {
        BrowserApp.shared.privateProxies[id] ?? BrowserApp.shared.usableProfile(id)?.proxyID
    }

    private func refreshOwner(_ id: UUID) {
        if BrowserApp.shared.privateProxies[id] != nil { refreshPrivate(id) } else { refresh(id) }
    }

    /// Одновременно ворота проверяют не больше пяти прокси (как «Проверить все»): восстановление сеанса
    /// с сотней окон не должно открыть сотню соединений разом.
    static let maxParallelChecks = 5
    private var activeChecks = 0
    private var slotWaiters: [CheckedContinuation<Void, Never>] = []

    private func acquireSlot() async {
        if activeChecks < Self.maxParallelChecks { activeChecks += 1; return }
        await withCheckedContinuation { slotWaiters.append($0) }
    }

    private func releaseSlot() {
        if slotWaiters.isEmpty { activeChecks -= 1 } else { slotWaiters.removeFirst().resume() }
    }

    /// «Проверить ещё раз» (полоска, страница, карточка).
    func retry(_ profileID: UUID) {
        if let pid = BrowserApp.shared.privateProxies[profileID] {   // частное окно
            offline.remove(pid)
            if !running.contains(profileID) { ensureCheck(owner: profileID, proxyID: pid); refreshPrivate(profileID) }
            return
        }
        guard let p = BrowserApp.shared.usableProfile(profileID), let proxyID = p.proxyID else { return }
        offline.remove(proxyID)
        if running.contains(profileID) { return }
        ensureCheck(p)
        refresh(profileID)
    }

    /// Проверка прокси закончилась (любая: ворота, кнопка «Проверить», прогрев). Зовёт `ProxyStore.runCheck`.
    func proxyChecked(_ proxyID: UUID, offline isOffline: Bool) {
        if isOffline { offline.insert(proxyID) } else { offline.remove(proxyID) }
        for p in ProxyUsage.users(of: proxyID) { refresh(p.id) }
        for (sid, pid) in BrowserApp.shared.privateProxies where pid == proxyID { refreshPrivate(sid) }
    }

    /// Прокси удалили. `profiles` — профили, у которых он стоял. Их окна сразу перестают ходить в сеть,
    /// мессенджеры закрываются; частные окна, открытые с этим прокси, — тоже за ворота.
    func proxyDeleted(_ proxyID: UUID, profiles: [UUID]) {
        offline.remove(proxyID)
        let app = BrowserApp.shared
        for id in profiles {
            admitted[id] = nil
            MessengersWindow.close(profileID: id)
            refresh(id)
        }
        for (sid, pid) in app.privateProxies where pid == proxyID {
            let ref = ProfileRef.privateSession(sid)
            let ctx = app.makeContext(ref)
            for wc in app.windows.controllers where wc.ref == ref {
                wc.tabs.forEach { $0.closeGate(ctx) }
                showBar(wc, block: .noProxy, hasLiveTabs: false)
            }
        }
    }

    /// Подключение прокси поправили (адрес, порт, тип, логин или пароль). Профили с ним пересоздают вкладки сами
    /// (`reapplyProfile`), а у частного окна хранилище одно на всё окно и пересоздать его нельзя — данные окна
    /// пропали бы. Поэтому хранилищу частного окна новая настройка ставится на месте, а его вкладки проходят через
    /// ворота: получают новый контекст (логин и пароль для ответа прокси — уже новые) и грузятся заново.
    /// Без этого новые вкладки частного окна шли бы через прежний сервер. Возвращает затронутые частные окна.
    @discardableResult
    func proxyEdited(_ proxyID: UUID) -> [UUID] {
        let app = BrowserApp.shared
        let sessions = app.privateProxies.filter { $0.value == proxyID }.map(\.key)
        for sid in sessions {
            let ref = ProfileRef.privateSession(sid)
            let endpoint = app.proxies.endpoint(proxyID)
            app.registry.apply(proxy: endpoint ?? .blackhole, to: app.registry.privateStore(sid, proxy: endpoint ?? .blackhole))
            admitted[sid] = nil
            let ctx = app.makeContext(ref)
            // Поправленный прокси ещё не проверен — вкладки ждут проверки за воротами и продолжат уже с ним.
            guard ctx.gate == nil else { app.windows.controllers.filter { $0.ref == ref }.flatMap(\.tabs).forEach { $0.closeGate(ctx) }; continue }
            for tab in app.windows.controllers.filter({ $0.ref == ref }).flatMap(\.tabs) where tab.context.gate == nil {
                tab.closeGate(ctx.gated(.checking))
                tab.liftGate(ctx)
            }
        }
        return sessions
    }

    /// Окно профиля закрыли: последнее — профиль при следующем открытии пойдёт через ворота заново.
    func windowClosed(_ ref: ProfileRef) {
        guard case .persistent(let id) = ref else { return }
        if !BrowserApp.shared.windows.controllers.contains(where: { $0.ref == ref }) { admitted[id] = nil }
    }

    /// Первое окно профиля открывается: прошлый пропуск не считается.
    func beforeFirstWindow(_ id: UUID) { admitted[id] = nil }

    // MARK: Привести окна профиля к состоянию ворот

    /// Пересчитать ворота профиля и привести к ним его вкладки, полоску и отложенные окна сеанса.
    func refresh(_ profileID: UUID) {
        let app = BrowserApp.shared
        defer {
            MessengersWindow.gateChanged(profileID: profileID)
            NotificationCenter.default.post(name: .kabanProxyGateChanged, object: profileID)
        }
        guard let p = app.usableProfile(profileID) else { return }
        let ref = ProfileRef.persistent(profileID)
        let wcs = app.windows.controllers.filter { $0.ref == ref }
        let tabs = wcs.flatMap(\.tabs)
        guard let block = windowBlock(p) else {
            if tabs.contains(where: { $0.context.gate != nil }), let ctx = app.availableContext(ref) {
                var rebuilt = true
                for tab in tabs where tab.context.gate != nil { rebuilt = tab.liftGate(ctx) && rebuilt }
                if !rebuilt { app.reapplyProfile(profileID) }   // хранилище успели сменить — вкладки пересоздаются
            }
            wcs.forEach { $0.infoBar(Self.barKey)?.dismiss() }
            if p.proxyOnly, enabled, !wcs.isEmpty, let r = app.proxies.proxy(p.proxyID) { admitted[profileID] = Self.key(r) }
            if app.windows.heldProfiles.contains(profileID) { app.windows.openHeld(profileID) }
            return
        }
        if !block.isWaiting { admitted[profileID] = nil }
        // Контекст «за воротами» заодно ставит хранилищу заглушку вместо удалённого прокси; хранилище, которого
        // сейчас нет в памяти, ради этого не создаём — оно получит заглушку при первом же обращении.
        guard !tabs.isEmpty || app.registry.hasLiveStore(p.storeUUID) else {
            if block.isWaiting, app.windows.heldProfiles.contains(profileID) { ensureCheck(p) }
            return
        }
        let ctx = app.gatedContext(p, block)
        // Прокси удалили — за ворота уходят все вкладки, и загруженные тоже. Прокси просто перестал отвечать —
        // загруженные страницы не трогаем (в сеть мимо прокси им всё равно не выйти), закрываем остальные и новые.
        // Вкладка со страницей «сайт не открылся» сайта не показывает — она тоже уходит за ворота и говорит «Прокси не работает».
        for tab in tabs where block == .noProxy || tab.context.gate != nil || tab.webViewIfLoaded == nil || tab.errorPage.token != nil { tab.closeGate(ctx) }
        let live = tabs.contains { $0.context.gate == nil }
        wcs.forEach { showBar($0, block: block, hasLiveTabs: live) }
        if block.isWaiting, !tabs.isEmpty || app.windows.heldProfiles.contains(profileID) { ensureCheck(p) }
    }

    // MARK: Частное окно с прокси

    /// Закрыты ли ворота частного окна, открытого с прокси, и почему. Правило то же, что у окна профиля: прокси
    /// удалён, не отвечает или не проверен — страницы не грузятся. Окно без прокси (из профиля без прокси) ходит напрямую.
    func privateBlock(_ sid: UUID) -> ProxyGateBlock? {
        let app = BrowserApp.shared
        guard let pid = app.privateProxies[sid] else { return nil }
        guard let r = app.proxies.proxy(pid) else { return .noProxy }
        guard enabled else { return nil }
        if r.lastStatus == "fail" { return .down(r.lastError) }
        if let key = admitted[sid], key == Self.key(r) { return nil }
        if isFresh(r) { return nil }
        if offline.contains(r.id) { return .offline }
        return slow.contains(sid) ? .slow : .checking
    }

    /// Вкладке частного окна нужен контекст. Зовёт `BrowserApp.makeContext`; непроверенный прокси сам встаёт на проверку.
    func blockForNewPrivateTab(_ sid: UUID) -> ProxyGateBlock? {
        guard let block = privateBlock(sid) else {
            if enabled, let r = BrowserApp.shared.proxies.proxy(BrowserApp.shared.privateProxies[sid]) { admitted[sid] = Self.key(r) }
            return nil
        }
        if block.isWaiting, let pid = BrowserApp.shared.privateProxies[sid] { ensureCheck(owner: sid, proxyID: pid) }
        return block
    }

    /// Частное окно открыто из окна, чьи ворота в эту минуту открыты: второй раз тот же прокси не проверяем.
    func admitPrivate(_ sid: UUID) {
        guard enabled, let r = BrowserApp.shared.proxies.proxy(BrowserApp.shared.privateProxies[sid]), r.lastStatus != "fail" else { return }
        admitted[sid] = Self.key(r)
    }

    /// Сеанс частного окна закончен.
    func privateSessionEnded(_ sid: UUID) { admitted[sid] = nil; running.remove(sid); slow.remove(sid) }

    /// Привести вкладки частного окна к состоянию его ворот (итог проверки прокси, «Проверить ещё раз»).
    func refreshPrivate(_ sid: UUID) {
        let app = BrowserApp.shared
        let ref = ProfileRef.privateSession(sid)
        let wcs = app.windows.controllers.filter { $0.ref == ref }
        let tabs = wcs.flatMap(\.tabs)
        guard let block = privateBlock(sid) else {
            if tabs.contains(where: { $0.context.gate != nil }) {
                let ctx = app.makeContext(ref)
                if ctx.gate == nil { for tab in tabs where tab.context.gate != nil { tab.liftGate(ctx) } }
            }
            wcs.forEach { $0.infoBar(Self.barKey)?.dismiss() }
            return
        }
        guard block != .noProxy else { return }   // прокси удалён — окно уже закрыл `proxyDeleted`
        if !block.isWaiting { admitted[sid] = nil }
        guard !tabs.isEmpty else { return }
        let ctx = app.makeContext(ref)
        guard ctx.gate != nil else { return }
        for tab in tabs where tab.context.gate != nil || tab.webViewIfLoaded == nil || tab.errorPage.token != nil { tab.closeGate(ctx) }
        let live = tabs.contains { $0.context.gate == nil }
        wcs.forEach { showBar($0, block: block, hasLiveTabs: live) }
    }

    // MARK: Страница не открылась — не умер ли прокси

    /// Ошибка загрузки запускает проверку прокси не чаще раза в столько секунд (и никогда — пока идёт другая).
    static var failCheckEvery: TimeInterval = 30
    private var failChecked: [UUID: Date] = [:]

    /// Страница у вкладки с прокси не открылась из-за сети (`ErrorPage.blamesProxy`): прокси сразу проверяется.
    /// Не отвечает — проверка запишет это, и ворота закроются для всех вкладок профиля (`proxyChecked` → `refresh`):
    /// эта вкладка покажет «Прокси не работает», остальные и новые в сеть не пойдут. Отвечает — остаётся обычная
    /// страница ошибки сайта. true — проверка запущена.
    @discardableResult
    func pageFailed(_ tab: BrowserTab) -> Bool {
        let app = BrowserApp.shared
        guard enabled, tab.context.gate == nil, !tab.context.isUnavailable,
              let proxyID = tab.context.proxy?.proxyID, let r = app.proxies.proxy(proxyID) else { return false }
        // Прокси должен быть нынешним прокси хозяина вкладки: у вкладки, которую вот-вот пересоздадут, он прежний.
        switch tab.ref {
        case .persistent(let id): guard app.usableProfile(id)?.proxyID == proxyID else { return false }
        case .privateSession(let sid): guard app.privateProxies[sid] == proxyID else { return false }
        case .workChat: return false   // у рабочих чатов свой сторож прокси
        }
        guard r.lastStatus != "fail", app.proxies.checking[proxyID] == nil else { return false }
        let now = clock()
        if let at = failChecked[proxyID], abs(now.timeIntervalSince(at)) < Self.failCheckEvery { return false }
        if let at = r.lastCheckedAt, r.lastStatus == "ok", abs(now.timeIntervalSince(at)) < Self.failCheckEvery { return false }   // только что отвечал — виноват сайт
        failChecked[proxyID] = now
        Task { @MainActor in
            await self.acquireSlot()
            _ = await app.proxies.check(proxyID)   // итог придёт в `proxyChecked`
            self.releaseSlot()
        }
        return true
    }

    // MARK: Действия человека

    /// Вопрос «Открыть без прокси?». Подменяется в тестах.
    static var confirmDirect: @MainActor (String) -> Bool = { name in
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = String(localized: "Открыть «\(name)» без прокси?")
        a.informativeText = String(localized: "Сайты увидят настоящий адрес этого Mac. Профиль останется без прокси, пока вы не назначите его снова.")
        a.addButton(withTitle: String(localized: "Отмена"))
        a.addButton(withTitle: String(localized: "Открыть без прокси"))
        return a.runModal() == .alertSecondButtonReturn
    }

    /// «Открыть без прокси»: только по явному действию человека и после предупреждения. Профиль становится «прямым».
    @discardableResult
    func openDirect(_ profileID: UUID) -> Bool {
        let app = BrowserApp.shared
        guard let p = app.usableProfile(profileID), Self.confirmDirect(p.name) else { return false }
        admitted[profileID] = nil
        app.profiles.update(profileID) { $0.proxyID = nil; $0.netMode = .direct }
        MessengersWindow.close(profileID: profileID)
        if app.windows.controllers.contains(where: { $0.ref == .persistent(profileID) }) {
            app.reapplyProfile(profileID)   // хранилище пересоздаётся уже без прокси
        } else if app.windows.heldProfiles.contains(profileID) {
            app.windows.openHeld(profileID)
        }
        NotificationCenter.default.post(name: .kabanProxyGateChanged, object: profileID)
        return true
    }

    /// «Выбрать другой…»: пульт с карточкой профиля — там «Сменить» и весь список прокси.
    func chooseAnother(_ profileID: UUID) { ProfilesWindow.show(select: profileID) }

    // MARK: Новые прокси проверяются сами

    /// Прокси добавлены (любым путём) или у прокси поправили адрес, порт, тип, логин, пароль — поставить на проверку.
    func proxiesAdded(_ ids: [UUID], in store: ProxyStore) {
        guard autoCheckAdded, !ids.isEmpty, store === BrowserApp.shared.proxies else { return }
        DispatchQueue.main.async {
            // Кого уже проверяют или успели проверить (создание профиля проверяет свой прокси само) — не трогаем.
            let todo = ids.filter { store.checking[$0] == nil && store.proxy($0)?.lastStatus == "unchecked" }
            if !todo.isEmpty { ProxiesWindow.model.check(todo) }
        }
    }

    /// Для тестов: забыть всё состояние и вернуть настройки по умолчанию.
    func resetForTests() {
        forced = nil; forcedAutoCheck = nil
        admitted.removeAll(); running.removeAll(); replacing.removeAll(); slow.removeAll(); offline.removeAll(); failChecked.removeAll(); restarts.removeAll()
        Self.failCheckEvery = 30
        Self.confirmDirect = { _ in false }
        clock = Date.init
        Self.freshFor = 600; Self.launchWait = 5
    }
}

import AppKit
import WebKit

/// Корень приложения: сервисы и окна. Один экземпляр.
@MainActor
final class BrowserApp {
    static let shared = BrowserApp()

    let database: AppDatabase
    let secrets: SecretStore
    let settings: AppSettings
    let profiles: ProfileStore
    let proxies: ProxyStore
    let registry = DataStoreRegistry()
    let siteSettings: SiteSettingsStore
    let history: HistoryStore
    let passwords: PasswordStore
    let bookmarks: BookmarkStore
    let tabGroups: TabGroupStore
    let windows = WindowManager()
    let downloads = DownloadManager()
    let blocker = ContentBlocker()
    private(set) var started = false
    var isTerminating = false

    private init() {
        let isTest = NSClassFromString("XCTestCase") != nil
        database = isTest ? (try! AppDatabase(db: .inMemory())) : AppDatabase.openDefault()
        secrets = isTest ? MemorySecretStore() : KeychainSecretStore()
        settings = AppSettings(database: database)
        // Данные убранных «Аккаунтов» и «Передачи профиля» версии 1.0 — в заметки, до чтения профилей (только база).
        LegacyAccountsMigration.moveFieldsToNotes(database.db)
        profiles = ProfileStore(database: database)
        profiles.publishesStages = true
        proxies = ProxyStore(database: database, secrets: secrets)
        siteSettings = SiteSettingsStore(database: database)
        history = HistoryStore(database: database)
        passwords = PasswordStore(db: database.db, secrets: secrets)
        bookmarks = BookmarkStore(database: database)
        tabGroups = TabGroupStore(database: database)
    }

    func start() {
        guard !started else { return }
        started = true
        profiles.ensureDefault()
        proxies.sweepSecretLeftovers()   // пароли удалённых прокси, которые Связка ключей в прошлый раз не отдала удалить
        NoteTransfer.cleanDragFiles()   // копии карточек заметок для Finder не переживают запуск (после сбоя или kill)
        DocStore.shared.cleanLeftovers()   // удалённые и недособранные документы — тоже
        bookmarks.ensureFavorites()
        InternalPages.shared.dynamicProvider = { url, webView in StartPage.html(for: url, webView: webView) }
        AppTheme.apply()
        for list in [blocker, LocalNetGuard.shared, TrafficSaver.shared] {
            list.onReady = {   // правила готовы позже первых вкладок — применить их везде, и на страницах панели
                LivePages.all.forEach { $0.resetBlockerState(); $0.applyBlocker(host: $0.host) }
            }
            list.prepare()
        }
        ProfileDeletion.resumePending()
        downloads.restore(from: database) { [profiles] in profiles.profile($0)?.name }
        WorkChatDeletion.resumePending()
        // Скрытые строки тех же «Аккаунтов» — в «Пароли» профилей; после показа окна, запуск не задерживает.
        // Оба прохода читают список Связки ключей, поэтому идут, только пока не пройдут до конца (отметки в настройках).
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            LegacyAccountsMigration.runSecretsAtLaunch()
            self.passwords.restoreAccountMarksOnce(noting: self.database)   // отметки «есть код входа», сброшенные сборкой 1.0
        }
        TabHibernation.shared.start()
        DoNotDisturb.shared.start()
        profiles.clearStaleWarming()
        ProfileSettingsCleanup.pruneOrphans()
        ProfileReminders.shared.start()
        ProfileHealthBook.shared.prewarm()   // устройства профилей для светофора разбираются заранее, не на главном потоке
    }

    var defaultProfile: Profile { profiles.firstActive ?? profiles.ensureDefault() }

    func profileName(_ ref: ProfileRef) -> String {
        switch ref {
        case .persistent(let id): return profiles.profile(id)?.name ?? String(localized: "Профиль")
        case .privateSession: return String(localized: "Частный доступ")
        case .workChat(let id): return WorkChatStore.shared.chat(id)?.title ?? String(localized: "Аккаунт Telegram")
        }
    }

    /// Контекст новой вкладки. Хранилище профиля берётся из реестра и получает прокси до первой вкладки.
    /// Прокси частных окон: сессия → прокси профиля, из которого окно открыто.
    var privateProxies: [UUID: UUID] = [:]
    /// Из какого профиля открыто частное окно: частное окно из частного идёт тем же путём, а не через случайный профиль.
    private(set) var privateOrigins: [UUID: UUID] = [:]
    /// Отпечаток частных окон с прокси: пояс, язык и место — под IP прокси, зерно шума своё (не как у профиля).
    var privateFingerprints: [UUID: FingerprintConfig] = [:]

    /// Профиль, в котором можно работать: есть и не удаляется.
    func usableProfile(_ id: UUID) -> Profile? {
        profiles.profile(id).flatMap { $0.state == .pendingDeletion ? nil : $0 }
    }

    /// Профиль, от имени которого можно открывать окна и ходить на сайты: не в архиве и не удаляется.
    func workingProfile(_ id: UUID) -> Profile? {
        profiles.profile(id).flatMap { $0.state == .active ? $0 : nil }
    }

    /// Контекст профиля или nil, если профиль удалён или удаляется. Чужой профиль вместо него не подставляется никогда:
    /// робот, мессенджеры и вкладки удалённого профиля не должны работать в «Личном».
    /// nil и для профиля «только через прокси», у которого прокси нет (удалили): от его имени в сеть не ходит ничего.
    func availableContext(_ ref: ProfileRef) -> TabContext? {
        switch ref {
        case .persistent(let id):
            guard let p = usableProfile(id), ProxyGate.shared.hardBlock(p) == nil else { return nil }
            return context(for: p, proxy: proxies.endpoint(p.proxyID))
        case .privateSession(let sid):
            // Частное окно открыто с прокси, а прокси с тех пор удалили — напрямую оно не идёт.
            if let pid = privateProxies[sid], proxies.proxy(pid) == nil { return nil }
            return privateContext(sid, proxy: proxies.endpoint(privateProxies[sid]))
        case .workChat(let id): return WorkChatsModel.shared.context(id)
        }
    }

    private func context(for p: Profile, proxy: ProxyEndpoint?) -> TabContext {
        // Последний рубеж: профиль «только через прокси» без прокси получает заглушку, кто бы ни просил контекст.
        let proxy = DirectSites.shared.applied(to: proxy ?? (p.proxyOnly ? .blackhole : nil), profile: p.id)   // сайты, которые человек разрешил открывать мимо прокси
        let store = registry.store(forStoreUUID: p.storeUUID, proxy: proxy)
        let fp = FingerprintConfig.decode(p.fingerprintJSON)
        return TabContext(ref: .persistent(p.id), store: store, proxy: proxy, leak: p.leak,
                          fingerprintScript: profiles.fingerprintScript(for: p),
                          userAgent: nil,
                          deniedGeoHosts: siteSettings.hosts(.persistent(p.id), with: .location, .deny),
                          language: fp.flatMap { $0.isActive && !$0.language.isEmpty ? $0.language : nil },
                          saveTraffic: TrafficSaver.shared.isOn(p.id))
    }

    private func privateContext(_ sid: UUID, proxy: ProxyEndpoint?) -> TabContext {
        let ref = ProfileRef.privateSession(sid)
        let store = registry.privateStore(sid, proxy: proxy)
        let fp = proxy == nil ? nil : privateFingerprints[sid]
        return TabContext(ref: ref, store: store, proxy: proxy, leak: LeakSettings(),
                          fingerprintScript: fp.flatMap { FingerprintScript.source($0) },
                          userAgent: nil,
                          deniedGeoHosts: siteSettings.hosts(ref, with: .location, .deny),
                          language: fp.flatMap { $0.language.isEmpty ? nil : $0.language })
    }

    /// Контекст профиля за закрытыми воротами прокси: настоящее хранилище и скрипты, но вкладка в сеть не ходит.
    /// Прокси нет совсем — хранилищу ставится заглушка (`ProxyEndpoint.blackhole`), а не «без прокси».
    func gatedContext(_ p: Profile, _ block: ProxyGateBlock) -> TabContext {
        context(for: p, proxy: proxies.endpoint(p.proxyID) ?? .blackhole).gated(block)
    }

    /// Контекст для окна браузера. Для удалённого профиля — заглушка без сети и без чужого хранилища.
    /// Для профиля «только через прокси» с закрытыми воротами (прокси нет, не проверен, не отвечает) — контекст
    /// «за воротами»: вкладка ничего не грузит; непроверенный прокси при этом сам встаёт на проверку.
    func makeContext(_ ref: ProfileRef) -> TabContext {
        switch ref {
        case .persistent(let id):
            guard let p = usableProfile(id) else { return .unavailable(ref) }
            if let block = ProxyGate.shared.blockForNewTab(p) { return gatedContext(p, block) }
            return context(for: p, proxy: proxies.endpoint(p.proxyID))
        case .privateSession(let sid):
            if let pid = privateProxies[sid], proxies.proxy(pid) == nil {
                let ctx = privateContext(sid, proxy: .blackhole)
                registry.apply(proxy: .blackhole, to: ctx.store)   // хранилище частного окна уже создано со старым прокси
                return ctx.gated(.noProxy)
            }
            // Прокси частного окна не проверен или не отвечает — те же ворота, что у окна профиля.
            if let block = ProxyGate.shared.blockForNewPrivateTab(sid) {
                return privateContext(sid, proxy: proxies.endpoint(privateProxies[sid])).gated(block)
            }
            return privateContext(sid, proxy: proxies.endpoint(privateProxies[sid]))
        case .workChat(let id): return WorkChatsModel.shared.context(id) ?? .unavailable(ref)
        }
    }

    /// Можно ли открыть частное окно из профиля: у профиля «только через прокси» — только когда его ворота открыты.
    func privateWindowBlock(from profileID: UUID?) -> ProxyGateBlock? {
        guard let pid = profileID else { return nil }
        guard let p = usableProfile(pid) else { return .noProxy }   // профиля уже нет, ходил ли он напрямую — неизвестно
        return ProxyGate.shared.windowBlock(p)
    }

    /// Частное окно из профиля с прокси: берём прокси профиля и строим отпечаток под этот прокси.
    func preparePrivateSession(_ sid: UUID, from profileID: UUID?) {
        privateOrigins[sid] = profileID
        guard let pid = profileID, let p = usableProfile(pid), let proxyID = p.proxyID else { return }
        privateProxies[sid] = proxyID
        if ProxyGate.shared.windowBlock(p) == nil { ProxyGate.shared.admitPrivate(sid) }   // ворота профиля открыты — прокси только что проверен
        privateFingerprints[sid] = Self.privateFingerprint(owner: FingerprintConfig.decode(p.fingerprintJSON), proxy: proxies.proxy(proxyID))
    }

    /// Частное окно из частного: тот же прокси, отпечаток под него со своим зерном. false — у прежнего прокси нет.
    func inheritPrivateSession(_ sid: UUID, from parent: UUID) -> Bool {
        guard let proxyID = privateProxies[parent] else { return false }
        privateOrigins[sid] = privateOrigins[parent]
        privateProxies[sid] = proxyID
        if ProxyGate.shared.privateBlock(parent) == nil { ProxyGate.shared.admitPrivate(sid) }
        privateFingerprints[sid] = Self.privateFingerprint(owner: privateFingerprints[parent], proxy: proxies.proxy(proxyID))
        return true
    }

    /// Последнее частное окно сессии закрыто: хранилище, прокси и отпечаток сессии больше не нужны.
    func endPrivateSession(_ sid: UUID) {
        registry.endPrivateSession(sid)
        FaviconLoader.shared.forget(.privateSession(sid))
        downloads.endPrivateSession(sid)
        siteSettings.forget(privateSession: sid)
        ProxyGate.shared.privateSessionEnded(sid)
        privateProxies[sid] = nil
        privateOrigins[sid] = nil
        privateFingerprints[sid] = nil
    }

    /// Отпечаток частного окна: модель Mac профиля (если подмена включена), пояс, место и язык — по последней
    /// проверке прокси, новое зерно шума, чтобы сайт не связал частное окно с профилем.
    nonisolated static func privateFingerprint(owner: FingerprintConfig?, proxy: ProxyRecord?, seed: UInt32 = FingerprintGenerator.randomSeed()) -> FingerprintConfig {
        var newSeed = seed
        if newSeed == owner?.seed { newSeed = newSeed &+ 1 == 0 ? 1 : newSeed &+ 1 }
        var c: FingerprintConfig
        if let o = owner, o.isActive {
            c = o
            c.mode = .protect
            c.seed = newSeed
        } else {
            c = FingerprintGenerator.make(seed: newSeed)
        }
        if let proxy {
            FingerprintGenerator.fit(&c, to: proxy, language: true)
        }
        return c
    }

    /// Профиль уходит из работы (архив, удаление) — одно правило для всех путей: прогрев, мессенджеры и окна
    /// останавливаются (они держат хранилище и ходят в сеть). Сценарий и синхронизатор останавливает закрытие окна.
    /// `keepsTabs` — вкладки ждут возврата профиля (архив); удаляемому профилю они не нужны.
    func retire(_ id: UUID, reason: String, keepsTabs: Bool = false) {
        RobotQueue.shared.stop(profile: id, reason: reason)
        MessengersWindow.close(profileID: id)
        if keepsTabs { windows.parkAndCloseAll(of: id) } else { windows.closeAll(of: id) }
    }

    static var archivedReason: String { String(localized: "Остановлен: профиль в архиве") }

    /// Пересобрать скрипты страниц у открытых вкладок профиля (после смены запрета геопозиции). Действует со следующей загрузки.
    func refreshPageScripts(_ ref: ProfileRef) {
        let denied = siteSettings.hosts(ref, with: .location, .deny)
        // Не только окна: мессенджеры профиля и его страницы в панели живут с тем же хранилищем и теми же решениями.
        for tab in SiteSound.allTabs() where tab.ref == ref {
            tab.updateDeniedGeoHosts(denied)   // спящая вкладка получит скрипты при пробуждении
        }
    }

    // MARK: - Внешние ссылки

    /// Один шаг открытия пачки внешних ссылок (`externalPlan`).
    enum ExternalStep: Equatable {
        /// Открыть сразу в профиле; `byRule` — по правилу сайта.
        case open([URL], profile: UUID, byRule: Bool)
        /// Спросить профиль; `note` — почему ссылка не открылась сама (строка над адресом).
        case ask([URL], note: String?)
    }

    /// Ссылки, пришедшие, пока возвращаются окна прошлого сеанса: «последний активный профиль» ещё не определён, а окно
    /// выбранного профиля ещё не открыто — ссылка ушла бы в чужой профиль или завела второе окно. Ждут конца возврата.
    private var waitingExternal: [(urls: [URL], fromProxy: Bool)] = []
    var waitingExternalCount: Int { waitingExternal.count }

    /// `fromProxy` — ссылка из рабочего чата, который ходит через прокси: в профиль без прокси она сама не откроется.
    func openExternal(urls: [URL], fromProxy: Bool = false) {
        guard !urls.isEmpty else { return }
        // Запертый Kaban ссылку не открывает: она откроется после подтверждения.
        guard KabanLock.shared.gate(nil, later: { [weak self] in self?.openExternal(urls: urls, fromProxy: fromProxy) }) else { return }
        if windows.isRestoring {
            waitingExternal.append((urls, fromProxy))
            if waitingExternal.count == 1 { openExternalAfterRestore() }
            return
        }
        for step in externalPlan(urls, fromProxy: fromProxy) {
            switch step {
            case .open(let urls, let id, let byRule):
                windows.open(urls: urls, in: .persistent(id))
                if byRule { LinkRuleNotice.show(profile: id, urls: urls, fromProxy: fromProxy) }
            case .ask(let urls, let note): askProfile(urls, note: note, fromProxy: fromProxy)
            }
        }
    }

    private func openExternalAfterRestore() {
        DispatchQueue.main.asyncAfter(deadline: .now() + WindowManager.restoreGap) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isTerminating else { return }
                guard !self.windows.isRestoring else { self.openExternalAfterRestore(); return }
                let list = self.waitingExternal
                self.waitingExternal = []
                list.forEach { self.openExternal(urls: $0.urls, fromProxy: $0.fromProxy) }
            }
        }
    }

    /// Куда пойдёт каждая ссылка пачки. Считается целиком до первого окна: окно, открытое по правилу сайта, выходит вперёд
    /// и меняет «последний активный профиль» — остальные ссылки пачки ушли бы за ним.
    func externalPlan(_ urls: [URL], fromProxy: Bool) -> [ExternalStep] {
        // Ссылка из места с прокси сама открывается только там, где сайт не увидит адрес Mac: профиль напрямую не ходит,
        // и сайт не стоит у него в «Открывать мимо прокси». Иначе — вопрос с объяснением.
        func exposure(_ id: UUID, _ urls: [URL]) -> String? {
            guard fromProxy else { return nil }
            guard profiles.profile(id)?.proxyOnly == true else { return Self.exposeNote(id) }
            return urls.lazy.compactMap { DirectSites.shared.site(id, host: $0.host) }.first.map { Self.directNote($0, id) }
        }
        var steps: [ExternalStep] = []
        // Сайты со своим профилем (`LinkRules`) — сразу туда; остальные — по общей настройке.
        let plan = LinkRules.shared.plan(urls)
        for r in plan.routed.map({ (profile: $0.profile, urls: $0.urls.map(CleanLink.clean)) }) {   // в профиль по правилу — без метки отправителя
            if let note = exposure(r.profile, r.urls) { steps.append(.ask(r.urls, note: note)) }
            else { steps.append(.open(r.urls, profile: r.profile, byRule: true)) }
        }
        guard !plan.rest.isEmpty else { return steps }
        // Окно ещё ни разу не выходило вперёд (запуск ссылкой в фоне) — верхнее окно и есть последнее.
        let lastActive = windows.lastActiveProfileID ?? windows.controllers.reversed().lazy.compactMap(\.ref.profileID).first
        let fixed = settings.externalLinkProfile, mode = settings.externalLinkMode
        switch ExternalLinkRouter.decide(mode: mode, fixed: fixed, lastActive: lastActive, activeProfiles: profiles.active.map(\.id)) {
        case .open(let id):
            if let note = exposure(id, plan.rest) { steps.append(.ask(plan.rest, note: note)) }
            else { steps.append(.open(plan.rest, profile: id, byRule: false)) }
        case .ask:
            let gone = mode == .fixed && fixed.map { workingProfile($0) == nil } == true
            steps.append(.ask(plan.rest, note: gone ? Self.fixedGoneNote : nil))
        }
        return steps
    }

    /// Строка вопроса о профиле, который открылся бы сам, но показал бы сайту адрес Mac. Ссылка пришла из страницы
    /// панели — Telegram или сайта; имя профиля — как при «Скрывать имя профиля».
    static func exposeNote(_ profile: UUID) -> String {
        String(localized: "Страница панели идёт через прокси, а профиль «\(ProfileNameMask.name(.persistent(profile)))» — нет: сайт увидит адрес этого Mac.")
    }

    /// То же для сайта из «Открывать мимо прокси»: профиль идёт через прокси, а этот сайт у него — напрямую.
    static func directNote(_ site: String, _ profile: UUID) -> String {
        String(localized: "Страница панели идёт через прокси, а сайт «\(site)» в профиле «\(ProfileNameMask.name(.persistent(profile)))» открывается мимо прокси: он увидит адрес этого Mac.")
    }

    /// Профиль, выбранный в настройках для всех ссылок, ушёл в архив: молча в другой профиль ссылка не идёт.
    static var fixedGoneNote: String { String(localized: "Профиль, выбранный в настройках для ссылок, сейчас в архиве или удалён.") }

    /// Вопрос «В каком профиле открыть ссылку?». `note` — почему ссылка не открылась сама.
    private func askProfile(_ urls: [URL], note: String?, fromProxy: Bool) {
        var detail = urls.first?.absoluteString ?? ""
        if let note { detail = note + "\n\n" + detail }
        ProfilePicker.ask(title: String(localized: "В каком профиле открыть ссылку?"), detail: detail,
                          rememberSite: LinkRules.commonSite(urls), marksDirect: fromProxy) { [weak self] id in
            guard let self, let id else { return }
            self.windows.open(urls: urls, in: .persistent(id))
        }
    }

    /// Окна прошлого сеанса при запуске: открыть или, если человек это выключил, оставить ждать в профилях.
    @discardableResult
    func restoreSavedWindows() -> Bool {
        // После «Перезапустить Kaban» окна возвращаются один раз, даже если восстановление сеанса выключено.
        let afterRelaunch = AppRelaunch.consumeRestoreOnce()
        if settings.restoreSession || afterRelaunch { return windows.restoreSession() }
        windows.parkSavedSession()
        return false
    }

    func restoreOrOpenFirstWindow() {
        defer { TelegramPanel.restoreAfterLaunch() }
        FirstSteps.launched()   // до возврата окон: сделанные шаги уходят и у того, кто окна не закрывал
        if restoreSavedWindows() { return }
        // Самый первый запуск: окно «Личный» без прокси не открываем — пульт с пустым состоянием «Профилей» (FirstRun).
        if FirstRun.isPending { return }
        // Профилей несколько — начинаем с пульта, а не с пустого окна случайного профиля.
        if profiles.active.count > 1, !SmokeTest.isActive { return }
        windows.openWindow(profile: .persistent(defaultProfile.id), urls: [])
    }

    @discardableResult func saveSession(changedOnly: Bool = false) -> Bool {
        guard !SmokeTest.isActive else { return false }   // проверочный запуск не трогает сессию пользователя
        return windows.saveSession(changedOnly: changedOnly)
    }

    /// Сеанс при выходе. true — записан или писать нечего: проверочный запуск, либо окна ещё возвращаются и в базе
    /// лежит прежний сеанс целиком. false — запись не удалась и со второй попытки (диск полон, база занята):
    /// выйти сейчас — потерять вкладки, открытые с прошлого сохранения.
    func saveSessionForQuit() -> Bool {
        if SmokeTest.isActive || windows.isRestoring { return true }
        return windows.saveSession() || windows.saveSession()
    }

    /// Применить изменения профиля (прокси, защита, отпечаток) — пересоздать вкладки с сохранением состояния.
    func reapplyProfile(_ id: UUID) {
        guard !isTerminating, let p = usableProfile(id) else { return }   // при выходе — только запись в базу
        // Между закрытием вкладок и их возвратом сеанс не сохраняем — иначе в базу ляжет сеанс без окон профиля.
        SessionAutosaver.shared.pause()
        // Звук вкладки и «обновлять саму» в снимок не входят — переносим на новые вкладки по месту в окне.
        let extras = windows.controllers.filter { $0.ref.profileID == id }.map { wc in
            wc.tabs.filter { !$0.isSettings }.map { (muted: $0.isMuted, reload: $0.reloadMinutes) }
        }
        let states = windows.snapshotAndCloseTabs(of: id)
        // Мессенджеры и робот держат старое хранилище со старым прокси — их тоже перезапускаем.
        MessengersWindow.suspend(profileID: id)
        RobotQueue.shared.stop(profile: id, reason: String(localized: "Остановлен: у профиля изменились прокси или защита"))
        registry.release(p.storeUUID)
        // Новое хранилище с тем же UUID создаём, когда прежние страницы уничтожены: очередь та же, в которой их
        // отпускает `PageWebView`, и мы в ней после них.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                defer { SessionAutosaver.shared.resume() }
                guard let self else { return }
                self.windows.reopen(states)
                for (wc, kept) in zip(self.windows.controllers.suffix(states.count), extras) where wc.tabs.count == kept.count {
                    for (tab, k) in zip(wc.tabs, kept) {
                        if k.muted { tab.setMuted(true) }
                        if let minutes = k.reload { tab.setAutoReload(minutes) }
                    }
                }
                MessengersWindow.resume(profileID: id)
            }
        }
    }
}

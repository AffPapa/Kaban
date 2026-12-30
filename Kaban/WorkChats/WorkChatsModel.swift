import AppKit
import Network
import WebKit

/// Страницы панели сайтов (рабочие чаты Telegram и сайты по адресу): кто загружен, кто спит, кому путь в сеть закрыт.
/// Где страница показана и что она делает со ссылками — `SidePageOwner.swift`.
///
/// Правило пути: страница есть, только пока выбранный человеком путь открыт. «Напрямую» — только если он сам это выбрал.
/// Прокси удалили, он не ответил на проверке или его поправили — страница закрывается целиком, а её хранилищу до этого
/// ставится заглушка; сам Kaban на прямое подключение не переходит никогда.
@MainActor
final class WorkChatsModel: ObservableObject {
    static let shared = WorkChatsModel()
    static let selectedKey = "workChats.selected", panelPageKey = "workChats.panelPage"
    /// Через сколько без внимания чат засыпает; как часто заново проверять прокси, который не ответил.
    static let sleepAfter: TimeInterval = 30 * 60, recheckEvery: TimeInterval = 5 * 60

    /// Аккаунт Telegram, выбранный в разделе пульта. Страница, выбранная в колонке окна, — отдельно (`columns`).
    @Published private(set) var selected: UUID?
    /// Растёт, когда раздел пора перерисовать.
    @Published var revision = 0
    /// Вопрос, который раздел задаст, как только покажется.
    @Published private(set) var request: WorkChatDialog?
    /// Есть ли сеть у Mac: страница, не открывшаяся без неё, откроется сама.
    @Published private(set) var online = true
    /// Место показа — своё у каждой страницы: окно, в колонке которого она стоит. Записи нет — Telegram у пульта,
    /// сайт нигде. Меняет только человек: открыл страницу в новом месте.
    var placed: [UUID: WeakBrowserWindow] = [:]
    /// Страница, выбранная в колонке окна. Стоять она может в другом месте — тогда в колонке «Показать здесь».
    var columns: [ObjectIdentifier: SideColumn] = [:]
    /// Колонка справа в пульте (KK37) — ещё одно место показа, рядом с окнами профилей: открыта ли и какая страница в ней
    /// выбрана. Колонка держит страницу, только пока открыта; страница, которой нет ни в одном окне, стоит здесь или в
    /// разделе «Telegram» пульта — одна страница, одно место (`SidePagePult.swift`).
    @Published var pultOpen = UserDefaults.standard.bool(forKey: WorkChatsModel.pultOpenKey)
    @Published var pultColumn: UUID? = UserDefaults.standard.string(forKey: WorkChatsModel.pultPageKey).flatMap(UUID.init(uuidString:))
    private var network: NWPathMonitor?
    var loading: Set<UUID> = []
    /// Когда человек в последний раз был у страницы (открыл её или ушёл с неё). Для «Входящих»: `lastActive` для
    /// этого не годится — его обновляет и минутный обход, пока страница стоит в окне позади другого.
    var seenAt: [UUID: Date] = [:]
    /// Страницы, чья загрузка перешла за половину (заставка «Открываем…» уже снята).
    var halfway: Set<UUID> = []
    private(set) var tabs: [UUID: BrowserTab] = [:]
    var pageViews: [UUID: WeakPageView] = [:]
    /// С каким путём создано хранилище живой страницы.
    private var applied: [UUID: String] = [:]
    /// Чаты, пропущенные после успешной проверки прокси, и ключ прокси, с которым пропущены.
    private var admitted: [UUID: String] = [:]
    private var checking: Set<UUID> = [], offline: Set<UUID> = []
    private var checkedAt: [UUID: Date] = [:]
    /// Чаты, которым сменили путь до замеченного входа: пока хранилище не ответило, есть ли в нём данные, страницы нет.
    private var settling: [UUID: Int] = [:]
    /// Последнее учтённое нажатие в странице и чаты, которые человек открыл сам после «давно без нажатий» (`WorkChatIdle`).
    var seenInput: [UUID: Date] = [:], reopened: Set<UUID> = []
    /// Страницы, которым пора «ждать человека», но в них звонок или набранный текст: живут, пока заняты (`WorkChatIdle`).
    var keptBusy: Set<UUID> = []
    private var observers: [NSObjectProtocol] = []

    // Подменяется в тестах.
    /// Показ раздела сам заводит первый аккаунт. Под XCTest — только если тест попросит: иначе прогон открыл бы настоящий Telegram.
    var opensFirst = NSClassFromString("XCTestCase") == nil
    var clock: () -> Date = Date.init
    var checkProxy: (UUID) async -> Void = { _ = await BrowserApp.shared.proxies.check($0) }
    var isPaneShown: () -> Bool = { ControlCenter.isVisible && ControlCenter.model.pane == .workChats }
    /// Пульт на экране: страница в его колонке справа перед человеком.
    var isPultShown: () -> Bool = { ControlCenter.isVisible }
    /// Открыть раздел «Telegram» пульта на этом аккаунте (значок «открыт слева»).
    var showSection: (UUID) -> Void = { ControlCenter.show(.workChats($0)) }
    /// Окно для страницы, которая в окне браузера не стоит (`window(of:)`).
    var window: () -> NSWindow? = { ControlCenter.window }
    /// Поставить в окно саму колонку, если её там ещё нет (`present`).
    var openColumnView: (BrowserWindowController) -> Void = { $0.openSideColumn() }
    /// Второе — чат идёт через прокси.
    var openLinks: ([URL], Bool) -> Void = { BrowserApp.shared.openExternal(urls: $0, fromProxy: $1) }
    /// Адрес, который остаётся в хранилище панели (свой сайт, служба входа), грузит сама страница.
    var loadHere: (BrowserTab, URL) -> Void = { $0.load($1) }
    var isLocked: () -> Bool = { KabanLock.shared.isLocked }
    var isCaptive: @MainActor (BrowserTab) -> Bool = WorkChatsModel.captive

    var store: WorkChatStore { .shared }
    var app: BrowserApp { .shared }
    /// До какого номера правок списка прокси дошла эта модель (и какого списка): по нему отсеиваются чужие итоги проверки.
    private var seenProxies: (store: ObjectIdentifier, version: Int)?

    init() {
        selected = UserDefaults.standard.string(forKey: Self.selectedKey).flatMap(UUID.init(uuidString:))
        let nc = NotificationCenter.default
        // queue: nil — сразу, а не на следующем витке: удалённый прокси закрывает чат до того, как страница что-то отправит.
        for name in [Notification.Name.kabanProxyDeleted, .kabanProxiesChanged] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { name == .kabanProxiesChanged ? WorkChatsModel.shared.proxiesChanged() : WorkChatsModel.shared.pathsChanged() }
            })
        }
        observers.append(nc.addObserver(forName: .kabanUnreadChanged, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { WorkChatsModel.shared.redraw() }
        })
        // Отперли — страницы перед человеком поднимаются сразу, а не минутным обходом (до того висело «Открываем…»).
        observers.append(nc.addObserver(forName: .kabanLockChanged, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { WorkChatsModel.shared.unlocked() }
        })
    }

    func redraw() { if !store.all.isEmpty { revision += 1 } }

    func unlocked() { if !isLocked(), !store.all.isEmpty { reopen() } }

    // MARK: - Путь в сеть

    /// Неизвестный путь (`unknownProxy`) — не прокси: даже если в списке прокси нашлась запись с таким номером
    /// (чужая копия базы), страница по ней не открывается, пока человек не выберет путь сам.
    private func endpoint(_ c: WorkChat) -> ProxyEndpoint? {
        c.path.proxyID.flatMap { $0 == WorkChatPath.unknownProxy ? nil : app.proxies.endpoint($0) }
    }
    private func key(_ c: WorkChat) -> String { c.path == .direct ? "direct" : endpoint(c)?.cacheKey ?? "" }

    /// Почему чат закрыт; nil — путь открыт. Ничего не меняет и не запускает.
    func block(_ c: WorkChat) -> ProxyGateBlock? {
        guard let proxyID = c.path.proxyID else { return nil }
        guard proxyID != WorkChatPath.unknownProxy, let r = app.proxies.proxy(proxyID), let end = endpoint(c) else { return .noProxy }
        guard ProxyGate.shared.enabled else { return nil }
        if checking.contains(proxyID), r.lastStatus == "fail" { return .checking }
        if r.lastStatus == "fail" { return .down(r.lastError) }
        if admitted[c.id] == end.cacheKey || ProxyGate.shared.isFresh(r) { return nil }
        return offline.contains(proxyID) && !checking.contains(proxyID) ? .offline : .checking
    }

    /// Запас хранилищ WebKit кончился: за порогом вход мог бы не запомниться, поэтому чат не открывается.
    func needsRelaunch(_ c: WorkChat) -> Bool { !app.registry.canOpen(c.storeUUID, reserve: StoreBudget.chatReserve) }

    /// Контекст страницы чата; nil — чата нет, он удаляется или путь закрыт. Маскировки профиля здесь нет.
    /// «Как на телефоне» у сайта — строка браузера телефона и согласованный с ней скрипт устройства (`SidePageLook`);
    /// у Telegram устройство не подменяется никогда: его вид решает ширина колонки.
    func context(_ id: UUID) -> TabContext? {
        guard let c = store.chat(id), block(c) == nil, !needsRelaunch(c), !isPaused(c), settling[id] == nil else { return nil }
        guard store.ownsStores(c) else { return nil }   // номер хранилища занят профилем или другой страницей: чужое не открываем
        let end = endpoint(c)
        guard c.path == .direct || end != nil else { return nil }
        let phone = c.mobile && !c.isTelegram
        return TabContext(ref: .workChat(id), store: app.registry.store(forStoreUUID: c.storeUUID, proxy: end), proxy: end,
                          leak: LeakSettings(), fingerprintScript: nil, userAgent: phone ? SidePageSite.phoneUserAgent : nil,
                          deviceScript: phone ? SidePageLook.deviceScript : nil)
    }

    func check(_ id: UUID) {
        guard let c = store.chat(id), let proxyID = c.path.proxyID, proxyID != WorkChatPath.unknownProxy,
              let before = app.proxies.proxy(proxyID), checking.insert(proxyID).inserted else { return }
        checkedAt[proxyID] = clock()
        revision += 1
        Task { @MainActor in
            await checkProxy(proxyID)
            checking.remove(proxyID)
            if let r = app.proxies.proxy(proxyID) {
                if r.lastStatus == "ok", r.lastCheckedAt != before.lastCheckedAt || ProxyGate.shared.isFresh(r) {
                    offline.remove(proxyID)
                    for c in store.chats where c.path == .proxy(proxyID) { admitted[c.id] = key(c) }
                } else if r.lastStatus != "fail" { offline.insert(proxyID) }
            }
            pathsChanged()
        }
    }

    /// Рассылка «прокси изменились». Итог проверки прокси, по которому не идёт ни одна страница панели, ничего здесь
    /// не меняет: при проверке тысяч чужих прокси панель не пересчитывается и не перерисовывается на каждый итог.
    func proxiesChanged() {
        let proxies = app.proxies, was = seenProxies
        seenProxies = (ObjectIdentifier(proxies), proxies.version)
        if let was, was.store == ObjectIdentifier(proxies), let checked = proxies.checkedOnly(since: was.version), !checked.isEmpty,
           !store.all.contains(where: { $0.path.proxyID.map(checked.contains) ?? false }) { return }
        pathsChanged()
    }

    /// Прокси сменились: чат, чей путь закрылся или стал другим, закрывается; остальные не трогаем.
    func pathsChanged() {
        for c in store.chats where tabs[c.id] != nil && (block(c) != nil || applied[c.id] != key(c)) { shut(c.id) }
        reopen()
    }

    /// Сменить путь. После входа хранилище то же. Вход не замечен — сначала спрашиваем само хранилище (`keepsStore`):
    /// страница ставит число на значок не сразу, а после запуска программы до первого значка «вошёл» ещё не записано.
    /// Данные сайта есть — считаем, что человек вошёл, хранилище остаётся. Нет — заводим чистое, прежнее стираем
    /// (до входа страница уже могла завести ключ связи по прежнему адресу). Пока ответа нет, чат не открывается.
    ///
    /// `keep` — ответ человека на вопрос листа «Оставить вход» или «Начать заново» (его задают, когда вход не
    /// замечен, а данные в хранилище есть): true — хранилище остаётся без расспросов, false — чистое, даже если
    /// данные есть. nil — человека не спрашивали: решает само хранилище, как описано выше. Замеченный вход `keep`
    /// не отменяет: там хранилище остаётся всегда.
    func setPath(_ id: UUID, _ path: WorkChatPath, keep: Bool? = nil) {
        guard let c = store.chat(id), c.path != path else { return }
        let known = trustsSignIn(c), live = tabs[id]?.context.store
        shut(id)
        // «Начать заново» — одной записью: новый путь, чистое хранилище, прежнее — в очередь на стирание. Оборвётся
        // сразу после неё — прежние куки с нового адреса уже не уйдут; стирание доделает запуск.
        if !known, keep == false {
            guard store.update(id, { $0.path = path; $0.oldStores.append($0.storeUUID); $0.storeUUID = WorkChat.newStore(); Self.fresh(&$0) }) else { saveFailed(id); return }
            startedOver(id)
            WorkChatDeletion.dropOldStores(id)
            reopen()
            return
        }
        // Путь записан сразу. Оборвётся здесь — чат откроется по новому пути с прежним хранилищем: вход цел.
        guard store.update(id, { $0.path = path }) else { saveFailed(id); return }
        guard !known, keep != true else { reopen(); return }
        settling[id, default: 0] += 1
        revision += 1
        Task { @MainActor in
            let keeps = await holdsSiteData(c, in: live)
            settling[id] = settling[id].flatMap { $0 > 1 ? $0 - 1 : nil }
            // Чат за это время не удалили и хранилище ему не сменили (второй вопрос подряд).
            if !keeps, store.chat(id)?.storeUUID == c.storeUUID {
                // Сначала запись, потом дело: оборвётся — доделает запуск.
                store.update(id) {
                    $0.oldStores.append($0.storeUUID)
                    $0.storeUUID = WorkChat.newStore()
                    Self.fresh(&$0)
                }
                startedOver(id)
                WorkChatDeletion.dropOldStores(id)
            }
            if settling[id] == nil { reopen() }
        }
    }

    /// Смена пути по воле человека (лист «Путь в сеть»). Страница при этом закрывается и открывается заново: в ней
    /// звонок или видео на весь экран — отказ; набран и не отправлен текст — сначала вопрос. `done` — путь сменён.
    /// Закрытый путь (прокси удалили, он не отвечает) страницу закрывает сразу и без вопросов — это `pathsChanged`.
    func changePath(_ id: UUID, _ path: WorkChatPath, keep: Bool? = nil, then done: @escaping @MainActor () -> Void = {}) {
        guard let c = store.chat(id) else { return }
        guard c.path != path else { done(); return }
        if isHeld(id, near: window(of: id)) { return }
        SidePageReload.ifAgreed(tab(id), near: window(of: id)) { _ in
            self.setPath(id, path, keep: keep)
            done()
        }
    }

    /// База не приняла запись (диск, блокировка): настройка прежняя и в памяти, и на диске. Страница возвращается
    /// по прежнему пути, человеку — строка.
    /// Хранилище чистое: входа в нём нет и дней без нажатий тоже — счёт прежнего входа к нему не относится.
    static func fresh(_ c: inout WorkChat) {
        c.idleDays = 0
        c.workDay = 0
        c.signedIn = false
    }
    private func startedOver(_ id: UUID) {
        seenInput[id] = nil
        reopened.remove(id)
        keptBusy.remove(id)
    }

    func saveFailed(_ id: UUID) {
        Toast.show("Не удалось сохранить настройки страницы. Ничего не изменено — попробуйте ещё раз", in: window(of: id))
        reopen()
    }

    /// Чату сменили путь, и хранилище ещё не ответило, есть ли в нём данные (для проверок).
    func isSettling(_ id: UUID) -> Bool { settling[id] != nil }

    /// Останется ли хранилище чата при смене пути: вход замечен или в хранилище есть данные сайта.
    func keepsStore(_ c: WorkChat) async -> Bool {
        if trustsSignIn(c) { return true }
        return await holdsSiteData(c, in: tabs[c.id]?.context.store)
    }

    /// Есть ли в хранилище чата данные, в которых может жить вход. `live` — хранилище открытой страницы; без неё
    /// хранилище берётся у реестра с заглушкой вместо пути (в сеть с ним никто не выйдет). Спросить нельзя (запас
    /// хранилищ WebKit выбран, ответу верить нельзя) — «есть»: сомнение всегда в пользу входа.
    private func holdsSiteData(_ c: WorkChat, in live: WKWebsiteDataStore?) async -> Bool {
        if let live { return await WorkChatDeletion.holdsLogin(live) }
        guard store.ownsStores(c) else { return true }   // чужому хранилищу заглушку не ставим
        // Сайт, который ни разу не открывали: хранилища WebKit у него ещё нет — данных в нём быть не может, а заводить
        // его ради вопроса значило бы тратить запас хранилищ («только при первом открытии»).
        if !c.isTelegram, !app.registry.isCounted(c.storeUUID) {
            let exists = await WorkChatDeletion.storeExists(c.storeUUID)
            // Пока WebKit перечислял хранилища, страницу успели открыть: спрашиваем её действующее хранилище как есть.
            // Заглушка вместо пути ему не ставится — иначе открытая страница осталась бы без сети.
            if let now = tabs[c.id]?.context.store { return await WorkChatDeletion.holdsLogin(now) }
            if !exists { return false }
        }
        guard store.chat(c.id)?.storeUUID == c.storeUUID else { return true }   // запись за это время сменили или удалили
        guard !needsRelaunch(c) else { return true }
        let asked = app.registry.store(forStoreUUID: c.storeUUID, proxy: .blackhole)
        let yes = await WorkChatDeletion.holdsLogin(asked)
        if tabs[c.id] == nil { app.registry.release(c.storeUUID) }
        return yes
    }

    /// Закрыть страницу и отпустить хранилище. Заглушка — раньше закрытия: недоделанные запросы в сеть уже не выйдут.
    func shut(_ id: UUID) {
        admitted[id] = nil
        applied[id] = nil
        keptBusy.remove(id)
        halfway.remove(id)
        seenAt[id] = nil
        if let t = tabs[id] { noteInput(id, t) }
        SidePageSite.forget(id)
        guard let t = tabs.removeValue(forKey: id) else { SidePagePopup.closeAll(of: id); return }
        app.registry.apply(proxy: .blackhole, to: t.context.store)
        SidePagePopup.closeAll(of: id)   // окна входа живут не дольше своей страницы; заглушка хранилищу уже стоит
        t.close()
        pageViews[id] = nil
        if let c = store.all.first(where: { $0.id == id }) { app.registry.release(c.storeUUID) }
        revision += 1
    }

    /// Вернуть страницы, которые сейчас перед человеком, — на следующем витке, когда WebKit отпустит прежние.
    func reopen() {
        revision += 1
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for c in self.store.chats where self.isOnScreen(c.id) { self.prepare(c.id) }
            }
        }
    }

    /// В аккаунт вошли: страница Telegram ставит число на значок только после входа.
    func isSignedIn(_ c: WorkChat) -> Bool { c.signedIn != false || tabs[c.id].map { $0.badgeCount != nil || $0.unreadCount > 0 } == true }

    /// Вход известен настолько, что при смене пути хранилище остаётся без вопроса. Только у Telegram: он ставит число
    /// на значок лишь после входа. Сайт ставит число и пишет «(1)» в заголовок сам, когда захочет: его отметка вопрос
    /// «Оставить вход / Начать заново» не отменяет — решают данные хранилища и человек.
    func trustsSignIn(_ c: WorkChat) -> Bool { c.isTelegram && isSignedIn(c) }

    // MARK: - Страницы

    func tab(_ id: UUID) -> BrowserTab? { tabs[id] }
    /// Чаты держат хранилища WebKit: счёт запаса сам не обнулится.
    var holdsStores: Bool { !tabs.isEmpty }
    /// Страница сейчас перед человеком: стоит в колонке видимого окна, а Telegram без окна — выбран в показанном разделе пульта.
    func isOnScreen(_ id: UUID) -> Bool {
        if let wc = place(id) { return wc.window?.isVisible == true && wc.window?.isMiniaturized == false }
        if pultHolds(id) { return isPultShown() }
        return selected == id && isPaneShown()
    }

    /// Человек смотрит на страницу: Kaban впереди и окно, где она стоит, главное.
    func isBeforeEyes(_ id: UUID) -> Bool { NSApp.isActive && isOnScreen(id) && window(of: id)?.isKeyWindow == true }

    /// Человек открыл чат: разбудить или загрузить, а если прокси ещё не проверен — проверить.
    /// `seen: false` — зовёт минутный обход, а не человек: страница стоит в видимом окне, но окно может быть позади
    /// другого — уведомления во «Входящих» тогда не гасим, их гасит настоящий приход человека.
    func prepare(_ id: UUID, seen: Bool = true) {
        guard let c = store.chat(id), !isLocked() else { return }
        if let t = tabs[id] {
            if t.sleepCheck != nil { SleepWatch.shared.humanCame(to: t) }
            if t.isHibernated || t.needsReloadAfterCrash { t.wake() }
            t.lastActive = clock()
            if seen { seenAt[id] = clock(); UnreadCenter.shared.clearNotifications(tabID: id) }
            revision += 1
        } else if let b = block(c) {
            if b == .checking { check(id) }
        } else { start(c, asleep: false) }
    }

    func networkChanged(_ now: Bool) {
        guard online != now else { return }
        online = now
        if now { for t in tabs.values where t.lastError != nil && !t.isHibernated { t.reload() } }
    }

    private func watchNetwork() {
        guard network == nil, opensFirst else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { p in let ok = p.status == .satisfied; Task { @MainActor in WorkChatsModel.shared.networkChanged(ok) } }
        m.start(queue: .global(qos: .utility))
        network = m
    }

    private func start(_ c: WorkChat, asleep: Bool) {
        watchNetwork()
        guard let ctx = context(c.id) else { return }
        let t = BrowserTab(context: ctx, id: c.id)
        t.isPanelPage = true
        t.isMuted = c.muted
        t.owner = self
        t.lastActive = clock()
        tabs[c.id] = t
        applied[c.id] = key(c)
        if c.path != .direct { admitted[c.id] = key(c) }   // прокси проверен; через десять минут открытый чат не закроется сам
        if asleep { t.restore(state: nil, url: c.address, title: "", lazy: true) } else { t.load(c.address) }
        revision += 1
    }

    /// Выбрать аккаунт в разделе пульта. Сайтов в разделе нет: их показывает только колонка окна (`show(_:in:)`).
    func select(_ id: UUID) {
        guard store.chat(id)?.isTelegram == true else { return }
        // Раздел главнее колонки пульта и страницу забирает себе — но не со звонком или видео на весь экран.
        if pultColumn == id, isHeld(id, near: window()) { return }
        if let old = selected, old != id { tabs[old]?.lastActive = clock() }
        if pultColumn == id { takeFromPultColumn(id) }
        selected = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.selectedKey)
        prepare(id)
    }

    /// Раздел показан: открыть выбранный аккаунт, а если такого нет — первый; из колонки окна он переезжает сюда.
    func paneShown() {
        if opensFirst { addFirst() }
        guard let id = pultTelegram else { return }
        select(id)
        showInPult(id)
    }

    /// Аккаунт раздела пульта: выбранный, а если его уже нет — первый.
    var pultTelegram: UUID? { selected.flatMap(store.chat)?.id ?? store.telegrams.first?.id }

    /// Раз в минуту: поднять «Всегда на связи», аккаунтам Telegram дать место во «Сне с пробуждением», давно забытые
    /// усыпить. Обычный сайт хранилище WebKit получает только при первом открытии человеком и сам не просыпается.
    func tick() {
        guard !store.chats.isEmpty, !isLocked(), !MacSleep.shared.holds else { return }   // сеть после сна возвращается не сразу
        for c in store.chats {
            if let b = block(c) {
                let last = c.path.proxyID.flatMap { checkedAt[$0] } ?? .distantPast
                if b != .noProxy, clock().timeIntervalSince(last) >= Self.recheckEvery { check(c.id) }
                continue
            }
            if countIdleDay(c.id) { continue }
            if isOnScreen(c.id) { prepare(c.id, seen: isBeforeEyes(c.id)); continue }
            // «Всегда на связи» на деле — не больше предела, даже если в списке отмечено больше (чужая копия базы).
            let on = store.staysOn(c)
            guard let t = tabs[c.id] else {
                guard c.isTelegram || on else { continue }
                start(c, asleep: !on)
                if on, let t = tabs[c.id] { Backstage.shared.host(t) }
                continue
            }
            if on {
                if t.sleepCheck == nil, t.isHibernated || t.needsReloadAfterCrash { t.wake(); Backstage.shared.host(t) }
            } else if maySleep(c, t) {
                // Звонок, звук и недописанное не выгружаем. Пока страницу спрашивали, человек мог к ней вернуться или
                // включить «Всегда на связи» — перед самой выгрузкой условия сна сверяются заново (`stillIdle`).
                let id = c.id
                Task { if await t.hibernateIfIdle(still: { self.stillIdle(id, t) }) { self.revision += 1 } }
            }
        }
    }

    /// Страница, которая не перед человеком (панель и раздел закрыты — значит, любая), засыпает через полчаса.
    /// Исключение одно — «Всегда на связи»; выбранная в разделе или в колонке спит как все.
    func maySleep(_ c: WorkChat, _ t: BrowserTab) -> Bool {
        !store.staysOn(c) && !t.isHibernated && clock().timeIntervalSince(t.lastActive) >= Self.sleepAfter
    }

    /// Страница по-прежнему может уснуть: она та же, не перед человеком, режим и срок прежние.
    func stillIdle(_ id: UUID, _ t: BrowserTab) -> Bool {
        guard tabs[id] === t, let c = store.chat(id) else { return false }
        return maySleep(c, t) && !isOnScreen(id)
    }

    /// Спящие аккаунты Telegram для `SleepWatch`: будятся тем же порядком, что мессенджеры в окнах профилей.
    /// Сайтов здесь нет: спящий сайт будит только человек.
    var sleeping: [BrowserTab] {
        store.telegrams.compactMap { c in block(c) == nil ? tabs[c.id].flatMap { $0.isHibernated && $0.sleepCheck == nil ? $0 : nil } : nil }
    }

    // MARK: - Список

    /// Название ставится само: «Telegram», «Telegram 2»… Первые три аккаунта сразу «Всегда на связи», чтобы второй не замолкал.
    @discardableResult
    func add(title: String? = nil, path: WorkChatPath, phone: Bool? = nil) -> UUID? {
        guard store.canAdd else { return nil }
        let names = Set(store.telegrams.map(\.title))
        let free = ["Telegram"] + (2...(WorkChat.limit + 1)).map { "Telegram \($0)" }
        var c = WorkChat(title: title ?? free.first { !names.contains($0) } ?? "Telegram", path: path, store: WorkChat.newStore())
        c.alwaysOn = store.canStayOn
        c.mobile = phone ?? SidePageLook.newPagesPhone
        store.add(c)
        select(c.id)
        redraw()
        return c.id
    }

    /// Одно нажатие без вопросов: первый аккаунт — напрямую. Второй раз уже заведённый не плодит.
    func addFirst() { if store.telegrams.isEmpty { add(path: .direct) } }

    /// Спросить в разделе пульта (например, «Через прокси…» до первого показа).
    func ask(_ d: WorkChatDialog) {
        request = d
        ControlCenter.show(.workChats())
    }
    func takeRequest() -> WorkChatDialog? { defer { if request != nil { request = nil } }; return request }

    func setMuted(_ id: UUID, _ on: Bool) {
        store.update(id) { $0.muted = on }
        tabs[id]?.setMuted(on)
        revision += 1
    }

    func rename(_ id: UUID, _ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { store.update(id) { $0.title = t }; revision += 1 }
    }

    func canStayOn(_ c: WorkChat) -> Bool { c.alwaysOn || store.canStayOn }

    func setAlwaysOn(_ id: UUID, _ on: Bool) {
        guard let c = store.chat(id), !on || canStayOn(c) else { return }
        store.update(id) { $0.alwaysOn = on }
        revision += 1
        tick()
    }

    func move(_ id: UUID, by step: Int) { store.move(id, by: step); revision += 1 }

    /// Страница удаляется: закрыта, в разделе пульта выбран соседний аккаунт, в колонке окна на её месте — он же.
    func forget(_ id: UUID) {
        shut(id)
        let next = store.telegrams.first { $0.id != id }?.id
        if selected == id {
            selected = next
            UserDefaults.standard.set(selected?.uuidString, forKey: Self.selectedKey)
        }
        let wasTelegram = store.all.first { $0.id == id }?.isTelegram != false
        placed[id] = nil
        if pultColumn == id { pultColumn = nil; UserDefaults.standard.removeObject(forKey: Self.pultPageKey) }
        for (key, column) in columns where column.page == id {
            // Сайт удалён — колонка пуста, что в ней показать, решает вид. Аккаунт Telegram — в колонке следующий.
            guard wasTelegram, let next, let wc = column.window.value, place(next) == nil || place(next) === wc else { columns[key] = nil; continue }
            columns[key] = SideColumn(window: column.window, page: next)
            placed[next] = column.window
        }
        reopen()
    }

    func resetForTests() {
        Array(tabs.keys).forEach(shut)
        selected = nil
        admitted = [:]; checking = []; offline = []; checkedAt = [:]; seenInput = [:]; reopened = []; keptBusy = []; settling = [:]
        clock = Date.init
        checkProxy = { _ = await BrowserApp.shared.proxies.check($0) }
        isPaneShown = { ControlCenter.isVisible && ControlCenter.model.pane == .workChats }
        isPultShown = { ControlCenter.isVisible }
        showSection = { ControlCenter.show(.workChats($0)) }
        pultOpen = false; pultColumn = nil
        UserDefaults.standard.removeObject(forKey: Self.pultOpenKey)
        UserDefaults.standard.removeObject(forKey: Self.pultPageKey)
        window = { ControlCenter.window }
        openColumnView = { $0.openSideColumn() }
        placed = [:]; columns = [:]; isCaptive = Self.captive
        UserDefaults.standard.removeObject(forKey: Self.panelPageKey)
        SidePageLook.newPagesPhone = true
        openLinks = { BrowserApp.shared.openExternal(urls: $0, fromProxy: $1) }
        loadHere = { $0.load($1) }
        isLocked = { KabanLock.shared.isLocked }
        request = nil; online = true; loading = []; halfway = []; seenAt = [:]; opensFirst = false
        // Тесты берут хранилища из общего набора, а их же держат профили прошлых тестов: сверку с профилями сброс
        // выключает, тест о ней включает её сам (`WorkChatStore.profileHolds`). Программа сброс не зовёт.
        WorkChatStore.isProfileStore = { _ in false }
        store.reload()
    }
}

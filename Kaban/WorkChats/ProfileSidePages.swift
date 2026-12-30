// Страницы «этого профиля» в панели сайтов: те же записи, что у окна «Мессенджеры» (таблица `messenger_panels`),
// показанные в полосе значков ниже черты и открытые в колонке окна профиля. Страница — как вкладка этого профиля:
// его хранилище (куки), его прокси и ворота, его скрипт защиты и пароли. В окне другого профиля её нет.
// Общие страницы панели (свои куки, свой путь) — `WorkChatsModel`; с ними эти страницы ничем не делятся.
import AppKit
import WebKit

@MainActor
final class ProfileSidePages: ObservableObject {
    static let shared = ProfileSidePages()
    /// Страниц на профиль: полоса значков не бесконечная.
    static let limit = 10
    static let widthsKey = "sidePanel.profileWidths"

    /// Растёт, когда полосу и колонку пора перерисовать.
    @Published private(set) var revision = 0
    /// Загруженные страницы: номер записи `messenger_panels` → страница. Номер страницы (`BrowserTab.id`) тот же.
    private(set) var tabs: [UUID: BrowserTab] = [:]
    /// Чей профиль у загруженной страницы.
    private var owners: [UUID: UUID] = [:]
    /// Страница профиля, выбранная в колонке окна.
    private var columns: [ObjectIdentifier: SideColumn] = [:]
    var pageViews: [UUID: WeakPageView] = [:]
    private var lists: [UUID: [MessengerPanel]] = [:]
    /// Профили, у которых сейчас меняют хранилище (прокси, защита): страниц нет, пока не вернут.
    private var suspended: Set<UUID> = []
    /// Что полоса уже показала: число и «грузится» — чтобы не перерисовывать её на каждый шаг загрузки.
    private var shown: [UUID: String] = [:]
    private var observers: [NSObjectProtocol] = []

    // Подменяется в тестах.
    var clock: () -> Date = Date.init
    var isLocked: () -> Bool = { KabanLock.shared.isLocked }
    var isCaptive: @MainActor (BrowserTab) -> Bool = WorkChatsModel.captive
    /// Список страниц профиля из базы; nil — база не ответила (это не «страниц нет»).
    var readList: @MainActor (UUID) -> [MessengerPanel]? = MessengerStore.read

    private var app: BrowserApp { .shared }

    init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .kabanProxyGateChanged, object: nil, queue: nil) { n in
            let id = n.object as? UUID
            MainActor.assumeIsolated { ProfileSidePages.shared.gateChanged(id) }
        })
        // Окно профиля закрыли: без окна страницам профиля жить незачем (общие страницы панели живут сами по себе).
        observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: nil) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { ProfileSidePages.shared.dropOrphans() } }
        })
        // Kaban отперли: страница колонки, которую не дали открыть взаперти, открывается сама — на следующем витке,
        // когда окна уже вернулись (ворота и профиль `reopen` сверяет заново).
        observers.append(nc.addObserver(forName: .kabanLockChanged, object: nil, queue: nil) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { ProfileSidePages.shared.unlocked() } }
        })
    }

    // MARK: - Список

    /// Страницы профиля окна. У частного окна их нет: оно ничего не запоминает, а запись требует профиль.
    func pages(of ref: ProfileRef) -> [MessengerPanel] {
        guard case .persistent(let id) = ref else { return [] }
        if let l = lists[id] { return l }
        guard let l = readList(id) else { return [] }   // база не ответила: пусто на этот раз, в память не кладём
        lists[id] = l
        return l
    }

    func panel(_ id: UUID) -> MessengerPanel? {
        for l in lists.values { if let p = l.first(where: { $0.id == id }) { return p } }
        return nil
    }

    /// Список профиля в базе изменился (добавили, убрали, переименовали — здесь или в окне «Мессенджеры»).
    /// База не ответила — прежний список и открытые страницы остаются: закрывает их только подтверждённое удаление.
    func listChanged(_ profileID: UUID) {
        guard let fresh = readList(profileID) else { revision += 1; return }
        lists[profileID] = fresh
        let left = Set(fresh.map(\.id))
        for (page, owner) in owners where owner == profileID && !left.contains(page) { shut(page) }
        columns = columns.filter { $0.value.window.value?.ref != .persistent(profileID) || left.contains($0.value.page) }
        revision += 1
    }

    func canAdd(_ ref: ProfileRef?) -> Bool {
        guard let ref, case .persistent(let id) = ref, app.workingProfile(id) != nil else { return false }
        return pages(of: ref).count < Self.limit
    }

    /// Завести страницу профиля. nil — не адрес сайта, профиля нет или мест нет.
    @discardableResult
    func add(_ address: String, title: String?, profile: UUID, phone: Bool = false) -> UUID? {
        guard canAdd(.persistent(profile)), let u = WorkChat.pageURL(address) else { return nil }
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = MessengerStore.add(profile, title: name.isEmpty ? u.host ?? address : name, url: u.absoluteString).id
        guard panel(id) != nil else {   // база не приняла запись: страницы нет, настройки вида не пишем, лист остаётся
            Toast.show("Не удалось сохранить настройки страницы. Ничего не изменено — попробуйте ещё раз", in: app.windows.frontmost?.window)
            return nil
        }
        if phone { notePhone(id, true) }   // вид для телефона — только если человек выбрал его сам
        MessengersWindow.model(profileID: profile)?.reload()   // открытое окно «Мессенджеры» видит новую страницу сразу
        return id
    }

    func rename(_ id: UUID, _ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, let p = panel(id) { MessengerStore.rename(p, t) }
    }

    /// Убрать страницу из панели. Вход и данные остаются в профиле: это его куки, а не страницы.
    /// false — база не приняла удаление: страница, её ширина и вид остаются как были.
    @discardableResult
    func remove(_ id: UUID) -> Bool {
        guard let p = panel(id) else { return false }
        MessengerStore.remove(p)
        guard panel(id) == nil else { return false }
        var widths = UserDefaults.standard.dictionary(forKey: Self.widthsKey) ?? [:]
        widths[id.uuidString] = nil
        UserDefaults.standard.set(widths, forKey: Self.widthsKey)
        notePhone(id, false)
        // Та же страница могла стоять в открытом окне «Мессенджеры»: и там её больше нет.
        if let m = MessengersWindow.model(profileID: p.profileID) {
            m.release(id)
            m.reload()
            if m.selected == id { m.selected = m.panels.first?.id }
        }
        return true
    }

    // MARK: - Место показа

    /// Страница профиля, выбранная в колонке окна; nil — в колонке общая страница, пусто или колонки нет.
    /// Общая страница главнее: кто занял колонку последним, тот в ней и стоит (`WorkChatsModel.show` о нас не знает).
    func page(in wc: BrowserWindowController) -> UUID? {
        guard let c = columns[ObjectIdentifier(wc)], c.window.value === wc, WorkChatsModel.shared.page(in: wc) == nil,
              let p = panel(c.page), wc.ref == .persistent(p.profileID) else { return nil }
        return c.page
    }

    private func held(_ id: UUID?, near w: NSWindow?) -> Bool {
        guard let t = id.flatMap({ tabs[$0] }), isCaptive(t) else { return false }
        Toast.show("Сначала закончите звонок или видео", in: w)
        return true
    }

    /// Показать страницу профиля в колонке его окна. В окне другого профиля — отказ: страница туда не попадает никогда.
    /// false — мешает звонок или видео (в ней самой, если она стоит в другом окне, или в странице этой колонки).
    /// Страница открыта в окне «Мессенджеры» — там она закроется (живая копия одна), а здесь откроется заново. Звонок
    /// или видео в ней — отказ; набранный и не отправленный текст — сначала вопрос (`sure` — человек уже согласился).
    @discardableResult
    func show(_ id: UUID, in wc: BrowserWindowController, sure: Bool = false) -> Bool {
        guard pages(of: wc.ref).contains(where: { $0.id == id }) else { return false }
        if !sure, let theirs = messengerPage(id) {
            if isCaptive(theirs) { Toast.show("Сначала закончите звонок или видео", in: wc.window); return false }
            let now = SidePageReload.ifAgreed(theirs, near: wc.window) { [weak wc] _ in
                guard let wc else { return }
                self.show(id, in: wc, sure: true)
                wc.sideStrip?.reload()
            }
            return now && page(in: wc) == id
        }
        let key = ObjectIdentifier(wc), standing = columns[key]?.page
        if standing != id, held(standing, near: wc.window) { return false }
        let elsewhere = columns.filter { $0.key != key && $0.value.page == id }
        if !elsewhere.isEmpty, held(id, near: wc.window) { return false }
        if WorkChatsModel.shared.page(in: wc) != nil, !WorkChatsModel.shared.close(in: wc) { return false }
        for (other, c) in elsewhere {
            if let from = c.window.value { unplace(id, from: from) }
            columns[other] = nil
        }
        if let standing, standing != id { unplace(standing, from: wc) }
        MessengersWindow.model(profileID: owner(of: id) ?? UUID())?.release(id)   // одна живая копия страницы на профиль
        WorkChatsModel.shared.openColumnView(wc)
        columns[key] = SideColumn(window: WeakBrowserWindow(wc), page: id)
        revision += 1
        prepare(id)
        return true
    }

    /// Значок полосы: открыть страницу в колонке; нажали значок открытой — колонка закрывается.
    func toggle(_ id: UUID, in wc: BrowserWindowController) {
        if wc.sidePanel != nil, page(in: wc) == id { wc.closeSideColumnAsked() } else { show(id, in: wc) }
        wc.sideStrip?.reload()
    }

    /// Человек закрывает колонку окна. false — в странице профиля звонок или видео: колонка остаётся.
    @discardableResult
    func close(in wc: BrowserWindowController) -> Bool {
        if held(page(in: wc), near: wc.window) { return false }
        leave(wc)
        return true
    }

    /// Колонки или окна больше нет: страница жива, пока открыто окно её профиля, и засыпает как остальные.
    func leave(_ wc: BrowserWindowController) {
        guard let c = columns.removeValue(forKey: ObjectIdentifier(wc)) else { return }
        unplace(c.page, from: wc)
        revision += 1
    }

    private func unplace(_ id: UUID, from wc: BrowserWindowController) {
        if let wv = tabs[id]?.webViewIfLoaded, wv.window === wc.window { wv.removeFromSuperview() }
        tabs[id]?.lastActive = clock()
    }

    /// Колонку заняла общая страница панели, окно закрыто — запись о колонке снимается.
    private func settle() {
        for (key, c) in columns {
            guard let wc = c.window.value else { columns[key] = nil; continue }
            if WorkChatsModel.shared.page(in: wc) != nil || wc.sidePanel == nil { columns[key] = nil; unplace(c.page, from: wc) }
        }
    }

    func isOnScreen(_ id: UUID) -> Bool {
        columns.values.contains { c in
            guard c.page == id, let wc = c.window.value, page(in: wc) == id, let w = wc.window else { return false }
            return w.isVisible && !w.isMiniaturized
        }
    }

    /// Страница стоит в колонке именно этого окна (для «человек на неё смотрит»: окно — главное окно программы).
    func stands(_ id: UUID, in w: NSWindow?) -> Bool {
        guard let w else { return false }
        return columns.values.contains { c in c.page == id && c.window.value?.window === w && c.window.value.map { page(in: $0) == id } == true }
    }

    /// Окно, в колонке которого стоит страница; иначе любое окно её профиля.
    func window(of id: UUID) -> BrowserWindowController? {
        if let wc = columns.values.first(where: { $0.page == id })?.window.value { return wc }
        return owner(of: id).flatMap { pid in app.windows.controllers.last { $0.ref == .persistent(pid) } }
    }

    private func owner(of id: UUID) -> UUID? { owners[id] ?? panel(id)?.profileID }

    /// Живая копия этой страницы в окне «Мессенджеры» её профиля.
    func messengerPage(_ id: UUID) -> BrowserTab? { owner(of: id).flatMap { MessengersWindow.model(profileID: $0)?.pages[id] } }

    /// «Показать здесь» в окне «Мессенджеры»: страница уходит из колонки окна профиля совсем — и сама, и выбор в
    /// колонке (иначе колонка при первой перерисовке открыла бы вторую живую копию того же входа). Звонок или видео —
    /// отказ; набранный текст — сначала вопрос. `done` — страница отдана.
    func handOver(_ id: UUID, near w: NSWindow?, then done: @escaping @MainActor () -> Void) {
        if held(id, near: w) { return }
        SidePageReload.ifAgreed(tabs[id], near: w) { _ in
            for (key, c) in self.columns where c.page == id {
                self.columns[key] = nil
                if let wc = c.window.value { self.unplace(id, from: wc); wc.sideStrip?.reload() }
            }
            self.shut(id)
            self.revision += 1
            done()
        }
    }

    // MARK: - Ширина

    func width(of id: UUID) -> CGFloat {
        let w = UserDefaults.standard.dictionary(forKey: Self.widthsKey)?[id.uuidString] as? Double
        return w.map { CGFloat(min(max($0, WorkChat.minWidth), WorkChat.maxWidth)) } ?? SidePanel.savedWidth
    }

    func setWidth(_ id: UUID, _ width: CGFloat) {
        var widths = UserDefaults.standard.dictionary(forKey: Self.widthsKey) ?? [:]
        widths[id.uuidString] = min(max(Double(width), WorkChat.minWidth), WorkChat.maxWidth).rounded()
        UserDefaults.standard.set(widths, forKey: Self.widthsKey)
        revision += 1
    }

    // MARK: - Страницы

    func tab(_ id: UUID) -> BrowserTab? { tabs[id] }
    var liveTabs: [BrowserTab] { Array(tabs.values) }
    func liveTabs(of profileID: UUID) -> [BrowserTab] { owners.compactMap { $0.value == profileID ? tabs[$0.key] : nil } }
    func isSuspended(_ profileID: UUID) -> Bool { suspended.contains(profileID) }

    /// Почему страницы профиля сейчас не открываются: те же ворота, что у вкладок его окна. nil — путь открыт.
    func block(_ profileID: UUID) -> ProxyGateBlock? {
        guard let p = app.usableProfile(profileID) else { return .noProxy }
        return ProxyGate.shared.windowBlock(p)
    }

    /// Человек открыл страницу: загрузить или разбудить. Запертый Kaban, смена хранилища профиля, закрытые ворота —
    /// ничего не грузим. Контекст — тот же, что получает вкладка окна этого профиля (`BrowserApp.makeContext`).
    func prepare(_ id: UUID) {
        guard !isLocked(), let p = panel(id), !suspended.contains(p.profileID), app.workingProfile(p.profileID) != nil else { return }
        if let t = tabs[id] {
            if t.isHibernated || t.needsReloadAfterCrash {
                if block(p.profileID) != nil { shut(id); return }   // ворота закрылись, пока страница спала: не будим
                t.wake()
            }
            t.lastActive = clock()
            UnreadCenter.shared.clearNotifications(tabID: id)
            revision += 1
            return
        }
        // Живая копия уже стоит в окне «Мессенджеры»: вторую не заводим (служба сочла бы её вторым окном того же
        // входа). Забрать её сюда может только человек — `show`.
        guard messengerPage(id) == nil else { return }
        let ctx = look(app.makeContext(.persistent(p.profileID)), for: id)
        guard !ctx.isUnavailable, let u = WorkChat.pageURL(p.url, typed: false) else { revision += 1; return }
        let t = BrowserTab(context: ctx, id: id)
        t.isPanelPage = true
        t.owner = self
        t.lastActive = clock()
        tabs[id] = t
        owners[id] = p.profileID
        t.load(u)
        revision += 1
    }

    /// Закрыть страницу (вход остаётся в профиле).
    func shut(_ id: UUID) {
        owners[id] = nil
        pageViews[id] = nil
        shown[id] = nil
        guard let t = tabs.removeValue(forKey: id) else { return }
        t.close()
        revision += 1
    }

    private func shutAll(_ profileID: UUID) { owners.filter { $0.value == profileID }.keys.forEach(shut) }

    private func reopen(_ profileID: UUID) {
        for c in columns.values where tabs[c.page] == nil && panel(c.page)?.profileID == profileID && isOnScreen(c.page) { prepare(c.page) }
    }

    /// Профиль ушёл из работы (удалён, в архиве), его прокси удалили или его открыли без прокси: страниц нет.
    func profileClosed(_ profileID: UUID) {
        let had = !liveTabs(of: profileID).isEmpty || lists[profileID] != nil
        shutAll(profileID)
        lists[profileID] = nil
        suspended.remove(profileID)
        if had { revision += 1 }
    }

    /// Перед сменой хранилища профиля (прокси, защита): страницы со старым хранилищем закрываются.
    func suspend(_ profileID: UUID) {
        suspended.insert(profileID)
        shutAll(profileID)
        revision += 1
    }

    /// Хранилище пересоздано: страница, что стоит в колонке, открывается заново — уже с новым прокси и защитой.
    func resume(_ profileID: UUID) {
        guard suspended.remove(profileID) != nil else { return }
        revision += 1
        reopen(profileID)
    }

    /// Ворота профиля изменились — как у вкладок окна: прокси удалён — закрыты все; не отвечает — загруженные не
    /// трогаем (мимо прокси им не выйти), спящие закрываем, новые не открываем; ворота открылись — страница колонки грузится.
    func gateChanged(_ profileID: UUID?) {
        guard !columns.isEmpty || !tabs.isEmpty else { return }
        let ids = profileID.map { [$0] } ?? Array(Set(owners.values).union(columns.values.compactMap { $0.window.value?.ref.profileID }))
        for pid in ids {
            if let b = block(pid) {
                for (page, owner) in owners where owner == pid && (b == .noProxy || tabs[page]?.webViewIfLoaded == nil) { shut(page) }
            } else { reopen(pid) }
        }
        revision += 1
    }

    /// Kaban отперли (или заперли — тогда делать нечего).
    func unlocked() { if !isLocked(), !columns.isEmpty { gateChanged(nil) } }

    /// Окно закрыли: страницы профиля, у которого окон не осталось, закрываются; его список в памяти не держим
    /// (окно «Мессенджеры» читает свой список само) — понадобится, прочтётся заново.
    func dropOrphans() {
        columns = columns.filter { $0.value.window.value != nil }
        let open = Set(app.windows.controllers.compactMap { $0.ref.profileID })
        lists = lists.filter { open.contains($0.key) }
        guard !tabs.isEmpty else { return }
        for pid in Set(owners.values) where !app.windows.controllers.contains(where: { $0.ref == .persistent(pid) }) { shutAll(pid) }
    }

    /// Раз в минуту: страница, которая полчаса не перед человеком, засыпает (звонок, звук и недописанное не выгружаем).
    /// Сама она не просыпается — как обычный сайт панели: будит человек.
    func tick() {
        settle()
        guard !tabs.isEmpty, !isLocked() else { return }
        for (id, t) in tabs {
            if isOnScreen(id) { t.lastActive = clock(); continue }
            if !t.isHibernated, clock().timeIntervalSince(t.lastActive) >= WorkChatsModel.sleepAfter {
                // Перед самой выгрузкой — заново: страница та же, не перед человеком, срок не начался сначала.
                Task { if await t.hibernateIfIdle(still: { self.stillIdle(id, t) }) { self.revision += 1 } }
            }
        }
    }

    /// Страница по-прежнему может уснуть: она та же, не перед человеком, срок без внимания не начался заново.
    func stillIdle(_ id: UUID, _ t: BrowserTab) -> Bool {
        tabs[id] === t && !isOnScreen(id) && clock().timeIntervalSince(t.lastActive) >= WorkChatsModel.sleepAfter
    }

    /// Число на значке: то, что страница показала сама (значок или «(N)» в заголовке).
    func unread(_ id: UUID) -> Int { tabs[id].map { UnreadCenter.shared.shownCount(for: $0) } ?? 0 }

    /// Сколько списков профилей лежит в памяти (для проверок).
    var cachedLists: Int { lists.count }
    /// Лежит ли в памяти список этого профиля (для проверок).
    func holdsList(of pid: UUID) -> Bool { lists[pid] != nil }

    func resetForTests() {
        readList = MessengerStore.read
        Array(tabs.keys).forEach(shut)
        columns = [:]; lists = [:]; suspended = []; shown = [:]; owners = [:]
        clock = Date.init
        isLocked = { KabanLock.shared.isLocked }
        isCaptive = WorkChatsModel.captive
        UserDefaults.standard.removeObject(forKey: Self.widthsKey)
        UserDefaults.standard.removeObject(forKey: SidePageLook.profilePhoneKey)
        revision += 1
    }
}

// MARK: - Хозяин страниц

/// Страница профиля в колонке ведёт себя как страница окна «Мессенджеры»: файл, загрузка, вопрос страницы, камера —
/// теми же обработчиками вкладки; ссылка «в новом окне» — вкладкой окна этого же профиля.
extension ProfileSidePages: BrowserTabOwner {
    func tabDidChange(_ tab: BrowserTab) {
        if !tab.isHibernated { pageViews[tab.id]?.view?.attach() }   // страницу разбудили или пересоздали после падения
        let now = "\(unread(tab.id))|\(tab.isLoading)|\(tab.isHibernated)|\(tab.progress >= 0.5)"
        if shown[tab.id] != now, tabs[tab.id] != nil {
            shown[tab.id] = now
            revision += 1
        }
    }

    func tab(_ tab: BrowserTab, openNewTabWith configuration: WKWebViewConfiguration?, request: URLRequest?, background: Bool) -> BrowserTab? {
        guard let pid = owners[tab.id], app.usableProfile(pid) != nil else { return nil }
        let ref = ProfileRef.persistent(pid)
        // Окно входа, которое страница открыла скриптом, сохраняет связь с ней — вкладкой окна этого же профиля,
        // и только при открытых воротах; иначе адрес открывается обычной вкладкой — через ворота, как всегда.
        if let configuration, tab.lastPopupWasScripted, ProxyGate.shared.windowBlock(pid) == nil, let wc = window(of: tab.id), wc.ref == ref {
            return wc.newTab(url: nil, select: true, configuration: configuration)
        }
        guard let u = request?.url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
        MessengersWindow.openInProfile(ref, [u])
        return nil
    }

    func tabRequestsClose(_ tab: BrowserTab) {}   // страницу панели закрывает человек, а не она сама

    func tab(_ tab: BrowserTab, didStartDownload download: WKDownload) {
        guard let pid = owners[tab.id] else { return }
        app.downloads.add(download, profileName: app.profileName(.persistent(pid)), ref: .persistent(pid))
        Toast.show("Файл скачивается в папку «Загрузки»", in: tabWindow(tab), action: .init(String(localized: "Открыть «Загрузки»")) {
            NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
        })
    }

    /// Переход случился: клавиши колонки (⌘R, ⌘F, ⌘[ и ⌘], масштаб) с этого времени слушаются и у страницы профиля.
    func tabDidCommitNavigation(_ tab: BrowserTab) { SidePageKeys.install() }
    func tabWindow(_ tab: BrowserTab) -> NSWindow? { window(of: tab.id)?.window }

    func tab(_ tab: BrowserTab, blockedPopupTo url: URL?) {
        if let h = url?.host { Toast.show("Всплывающее окно заблокировано: \(h)", in: tabWindow(tab)) } else { Toast.show("Всплывающее окно заблокировано", in: tabWindow(tab)) }
    }

    func tabQuestionsChanged(_ tab: BrowserTab) {
        pageViews[tab.id]?.view?.refreshQuestion()
        revision += 1
    }
}
